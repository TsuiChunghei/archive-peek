import Foundation

/// Everything that can go wrong while producing a listing.
///
/// The Quick Look extension maps these directly onto user-visible states, so the cases
/// are phrased in terms of what the user should be told rather than internal causes.
public enum ArchiveInspectionError: Error, LocalizedError, Sendable, Equatable {

    /// The file could not be opened at all (missing, or the sandbox refused access).
    case inaccessible(URL)
    /// The format is recognised but has no reader (RAR today).
    case unsupportedFormat(ArchiveFormat)
    /// We cannot tell what this file is.
    case unknownFormat(URL)
    /// Beyond the size guard; listing it would risk the extension being killed.
    case tooLarge(byteCount: UInt64, limit: UInt64)
    /// Parsing failed — truncated download, bad central directory, etc.
    case corrupt(ArchiveFormat, detail: String)
    /// The archive is encrypted, so the entry list cannot be read.
    case encrypted(ArchiveFormat)
    /// The archive has no entry with that name.
    case memberNotFound(String)
    /// The entry is bigger than a preview is willing to hold.
    case memberTooLarge(byteCount: UInt64, limit: UInt64)
    /// The entry uses a compression method this build cannot undo.
    case unsupportedCompression(ArchiveFormat, method: UInt16)

    public var errorDescription: String? {
        switch self {
        case .inaccessible(let url):
            return "Cannot open “\(url.lastPathComponent)”."
        case .unsupportedFormat(let format):
            return "\(format.displayName) archives are not supported yet."
        case .unknownFormat:
            return "This does not look like a supported archive."
        case .tooLarge(let byteCount, let limit):
            return "Archive is \(ArchiveFormatting.byteCount(byteCount)); the limit is \(ArchiveFormatting.byteCount(limit))."
        case .corrupt(let format, let detail):
            return "This \(format.displayName) archive appears to be damaged (\(detail))."
        case .encrypted(let format):
            return "This \(format.displayName) archive is encrypted."
        case .memberNotFound(let path):
            return "“\(path)” is not in this archive."
        case .memberTooLarge(let byteCount, let limit):
            return "This file is \(ArchiveFormatting.byteCount(byteCount)); the preview stops at \(ArchiveFormatting.byteCount(limit))."
        case .unsupportedCompression(let format, let method):
            return "This \(format.displayName) archive uses a compression method this build cannot undo (\(method))."
        }
    }

    /// Short label suitable for a preview panel's placeholder view.
    public var shortTitle: String {
        switch self {
        case .inaccessible: return "Unable to open"
        case .unsupportedFormat(let format): return "\(format.displayName) not supported"
        case .unknownFormat: return "Unknown format"
        case .tooLarge: return "Archive too large"
        case .corrupt: return "Damaged archive"
        case .encrypted: return "Encrypted archive"
        case .memberNotFound: return "Not in this archive"
        case .memberTooLarge: return "File too large"
        case .unsupportedCompression: return "Cannot unpack this file"
        }
    }
}
