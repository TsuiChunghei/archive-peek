import Foundation
import SWCompression

/// Reads archive structure without extracting anything.
///
/// Shared by the host app and the Quick Look extension. Every entry point is
/// synchronous and throws — callers decide how to get off the main actor (the
/// extension uses `Task.detached`), which keeps this type usable from tests and CLI
/// without concurrency surprises.
public struct ArchiveInspector: Sendable {

    public let options: InspectOptions

    public init(options: InspectOptions = InspectOptions()) {
        self.options = options
    }

    // MARK: - Public entry points

    /// Lists the contents of the archive at `url`.
    ///
    /// `startAccessingSecurityScopedResource()` is attempted but never relied upon:
    /// Quick Look hands the extension a plain file URL, not a security-scoped bookmark,
    /// so the call usually returns `false`. It is here for the rarer cases (a host app
    /// holding a user-granted scope) where it does matter.
    public func inspect(fileAt url: URL) throws -> ArchiveSnapshot {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { url.stopAccessingSecurityScopedResource() }
        }

        let fileSize = try Self.fileSize(of: url)
        let format = try detectFormat(of: url)

        guard format.isSupported else {
            throw ArchiveInspectionError.unsupportedFormat(format)
        }

        guard fileSize <= options.maxArchiveBytes else {
            throw ArchiveInspectionError.tooLarge(byteCount: fileSize, limit: options.maxArchiveBytes)
        }

        // Memory-mapped read: the kernel pages the archive in lazily, so a 1.5 GB archive
        // does not become 1.5 GB of resident memory.
        let data = try Data(contentsOf: url, options: .mappedIfSafe)

        let listing = try listEntries(of: data, format: format, url: url, fileSize: fileSize)
        return makeSnapshot(url: url, format: listing.format, fileSize: fileSize, rawEntries: listing.entries)
    }

    /// Lists the contents of an archive that is already in memory.
    ///
    /// Used for an archive inside an archive: the inner archive was read to find out
    /// what it is, and there is no file to open again.
    public func inspect(data: Data, format: ArchiveFormat, fileName: String) throws -> ArchiveSnapshot {
        guard UInt64(data.count) <= options.maxArchiveBytes else {
            throw ArchiveInspectionError.tooLarge(
                byteCount: UInt64(data.count),
                limit: options.maxArchiveBytes
            )
        }

        // The name is what the tree is called and what the entry paths are guessed
        // from; the archive itself has no file of its own.
        let url = URL(fileURLWithPath: "/" + fileName)
        let listing = try listEntries(
            of: data,
            format: format,
            url: url,
            fileSize: UInt64(data.count)
        )
        return makeSnapshot(
            url: url,
            format: listing.format,
            fileSize: UInt64(data.count),
            rawEntries: listing.entries
        )
    }

    /// Cheap format check that touches only the first 512 bytes.
    public func detectFormat(of url: URL) throws -> ArchiveFormat {
        let format = try ArchiveFormatDetector()
            .detect(fileAt: url, useExtensionFallback: options.useExtensionFallback)
        guard format != .unknown else {
            throw ArchiveInspectionError.unknownFormat(url)
        }
        return format
    }

    // MARK: - Format handling

    private func listEntries(
        of data: Data,
        format: ArchiveFormat,
        url: URL,
        fileSize: UInt64
    ) throws -> (format: ArchiveFormat, entries: [ArchiveEntry]) {

        switch format {
        case .zip:
            return (.zip, try zipEntries(from: data))

        case .tar:
            return (.tar, try tarEntries(from: data))

        case .gzip, .bzip2, .xz, .tarGzip, .tarBzip2, .tarXZ:
            // `tar.*` may have been detected by extension rather than magic bytes, so the
            // outer compressor is what actually needs to run.
            let compressor = format.outerCompressor ?? format
            let payload = try decompress(data, using: compressor)

            if ArchiveFormatDetector.isTarContainer(payload) {
                return (compressor.tarVariant, try tarEntries(from: payload))
            }

            let name = singleFileName(for: url, compressed: payload, format: compressor)
            let entry = ArchiveEntry(
                path: name,
                size: UInt64(payload.count),
                modificationDate: (try? GzipHeader(archive: data))?.modificationTime,
                kind: .file,
                compressionMethod: compressor.displayName
            )
            return (compressor, [entry])

        case .sevenZip:
            return (.sevenZip, try sevenZipEntries(from: data))

        case .rar:
            // SWCompression ships no RAR reader, so this stays an explicit refusal rather
            // than a mis-parse. `isSupported` already reports it as unsupported.
            throw ArchiveInspectionError.unsupportedFormat(format)

        case .unknown:
            throw ArchiveInspectionError.unknownFormat(url)
        }
    }

    private func zipEntries(from data: Data) throws -> [ArchiveEntry] {
        let infos: [ZipEntryInfo]
        do {
            infos = try ZipContainer.info(container: data)
        } catch let error as ZipError {
            switch error {
            case .encryptionNotSupported:
                throw ArchiveInspectionError.encrypted(.zip)
            case .multiVolumesNotSupported:
                throw ArchiveInspectionError.corrupt(.zip, detail: "multi-volume archive")
            case .compressionNotSupported, .patchingNotSupported:
                throw ArchiveInspectionError.corrupt(.zip, detail: "unsupported compression method")
            default:
                throw ArchiveInspectionError.corrupt(.zip, detail: Self.describe(error))
            }
        } catch {
            throw ArchiveInspectionError.corrupt(.zip, detail: Self.describe(error))
        }

        return infos.map { info in
            ArchiveEntry(
                path: info.name,
                size: info.size.map { UInt64($0) },
                modificationDate: info.modificationTime,
                kind: ArchiveEntryKind(info.type),
                permissions: info.permissions?.rawValue,
                compressionMethod: String(describing: info.compressionMethod),
                crc: info.crc
            )
        }
    }

    private func tarEntries(from data: Data) throws -> [ArchiveEntry] {
        let infos: [TarEntryInfo]
        do {
            infos = try TarContainer.info(container: data)
        } catch {
            throw ArchiveInspectionError.corrupt(.tar, detail: Self.describe(error))
        }

        return infos.map { info in
            ArchiveEntry(
                path: info.name,
                size: info.size.map { UInt64($0) },
                modificationDate: info.modificationTime,
                kind: ArchiveEntryKind(info.type),
                permissions: info.permissions?.rawValue,
                compressionMethod: "store",
                linkTarget: info.type == .symbolicLink && !info.linkName.isEmpty ? info.linkName : nil
            )
        }
    }

    private func sevenZipEntries(from data: Data) throws -> [ArchiveEntry] {
        let infos: [SevenZipEntryInfo]
        do {
            infos = try SevenZipContainer.info(container: data)
        } catch let error as SevenZipError {
            switch error {
            case .encryptionNotSupported:
                // Covers both an encrypted header (no listing at all) and encrypted entries.
                throw ArchiveInspectionError.encrypted(.sevenZip)
            case .compressionNotSupported:
                throw ArchiveInspectionError.corrupt(.sevenZip, detail: "unsupported compression method")
            case .wrongSignature:
                throw ArchiveInspectionError.corrupt(.sevenZip, detail: "bad signature")
            case .wrongFormatVersion:
                throw ArchiveInspectionError.corrupt(.sevenZip, detail: "unsupported format version")
            default:
                throw ArchiveInspectionError.corrupt(.sevenZip, detail: Self.describe(error))
            }
        } catch {
            throw ArchiveInspectionError.corrupt(.sevenZip, detail: Self.describe(error))
        }

        return infos.compactMap { info in
            // 7z stores names with forward slashes, but archives written on Windows often
            // use backslashes; `ArchiveEntry` normalises either way.
            let path = ArchivePath.normalize(info.name)
            guard !path.isEmpty else { return nil }

            return ArchiveEntry(
                path: path,
                size: info.size.map { UInt64($0) },
                modificationDate: info.modificationTime,
                kind: ArchiveEntryKind(info.type),
                permissions: info.permissions?.rawValue,
                compressionMethod: "7z",
                crc: info.crc
            )
        }
    }

    private func decompress(_ data: Data, using format: ArchiveFormat) throws -> Data {
        try ArchivePayloadDecoder.decompress(data, using: format, options: options)
    }

    /// Best guess at the name of a bare compressed file, using the gzip header if present.
    private func singleFileName(for url: URL, compressed: Data, format: ArchiveFormat) -> String {
        if format == .gzip, let header = try? GzipHeader(archive: compressed),
           let stored = header.fileName, !stored.isEmpty {
            return ArchivePath.normalize(stored)
        }
        return ArchivePath.strippingCompressionSuffix(url.lastPathComponent)
    }

    // MARK: - Assembly

    private func makeSnapshot(
        url: URL,
        format: ArchiveFormat,
        fileSize: UInt64,
        rawEntries: [ArchiveEntry]
    ) -> ArchiveSnapshot {
        var notes: [String] = []
        var entries = rawEntries
        var isTruncated = false

        if options.hidesAppleDoubleFiles {
            let before = entries.count
            entries = entries.filter { !(($0.path as NSString).lastPathComponent.hasPrefix("._")) }
            let hidden = before - entries.count
            if hidden > 0 {
                notes.append("\(hidden) macOS metadata file\(hidden == 1 ? "" : "s") hidden.")
            }
        }

        let totalEntryCount = entries.count

        if entries.count > options.maxEntries {
            entries = Array(entries.prefix(options.maxEntries))
            isTruncated = true
            notes.append("Showing the first \(options.maxEntries) of \(totalEntryCount) items.")
        }

        let root = ArchiveTreeBuilder().build(entries: entries, rootName: url.lastPathComponent)
        let total = entries.reduce(UInt64(0)) { $0 + ($1.size ?? 0) }

        return ArchiveSnapshot(
            url: url,
            format: format,
            fileSize: fileSize,
            entries: entries,
            root: root,
            totalEntryCount: totalEntryCount,
            isTruncated: isTruncated,
            totalUncompressedSize: total,
            notes: notes
        )
    }

    // MARK: - Helpers

    private static func fileSize(of url: URL) throws -> UInt64 {
        do {
            if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                return UInt64(size)
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attributes[.size] as? NSNumber {
                return size.uint64Value
            }
        } catch {
            // Swallowed deliberately: the caller only needs to know it cannot read the file.
            throw ArchiveInspectionError.inaccessible(url)
        }
        throw ArchiveInspectionError.inaccessible(url)
    }

    private static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription {
            return text
        }
        return String(describing: error)
    }
}

// MARK: - Mapping

extension ArchiveEntryKind {
    init(_ type: ContainerEntryType) {
        switch type {
        case .directory: self = .directory
        case .symbolicLink: self = .symlink
        case .hardLink: self = .hardLink
        case .regular: self = .file
        default: self = .other
        }
    }
}

