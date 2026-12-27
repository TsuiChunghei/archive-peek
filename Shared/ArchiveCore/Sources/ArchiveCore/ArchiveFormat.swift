import Foundation

/// Formats ArchivePeek knows about.
///
/// `tarGzip` / `tarBzip2` / `tarXZ` are compound formats: a TAR container wrapped
/// in a single-file compressor. They are only discovered after the outer layer has
/// been decompressed, so detection happens in two stages.
public enum ArchiveFormat: String, Sendable, CaseIterable, Identifiable {

    case zip
    case tar
    case gzip
    case tarGzip
    case bzip2
    case tarBzip2
    case xz
    case tarXZ

    // Recognised from magic bytes. 7z is listed; RAR has no reader in SWCompression,
    // so it is reported as unsupported rather than mis-parsed.
    case sevenZip
    case rar

    case unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .tar: return "TAR"
        case .gzip: return "GZIP"
        case .tarGzip: return "TAR.GZ"
        case .bzip2: return "BZIP2"
        case .tarBzip2: return "TAR.BZ2"
        case .xz: return "XZ"
        case .tarXZ: return "TAR.XZ"
        case .sevenZip: return "7Z"
        case .rar: return "RAR"
        case .unknown: return "Unknown"
        }
    }

    /// Whether `ArchiveCore` can list the contents of this format today.
    public var isSupported: Bool {
        switch self {
        case .rar, .unknown: return false
        default: return true
        }
    }

    /// True for the compound `tar.*` formats.
    public var isTarWrapped: Bool {
        switch self {
        case .tarGzip, .tarBzip2, .tarXZ: return true
        default: return false
        }
    }

    /// Maps a single-file compressor to its tar-wrapped counterpart.
    public var tarVariant: ArchiveFormat {
        switch self {
        case .gzip: return .tarGzip
        case .bzip2: return .tarBzip2
        case .xz: return .tarXZ
        default: return self
        }
    }

    /// The outer compressor of a compound format.
    public var outerCompressor: ArchiveFormat? {
        switch self {
        case .tarGzip: return .gzip
        case .tarBzip2: return .bzip2
        case .tarXZ: return .xz
        default: return nil
        }
    }
}
