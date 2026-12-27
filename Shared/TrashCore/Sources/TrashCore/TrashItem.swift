import Foundation
import UniformTypeIdentifiers
import ArchiveCore

/// What kind of thing a trashed item is — drives which preview engine the app uses.
public enum TrashItemKind: String, Sendable, CaseIterable, Identifiable {
    case folder
    /// An application bundle — a directory named `*.app` that carries an icon, an
    /// identifier and metadata of its own. It is a directory on disk, but it is not
    /// a folder: the kind is what tells the two apart.
    case application
    case image
    case pdf
    case video
    case audio
    case text
    case archive
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .folder: return "Folder"
        case .application: return "Application"
        case .image: return "Image"
        case .pdf: return "PDF"
        case .video: return "Video"
        case .audio: return "Audio"
        case .text: return "Text"
        case .archive: return "Archive"
        case .other: return "File"
        }
    }

    public var symbolName: String {
        switch self {
        case .folder: return "folder"
        case .application: return "app"
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .video: return "film"
        case .audio: return "waveform"
        case .text: return "doc.text"
        case .archive: return "archivebox"
        case .other: return "doc"
        }
    }
}

/// One item sitting in a trash folder.
public struct TrashItem: Identifiable, Sendable, Hashable {

    public let url: URL
    public let locationID: String
    public let name: String
    public let isDirectory: Bool
    public let isSymbolicLink: Bool

    /// Logical size in bytes. `nil` for directories until measured.
    public let size: UInt64?
    /// Number of files underneath a directory, when measured.
    public let fileCount: Int?

    /// When the item entered this trash folder (`addedToDirectoryDate`). macOS records no
    /// explicit deletion timestamp anywhere readable, so this is the closest public value.
    public let deletedAt: Date?
    public let modifiedAt: Date?
    public let createdAt: Date?

    /// Original path recovered from the trash `.DS_Store` (`ptbL` + `ptbN`), if recorded.
    public let originalPath: String?

    /// The folder the item was deleted from — the "Original Location" column Windows'
    /// Recycle Bin shows. Derived from `originalPath`; `nil` means macOS left no put-back
    /// record (for example files removed by `rm`), **not** that the item had no origin.
    public var originalDirectory: String? {
        guard let originalPath else { return nil }
        return URL(fileURLWithPath: originalPath).deletingLastPathComponent().path
    }

    /// UTI identifier, when the system can determine one.
    public let typeIdentifier: String?
    public let kind: TrashItemKind

    public var id: String { url.path }

    /// The filename extension without the dot, lowercased, or `""` when there is none.
    ///
    /// Folders never carry a suffix here — they are told apart by their icon instead.
    /// An application does carry one: its `.app` suffix is the thing that marks it
    /// apart from an ordinary folder.
    public var extensionLabel: String {
        if kind == .application { return "app" }
        return isDirectory ? "" : url.pathExtension.lowercased()
    }

    public init(
        url: URL,
        locationID: String,
        name: String,
        isDirectory: Bool,
        isSymbolicLink: Bool,
        size: UInt64?,
        fileCount: Int?,
        deletedAt: Date?,
        modifiedAt: Date?,
        createdAt: Date? = nil,
        originalPath: String?,
        typeIdentifier: String?,
        kind: TrashItemKind
    ) {
        self.url = url
        self.locationID = locationID
        self.name = name
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
        self.size = size
        self.fileCount = fileCount
        self.deletedAt = deletedAt
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
        self.originalPath = originalPath
        self.typeIdentifier = typeIdentifier
        self.kind = kind
    }

    /// Returns a copy with a measured directory size.
    public func measured(size: UInt64, fileCount: Int) -> TrashItem {
        TrashItem(
            url: url,
            locationID: locationID,
            name: name,
            isDirectory: isDirectory,
            isSymbolicLink: isSymbolicLink,
            size: size,
            fileCount: fileCount,
            deletedAt: deletedAt,
            modifiedAt: modifiedAt,
            createdAt: createdAt,
            originalPath: originalPath,
            typeIdentifier: typeIdentifier,
            kind: kind
        )
    }
}

/// Decides which preview engine can handle a file.
///
/// Deliberately does **not** ask Quick Look: the whole point of this app is to keep
/// working when the system Quick Look path refuses a file, so the common formats are
/// classified (and later rendered) with framework-level readers of their own.
public enum TrashItemClassifier {

    /// Extensions macOS has no useful UTI for, or that map to something misleading
    /// (`.bin` resolves to MacBinary, which conforms to `public.archive`).
    private static let archiveExtensions: Set<String> = [
        "zip", "zipx", "tar", "gz", "tgz", "bz2", "tbz", "tbz2",
        "xz", "txz", "7z", "rar", "jar", "war", "apk",
    ]

    public static func classify(url: URL, isDirectory: Bool) -> (kind: TrashItemKind, typeIdentifier: String?) {
        if isDirectory {
            // A bundle is not a folder: it has an identifier, an icon and metadata
            // of its own, and macOS types it as `com.apple.application-bundle`.
            if isApplicationBundle(url) {
                return (.application, UTType.applicationBundle.identifier)
            }
            return (.folder, UTType.folder.identifier)
        }

        let type = UTType(filenameExtension: url.pathExtension)
        let identifier = type?.identifier

        if let type {
            if type.conforms(to: .pdf) { return (.pdf, identifier) }
            if type.conforms(to: .image) { return (.image, identifier) }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return (.video, identifier) }
            if type.conforms(to: .audio) { return (.audio, identifier) }
            if type.conforms(to: .text) { return (.text, identifier) }
        }

        // A known archive suffix already answers the kind question. Do not open the
        // file again just to sniff it: the previewer detects the exact format from
        // its bytes later, when the file is actually opened. This matters while a
        // folder full of archives is being scanned.
        if archiveExtensions.contains(url.pathExtension.lowercased()) {
            return (.archive, identifier)
        }

        // Magic bytes catch an archive with an unrelated or missing extension.
        if sniffArchiveFormat(url) != nil { return (.archive, identifier) }

        return (.other, identifier)
    }

    /// Whether this directory is an application bundle.
    ///
    /// The suffix alone does not prove it — a plain folder called `Backup.app` is
    /// still a folder — so the bundle has to carry an `Info.plist` as well. The
    /// system would answer the same question through LaunchServices, but
    /// `UTType(url:)` only exists from macOS 15 and this app targets macOS 14.
    private static func isApplicationBundle(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "app" else { return false }
        var isDirectory: ObjCBool = false
        let infoPlist = url.appendingPathComponent("Contents/Info.plist")
        guard FileManager.default.fileExists(atPath: infoPlist.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return false }
        return true
    }

    private static func sniffArchiveFormat(_ url: URL) -> ArchiveFormat? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 512), !header.isEmpty else { return nil }
        let format = ArchiveFormatDetector().detect(
            header: header,
            fileName: url.lastPathComponent,
            useExtensionFallback: false
        )
        return format == .unknown ? nil : format
    }
}
