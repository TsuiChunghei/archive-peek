import Foundation
import SWCompression

/// Sniffs an archive's format from its leading bytes, falling back to the filename extension.
///
/// Reading the first 512 bytes is enough for every format we care about: that covers the
/// ZIP local-file header, every compressor magic number, and the TAR "ustar" magic at
/// offset 257.
public struct ArchiveFormatDetector: Sendable {

    public init() {}

    /// Number of leading bytes required for reliable sniffing.
    public static let headerLength = 512

    public func detect(header: Data, fileName: String, useExtensionFallback: Bool = true) -> ArchiveFormat {
        if let byMagic = Self.detectByMagic(header) { return byMagic }
        return useExtensionFallback ? Self.detectByExtension(fileName) : .unknown
    }

    /// Sniffs the format of an in-memory payload from its leading bytes.
    ///
    /// There is no filename to fall back on, so only the unambiguous magic numbers
    /// count — a file that merely starts with "PK" is text, not a ZIP. This is what
    /// lets an archive inside an archive be recognised by what it is rather than by
    /// what it is called.
    public func detect(data: Data) -> ArchiveFormat {
        guard data.count >= 8 else { return .unknown }
        let b = [UInt8](data.prefix(Self.headerLength))

        if b.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
        if b.starts(with: [0x50, 0x4B, 0x03, 0x04]) || b.starts(with: [0x50, 0x4B, 0x05, 0x06]) {
            return .zip
        }
        if b.starts(with: [0x1F, 0x8B]) { return .gzip }
        if b.starts(with: [0x42, 0x5A, 0x68]) { return .bzip2 }
        if b.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .xz }
        if b.count > 262, Array(b[257...261]) == Array("ustar".utf8) { return .tar }
        return .unknown
    }

    /// Reads only the leading bytes of `url` — cheap enough to call on every candidate file.
    public func detect(fileAt url: URL, useExtensionFallback: Bool = true) throws -> ArchiveFormat {
        guard let handle = FileHandle(forReadingAtPath: url.path) else {
            throw ArchiveInspectionError.inaccessible(url)
        }
        defer { try? handle.close() }

        let header: Data = (try? handle.read(upToCount: Self.headerLength)) ?? Data()
        return detect(header: header, fileName: url.lastPathComponent, useExtensionFallback: useExtensionFallback)
    }

    // MARK: - Magic numbers

    static func detectByMagic(_ header: Data) -> ArchiveFormat? {
        guard header.count >= 8 else { return nil }

        let b = [UInt8](header)

        // 7z must be tested before ZIP: both start with an ASCII digit-free signature,
        // but "7z\xBC\xAF\x27\x1C" is unambiguous.
        if b.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
        if b.starts(with: [0x52, 0x61, 0x72, 0x21]) { return .rar }              // "Rar!"
        if b.starts(with: [0x50, 0x4B]) { return .zip }                          // "PK" (03 04 / 05 06 / 07 08)
        if b.starts(with: [0x1F, 0x8B]) { return .gzip }
        if b.starts(with: [0x42, 0x5A, 0x68]) { return .bzip2 }                  // "BZh"
        if b.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .xz }

        // TAR keeps "ustar" at offset 257 (GNU/old format may leave it blank — those fall
        // through to the extension fallback, or are caught later by trial parsing).
        if b.count > 262 {
            let magic = Array(b[257...261])
            if magic == Array("ustar".utf8) { return .tar }
        }
        return nil
    }

    // MARK: - Extension fallback

    static func detectByExtension(_ fileName: String) -> ArchiveFormat {
        let lower = fileName.lowercased()

        // Longest suffixes first so ".tar.gz" wins over ".gz".
        let table: [(suffix: String, format: ArchiveFormat)] = [
            (".tar.gz", .tarGzip), (".tar.bz2", .tarBzip2), (".tar.xz", .tarXZ),
            (".tgz", .tarGzip), (".tbz", .tarBzip2), (".tbz2", .tarBzip2), (".txz", .tarXZ),
            (".zip", .zip), (".tar", .tar),
            (".gz", .gzip), (".bz2", .bzip2), (".xz", .xz),
            (".7z", .sevenZip), (".rar", .rar),
        ]
        for entry in table where lower.hasSuffix(entry.suffix) {
            return entry.format
        }
        return .unknown
    }

    // MARK: - TAR probing

    /// Decides whether an already-decompressed payload is a TAR container.
    ///
    /// Used for the second detection stage on `*.gz` / `*.bz2` / `*.xz`: those may hold
    /// either a bare file or a whole TAR.
    static func isTarContainer(_ data: Data) -> Bool {
        guard data.count >= 512 else { return false }

        let b = [UInt8](data.prefix(512))
        if b.count > 262, Array(b[257...261]) == Array("ustar".utf8) { return true }

        // Pre-ustar / oddly-padded tars: try parsing, but only when the length is a sane
        // multiple of the TAR block size so we never punish large non-tar payloads.
        guard data.count % 512 == 0, data.count <= 64 * 1024 * 1024 else { return false }
        return (try? TarContainer.info(container: data)) != nil
    }
}
