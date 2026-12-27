import Foundation

/// The result of listing an archive: metadata plus a display tree, but never file data.
public struct ArchiveSnapshot: Sendable {

    public let url: URL
    public let format: ArchiveFormat

    /// Size of the archive on disk.
    public let fileSize: UInt64

    /// Flat list actually retained, capped by `InspectOptions.maxEntries`.
    public let entries: [ArchiveEntry]

    /// Root of the display tree; its `name` is the archive filename.
    public let root: ArchiveNode

    /// Entry count reported by the archive before truncation.
    public let totalEntryCount: Int

    public let isTruncated: Bool

    /// Sum of every entry's uncompressed size (may exceed `fileSize` — that is the point).
    public let totalUncompressedSize: UInt64

    /// Human-readable remarks worth surfacing in the preview (truncation, recovery, etc.).
    public let notes: [String]

    public init(
        url: URL,
        format: ArchiveFormat,
        fileSize: UInt64,
        entries: [ArchiveEntry],
        root: ArchiveNode,
        totalEntryCount: Int,
        isTruncated: Bool,
        totalUncompressedSize: UInt64,
        notes: [String]
    ) {
        self.url = url
        self.format = format
        self.fileSize = fileSize
        self.entries = entries
        self.root = root
        self.totalEntryCount = totalEntryCount
        self.isTruncated = isTruncated
        self.totalUncompressedSize = totalUncompressedSize
        self.notes = notes
    }

    public var compressionRatio: Double? {
        guard totalUncompressedSize > 0, fileSize > 0 else { return nil }
        return Double(totalUncompressedSize) / Double(fileSize)
    }

    public var subtitle: String {
        ArchiveFormatting.summary(itemCount: totalEntryCount, byteCount: totalUncompressedSize)
    }
}

/// Resource ceilings for a single inspection.
///
/// A Quick Look extension runs in a process with a tight memory budget and a watchdog;
/// blowing either gets it killed and the user sees "Preview not available". These
/// defaults are deliberately conservative.
public struct InspectOptions: Sendable, Equatable {

    /// Maximum number of entries retained. Anything beyond is dropped and flagged.
    public var maxEntries: Int = 5_000

    /// Refuse to map an archive larger than this.
    public var maxArchiveBytes: UInt64 = 2 * 1_024 * 1_024 * 1_024

    /// Refuse to decompress a single-file payload larger than this.
    public var maxDecompressedBytes: UInt64 = 512 * 1_024 * 1_024

    /// Refuse to hand back a single member larger than this. A preview shows the head
    /// of a file, not all of it, so a huge member is not worth holding in memory.
    public var maxMemberBytes: UInt64 = 64 * 1_024 * 1_024

    /// Budget for formats that can only be decoded as a whole (7Z is solid). Bigger
    /// than a member, because the whole payload has to exist at once.
    public var maxDecodedBytes: UInt64 = 256 * 1_024 * 1_024

    /// Fall back to the filename extension when magic bytes are inconclusive.
    public var useExtensionFallback: Bool = true

    /// Drops `._foo` AppleDouble sidecar files that macOS `tar` sprinkles into archives.
    /// They are metadata, not content, and showing them doubles every entry count.
    public var hidesAppleDoubleFiles: Bool = true

    public init() {}
}
