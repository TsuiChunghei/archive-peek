import Foundation
import SWCompression

/// Reads the *contents* of one entry inside an archive.
///
/// The listing side (`ArchiveInspector`) is metadata only, on purpose: nothing is
/// decompressed until the user asks for a file. This type is that ask — one member at a
/// time, so looking at one small text file inside a 2 GB archive costs the size of that
/// text file, not the size of the archive.
///
/// ZIP is read entry by entry (its central directory is parsed here, so only the
/// requested member is inflated). TAR is read by walking its 512-byte headers, which
/// needs no copy of the members that were not asked for. 7Z is solid — its stream can
/// only be decoded as a whole — so it is read in one go and refused when that would
/// cost more memory than a preview is worth.
public struct ArchiveMemberReader: Sendable {

    public let options: InspectOptions

    public init(options: InspectOptions = InspectOptions()) {
        self.options = options
    }

    /// The bytes of the entry at `path` inside the archive at `url`.
    ///
    /// - Throws: `ArchiveInspectionError.memberNotFound` when the archive has no such
    ///   entry, `.memberTooLarge` when the entry is bigger than a preview should hold,
    ///   and the usual `.corrupt` / `.encrypted` for a broken container.
    public func readMember(at path: String, in url: URL) throws -> Data {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { url.stopAccessingSecurityScopedResource() }
        }

        let format = try ArchiveFormatDetector()
            .detect(fileAt: url, useExtensionFallback: options.useExtensionFallback)
        guard format.isSupported else {
            throw ArchiveInspectionError.unsupportedFormat(format)
        }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard UInt64(data.count) <= options.maxArchiveBytes else {
            throw ArchiveInspectionError.tooLarge(
                byteCount: UInt64(data.count),
                limit: options.maxArchiveBytes
            )
        }

        return try readMember(at: path, in: data, format: format)
    }

    /// The bytes of the entry at `path` inside an archive that is already in memory.
    ///
    /// This is the path an archive inside an archive takes: the inner archive was read
    /// to show what it is, and its members are read out of that same buffer.
    public func readMember(at path: String, in data: Data, format: ArchiveFormat) throws -> Data {
        switch format {
        case .zip:
            return try zipMember(at: path, in: data)
        case .tar:
            return try tarMember(at: path, in: data)
        case .gzip, .bzip2, .xz, .tarGzip, .tarBzip2, .tarXZ:
            return try compressedMember(at: path, in: data, format: format)
        case .sevenZip:
            return try sevenZipMember(at: path, in: data)
        case .rar, .unknown:
            throw ArchiveInspectionError.unsupportedFormat(format)
        }
    }

    // MARK: - ZIP

    private func zipMember(at path: String, in data: Data) throws -> Data {
        let wanted = ArchivePath.normalize(path)
        let directory = try ZipDirectory(data: data)
        guard let entry = directory.entry(named: wanted) else {
            throw ArchiveInspectionError.memberNotFound(path)
        }
        guard entry.flags & 0x1 == 0 else {
            throw ArchiveInspectionError.encrypted(.zip)
        }
        guard entry.uncompressedSize <= options.maxMemberBytes else {
            throw ArchiveInspectionError.memberTooLarge(
                byteCount: entry.uncompressedSize,
                limit: options.maxMemberBytes
            )
        }

        do {
            return try directory.extract(entry, from: data)
        } catch let error as ArchiveInspectionError {
            // An entry that cannot be inflated on its own — an exotic compression method,
            // say — is still worth a try: the whole container can be opened instead.
            guard let payload = try? openWholeZipMember(named: wanted, in: data) else {
                throw error
            }
            return payload
        }
    }

    /// Last resort: open the whole container and pick the member out of it.
    private func openWholeZipMember(named wanted: String, in data: Data) throws -> Data {
        let entries = try ZipContainer.open(container: data)
        guard let entry = entries.first(where: { ArchivePath.normalize($0.info.name) == wanted }) else {
            throw ArchiveInspectionError.memberNotFound(wanted)
        }
        guard let payload = entry.data else {
            throw ArchiveInspectionError.corrupt(.zip, detail: "entry has no contents")
        }
        return payload
    }

    // MARK: - TAR

    private func tarMember(at path: String, in data: Data) throws -> Data {
        let payload = try TarScanner.member(at: path, in: data)
        guard UInt64(payload.count) <= options.maxMemberBytes else {
            throw ArchiveInspectionError.memberTooLarge(
                byteCount: UInt64(payload.count),
                limit: options.maxMemberBytes
            )
        }
        return payload
    }

    // MARK: - Single-file compressors

    /// `.gz` / `.bz2` / `.xz`, with or without a TAR inside.
    private func compressedMember(at path: String, in data: Data, format: ArchiveFormat) throws -> Data {
        let compressor = format.outerCompressor ?? format
        let payload = try ArchivePayloadDecoder.decompress(data, using: compressor, options: options)

        // A `.gz` may hold a whole TAR rather than a single file.
        if ArchiveFormatDetector.isTarContainer(payload) {
            return try tarMember(at: path, in: payload)
        }

        guard UInt64(payload.count) <= options.maxMemberBytes else {
            throw ArchiveInspectionError.memberTooLarge(
                byteCount: UInt64(payload.count),
                limit: options.maxMemberBytes
            )
        }
        return payload
    }

    // MARK: - 7Z

    /// 7Z streams are solid: the members cannot be decoded one by one, so the whole
    /// container has to be opened. That is only worth it while the result stays small.
    private func sevenZipMember(at path: String, in data: Data) throws -> Data {
        let wanted = ArchivePath.normalize(path)
        let entries: [SevenZipEntry]
        do {
            entries = try SevenZipContainer.open(container: data)
        } catch let error as SevenZipError {
            switch error {
            case .encryptionNotSupported:
                throw ArchiveInspectionError.encrypted(.sevenZip)
            case .compressionNotSupported:
                throw ArchiveInspectionError.corrupt(.sevenZip, detail: "unsupported compression method")
            default:
                throw ArchiveInspectionError.corrupt(.sevenZip, detail: String(describing: error))
            }
        } catch {
            throw ArchiveInspectionError.corrupt(.sevenZip, detail: String(describing: error))
        }

        let total = entries.reduce(UInt64(0)) { $0 + UInt64($1.info.size ?? 0) }
        guard total <= options.maxDecodedBytes else {
            throw ArchiveInspectionError.memberTooLarge(byteCount: total, limit: options.maxDecodedBytes)
        }

        guard let entry = entries.first(where: { ArchivePath.normalize($0.info.name) == wanted }) else {
            throw ArchiveInspectionError.memberNotFound(path)
        }
        guard let payload = entry.data else {
            throw ArchiveInspectionError.corrupt(.sevenZip, detail: "entry has no contents")
        }
        return payload
    }
}

// MARK: - Shared decompression

/// The outer compressor layer, shared by the listing and the member reader.
enum ArchivePayloadDecoder {

    static func decompress(
        _ data: Data,
        using format: ArchiveFormat,
        options: InspectOptions
    ) throws -> Data {
        guard UInt64(data.count) <= options.maxArchiveBytes else {
            throw ArchiveInspectionError.tooLarge(
                byteCount: UInt64(data.count),
                limit: options.maxArchiveBytes
            )
        }

        let payload: Data
        do {
            switch format {
            case .gzip: payload = try GzipArchive.unarchive(archive: data)
            case .bzip2: payload = try BZip2.decompress(data: data)
            case .xz: payload = try XZArchive.unarchive(archive: data)
            default: payload = data
            }
        } catch {
            throw ArchiveInspectionError.corrupt(format, detail: String(describing: error))
        }

        guard UInt64(payload.count) <= options.maxDecompressedBytes else {
            throw ArchiveInspectionError.tooLarge(
                byteCount: UInt64(payload.count),
                limit: options.maxDecompressedBytes
            )
        }
        return payload
    }
}

// MARK: - ZIP central directory

/// One entry of a ZIP central directory.
private struct ZipDirectoryEntry {
    let name: String
    let flags: UInt16
    let method: UInt16
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let localHeaderOffset: UInt64
}

/// The ZIP central directory, parsed on its own so that one member can be inflated
/// without touching the rest of the container.
private struct ZipDirectory {

    private let entries: [ZipDirectoryEntry]

    init(data: Data) throws {
        guard let end = Self.endOfCentralDirectory(in: data) else {
            throw ArchiveInspectionError.corrupt(.zip, detail: "no end of central directory")
        }

        var entryCount = Int(data.uint16LE(at: end + 10) ?? 0)
        var directoryOffset = Int(data.uint32LE(at: end + 16) ?? 0)

        // ZIP64: the classic fields are saturated and the real values live in a separate
        // record that the locator in front of the EOCD points at.
        if entryCount == 0xFFFF || directoryOffset == 0xFFFF_FFFF {
            let locator = end - 20
            guard locator >= 0,
                  data.uint32LE(at: locator) == 0x0706_4b50,
                  let zip64 = data.uint64LE(at: locator + 8),
                  zip64 <= UInt64(Int.max),
                  data.uint32LE(at: Int(zip64)) == 0x0606_4b50 else {
                throw ArchiveInspectionError.corrupt(.zip, detail: "missing ZIP64 directory")
            }
            let zip64Offset = Int(zip64)
            entryCount = Int(data.uint64LE(at: zip64Offset + 32) ?? 0)
            directoryOffset = Int(data.uint64LE(at: zip64Offset + 48) ?? 0)
        }

        var parsed: [ZipDirectoryEntry] = []
        var cursor = directoryOffset

        for _ in 0..<entryCount {
            guard data.uint32LE(at: cursor) == 0x0201_4b50 else { break }
            let flags = data.uint16LE(at: cursor + 8) ?? 0
            let method = data.uint16LE(at: cursor + 10) ?? 0
            var compressedSize = UInt64(data.uint32LE(at: cursor + 20) ?? 0)
            var uncompressedSize = UInt64(data.uint32LE(at: cursor + 24) ?? 0)
            let nameLength = Int(data.uint16LE(at: cursor + 28) ?? 0)
            let extraLength = Int(data.uint16LE(at: cursor + 30) ?? 0)
            let commentLength = Int(data.uint16LE(at: cursor + 32) ?? 0)
            var localOffset = UInt64(data.uint32LE(at: cursor + 42) ?? 0)
            let nameStart = cursor + 46

            guard let nameData = data.bytes(in: nameStart..<(nameStart + nameLength)) else {
                throw ArchiveInspectionError.corrupt(.zip, detail: "truncated directory entry")
            }

            // The ZIP64 extra field repeats the values that did not fit in 32 bits.
            var extraCursor = nameStart + nameLength
            let extraEnd = extraCursor + extraLength
            while extraCursor + 4 <= extraEnd {
                let headerID = data.uint16LE(at: extraCursor) ?? 0
                let size = Int(data.uint16LE(at: extraCursor + 2) ?? 0)
                if headerID == 0x0001 {
                    var field = extraCursor + 4
                    if uncompressedSize == 0xFFFF_FFFF, let value = data.uint64LE(at: field) {
                        uncompressedSize = value
                        field += 8
                    }
                    if compressedSize == 0xFFFF_FFFF, let value = data.uint64LE(at: field) {
                        compressedSize = value
                        field += 8
                    }
                    if localOffset == 0xFFFF_FFFF, let value = data.uint64LE(at: field) {
                        localOffset = value
                    }
                    break
                }
                extraCursor += 4 + size
            }

            parsed.append(
                ZipDirectoryEntry(
                    name: String(decoding: nameData, as: UTF8.self),
                    flags: flags,
                    method: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localOffset
                )
            )

            cursor = nameStart + nameLength + extraLength + commentLength
        }

        self.entries = parsed
    }

    func entry(named wanted: String) -> ZipDirectoryEntry? {
        entries.first { ArchivePath.normalize($0.name) == wanted }
    }

    /// Inflates one member, using only the bytes that belong to it.
    func extract(_ entry: ZipDirectoryEntry, from data: Data) throws -> Data {
        let headerOffset = Int(entry.localHeaderOffset)
        guard data.uint32LE(at: headerOffset) == 0x0403_4b50 else {
            throw ArchiveInspectionError.corrupt(.zip, detail: "bad local file header")
        }
        let nameLength = Int(data.uint16LE(at: headerOffset + 26) ?? 0)
        let extraLength = Int(data.uint16LE(at: headerOffset + 28) ?? 0)
        let start = headerOffset + 30 + nameLength + extraLength
        let end = start + Int(entry.compressedSize)
        guard let compressed = data.bytes(in: start..<end) else {
            throw ArchiveInspectionError.corrupt(.zip, detail: "truncated entry")
        }

        let payload: Data
        switch entry.method {
        case 0:
            payload = compressed
        case 8:
            payload = try Deflate.decompress(data: compressed)
        case 12:
            payload = try BZip2.decompress(data: compressed)
        case 14:
            payload = try Self.lzmaPayload(compressed, uncompressedSize: entry.uncompressedSize)
        default:
            throw ArchiveInspectionError.unsupportedCompression(.zip, method: entry.method)
        }

        if entry.uncompressedSize > 0, UInt64(payload.count) != entry.uncompressedSize {
            throw ArchiveInspectionError.corrupt(.zip, detail: "size mismatch")
        }
        return payload
    }

    /// ZIP wraps LZMA in its own header; SWCompression wants the plain `.lzma` layout.
    private static func lzmaPayload(_ compressed: Data, uncompressedSize: UInt64) throws -> Data {
        guard compressed.count > 9 else {
            throw ArchiveInspectionError.corrupt(.zip, detail: "truncated LZMA entry")
        }
        let bytes = [UInt8](compressed)
        let propertiesSize = Int(bytes[2]) | (Int(bytes[3]) << 8)
        guard propertiesSize >= 5, bytes.count >= 4 + propertiesSize else {
            throw ArchiveInspectionError.corrupt(.zip, detail: "bad LZMA header")
        }

        var header = Data(bytes[4..<(4 + propertiesSize)])
        for shift in stride(from: 0, to: 64, by: 8) {
            header.append(UInt8((uncompressedSize >> UInt64(shift)) & 0xFF))
        }
        header.append(contentsOf: bytes[(4 + propertiesSize)...])
        return try LZMA.decompress(data: header)
    }

    /// Finds the end-of-central-directory record by scanning backwards.
    private static func endOfCentralDirectory(in data: Data) -> Int? {
        let signature: UInt32 = 0x0605_4b50
        // The record is 22 bytes plus a comment of up to 65 535 bytes.
        let lowest = max(0, data.count - (22 + 65_535))
        var offset = data.count - 22
        while offset >= lowest {
            if data.uint32LE(at: offset) == signature { return offset }
            offset -= 1
        }
        return nil
    }
}

// MARK: - TAR

/// Walks the 512-byte headers of a TAR container and returns one member's bytes.
///
/// TAR members are stored uncompressed, so the member's bytes are already in the
/// container — no second copy of the archive is needed to show one of them.
private enum TarScanner {

    static func member(at path: String, in data: Data) throws -> Data {
        let wanted = ArchivePath.normalize(path)
        var offset = 0
        var pendingName: String?

        // Every field is read at its absolute offset in the archive: a Data slice keeps
        // the indices of the buffer it came from, so offsets inside a header would
        // otherwise point outside the slice.
        while offset + 512 <= data.count {
            let header = data[offset..<(offset + 512)]
            // Two zero blocks end the archive.
            if header.allSatisfy({ $0 == 0 }) { break }

            let name = Self.cString(data, at: offset, length: 100)
            let rawSize = Self.octal(data, at: offset + 124, length: 12)
            let typeFlag = data[offset + 156]
            let magic = String(decoding: data[(offset + 257)..<(offset + 263)], as: UTF8.self)
            let prefix = magic.hasPrefix("ustar") ? Self.cString(data, at: offset + 345, length: 155) : ""

            let dataStart = offset + 512
            let size = Int(clamping: rawSize)
            let padded = (size + 511) / 512 * 512

            switch typeFlag {
            case 0x4C: // "L" — GNU long name for the next entry
                let block = data.bytes(in: dataStart..<min(dataStart + size, data.count))
                if let block {
                    pendingName = String(decoding: block, as: UTF8.self)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                }
            case 0x78: // "x" — pax extended header; it may carry the real path
                let block = data.bytes(in: dataStart..<min(dataStart + size, data.count))
                pendingName = block.flatMap { Self.paxPath($0) } ?? pendingName
            case 0x35: // "5" — a directory
                break
            default:
                let full = pendingName ?? (prefix.isEmpty ? name : "\(prefix)/\(name)")
                pendingName = nil
                if ArchivePath.normalize(full) == wanted {
                    guard let payload = data.bytes(in: dataStart..<min(dataStart + size, data.count)) else {
                        throw ArchiveInspectionError.corrupt(.tar, detail: "truncated entry")
                    }
                    return payload
                }
            }

            offset = dataStart + padded
        }

        throw ArchiveInspectionError.memberNotFound(path)
    }

    /// Reads a NUL-terminated string out of a fixed-width field.
    private static func cString(_ bytes: Data, at start: Int, length: Int) -> String {
        guard start < bytes.count else { return "" }
        let upper = min(start + length, bytes.count)
        let end = bytes[start..<upper].firstIndex(of: 0) ?? upper
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    /// Reads an octal number out of a fixed-width field.
    ///
    /// Sizes above 8 GB use a base-256 encoding instead, which the high bit of the
    /// first byte marks.
    private static func octal(_ bytes: Data, at start: Int, length: Int) -> UInt64 {
        guard start < bytes.count else { return 0 }
        let field = Array(bytes[start..<min(start + length, bytes.count)])
        guard let first = field.first else { return 0 }

        if first & 0x80 != 0 {
            var value: UInt64 = 0
            for byte in field.dropFirst() { value = (value << 8) | UInt64(byte) }
            return value & 0x00FF_FFFF_FFFF_FFFF
        }

        var value: UInt64 = 0
        for byte in field {
            guard byte >= 0x30, byte <= 0x37 else { break }
            value = (value << 3) | UInt64(byte - 0x30)
        }
        return value
    }

    /// The `path=` record of a pax extended header, when it has one.
    private static func paxPath(_ bytes: Data) -> String? {
        let text = String(decoding: bytes, as: UTF8.self)
        for record in text.split(separator: "\n") {
            let parts = record.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0] == "path" else { continue }
            return String(parts[1])
        }
        return nil
    }
}

// MARK: - Byte access

private extension Data {

    /// A little-endian 16-bit value, or `nil` when the offset is out of bounds.
    func uint16LE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    /// A little-endian 32-bit value, or `nil` when the offset is out of bounds.
    func uint32LE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(self[offset + index]) << (8 * UInt32(index)) }
        return value
    }

    /// A little-endian 64-bit value, or `nil` when the offset is out of bounds.
    func uint64LE(at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= count else { return nil }
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(self[offset + index]) << (8 * UInt64(index)) }
        return value
    }

    /// A slice of the data, or `nil` when the range does not fit.
    ///
    /// The slice shares the original buffer, so handing out a member of a memory-mapped
    /// archive does not copy the archive.
    func bytes(in range: Range<Int>) -> Data? {
        guard range.lowerBound >= 0, range.upperBound <= count, range.lowerBound <= range.upperBound else {
            return nil
        }
        return self[range]
    }
}
