import Foundation

public enum ArchiveEntryKind: String, Sendable, CaseIterable {
    case file
    case directory
    case symlink
    case hardLink
    case other

    public var isContainer: Bool { self == .directory }
}

/// One entry inside an archive. Deliberately metadata-only — never holds file data —
/// so a listing of a 4 GB archive stays in the low megabytes.
public struct ArchiveEntry: Sendable, Hashable, Identifiable {

    /// Normalised, archive-relative path. Always relative, never contains `..`.
    public let path: String
    public let size: UInt64?
    public let compressedSize: UInt64?
    public let modificationDate: Date?
    public let kind: ArchiveEntryKind
    public let permissions: UInt32?
    public let compressionMethod: String?
    public let crc: UInt32?
    public let linkTarget: String?

    public init(
        path: String,
        size: UInt64?,
        compressedSize: UInt64? = nil,
        modificationDate: Date? = nil,
        kind: ArchiveEntryKind = .file,
        permissions: UInt32? = nil,
        compressionMethod: String? = nil,
        crc: UInt32? = nil,
        linkTarget: String? = nil
    ) {
        self.path = ArchivePath.normalize(path)
        self.size = size
        // Normalisation drops the trailing slash, so the "this is a folder" hint has to be
        // resolved here — otherwise a ZIP/TAR directory entry that carries no explicit
        // type ends up displayed as a file.
        let impliesDirectory = path.hasSuffix("/") || path.hasSuffix("\\")
        self.kind = (impliesDirectory && kind == .file) ? .directory : kind
        self.compressedSize = compressedSize
        self.modificationDate = modificationDate
        self.permissions = permissions
        self.compressionMethod = compressionMethod
        self.crc = crc
        self.linkTarget = linkTarget
    }

    public var id: String { path }

    public var name: String {
        (path as NSString).lastPathComponent
    }

    /// True when this entry is a directory, either declared as such or implied by a trailing slash.
    public var isDirectory: Bool { kind == .directory }

    /// Returns a copy carrying a different kind, used when a trailing slash overrides
    /// what the archive claimed.
    public func retyped(as kind: ArchiveEntryKind) -> ArchiveEntry {
        ArchiveEntry(
            path: path,
            size: size,
            compressedSize: compressedSize,
            modificationDate: modificationDate,
            kind: kind,
            permissions: permissions,
            compressionMethod: compressionMethod,
            crc: crc,
            linkTarget: linkTarget
        )
    }
}

// MARK: - Path hygiene

public enum ArchivePath: Sendable {

    /// Makes an archive-relative path safe to use as a tree key.
    ///
    /// Archives in the wild are messy: `./foo`, `/foo`, `foo//bar`, `../foo`, and
    /// backslash-separated Windows paths all show up. Everything is flattened to a
    /// forward-slash relative path so the tree builder sees one canonical form.
    public static func normalize(_ raw: String) -> String {
        let unified = raw.replacingOccurrences(of: "\\", with: "/")
        var components = unified.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        components = components.filter { $0 != "." && $0 != ".." }
        return components.joined(separator: "/")
    }

    public static func components(of path: String) -> [String] {
        normalize(path).split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// Strips compressor suffixes to guess the name of a bare compressed file.
    /// `report.tar.gz` -> `report`, `notes.txt.gz` -> `notes.txt`, `data` -> `data`.
    public static func strippingCompressionSuffix(_ fileName: String) -> String {
        let suffixes = [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".tbz2", ".tbz",
                        ".txz", ".gz", ".bz2", ".xz"]
        let lower = fileName.lowercased()
        for suffix in suffixes where lower.hasSuffix(suffix) {
            return String(fileName.dropLast(suffix.count))
        }
        return fileName
    }
}
