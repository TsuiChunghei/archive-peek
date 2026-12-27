import Foundation
import TrashCore

/// One child of a folder being browsed inside the app.
///
/// Deliberately lighter than `TrashItem`: items inside a trashed folder carry no
/// put-back record of their own, and the only thing the browser needs from them is
/// enough metadata to show a row and pick a preview engine.
struct DirectoryEntry: Identifiable, Hashable, Sendable {

    let url: URL
    let name: String
    let isDirectory: Bool
    let size: UInt64?
    let kind: TrashItemKind

    var id: String { url.path }

    /// Folders carry no suffix, matching `TrashItem.extensionLabel`; an application
    /// carries its own, because it is not a folder.
    var extensionLabel: String {
        if kind == .application { return "app" }
        return isDirectory ? "" : url.pathExtension.lowercased()
    }

    var sizeDescription: String {
        guard let size else { return isDirectory ? "—" : "0 bytes" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}

/// Reads folder contents off the main actor, with a small cache so walking back and
/// forth through a tree does not re-stat the same directory every time.
actor FolderContentsLoader {

    static let shared = FolderContentsLoader()

    private var cache: [URL: [DirectoryEntry]] = [:]

    /// - Returns: the children of `url`, folders first then by name, or `nil` when the
    ///   directory cannot be read at all (permissions, or it vanished mid-browse).
    func load(at url: URL, limit: Int = 5_000) -> [DirectoryEntry]? {
        if let cached = cache[url] { return cached }

        guard let contents = Self.read(url: url, limit: limit) else { return nil }
        cache[url] = contents
        return contents
    }

    func invalidate(_ url: URL) {
        cache[url] = nil
    }

    func invalidateAll() {
        cache.removeAll()
    }

    // MARK: - Reading

    private static func read(url: URL, limit: Int) -> [DirectoryEntry]? {
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey,
        ]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return nil
        }

        var entries: [DirectoryEntry] = []
        entries.reserveCapacity(min(urls.count, limit))

        for child in urls {
            if entries.count >= limit { break }
            // Finder hides these; showing them would only add noise to a browser.
            if child.lastPathComponent == ".DS_Store" { continue }

            let values = try? child.resourceValues(forKeys: Set(keys))
            let isSymbolicLink = values?.isSymbolicLink ?? false
            // A symlink to a folder should be browsable, so resolve through the link
            // before deciding what it is.
            let isDirectory = isSymbolicLink
                ? Self.resolvesToDirectory(child)
                : (values?.isDirectory ?? false)

            let size = values?.fileSize.map { UInt64($0) }
            let classified = TrashItemClassifier.classify(url: child, isDirectory: isDirectory)

            entries.append(
                DirectoryEntry(
                    url: child,
                    name: child.lastPathComponent,
                    isDirectory: isDirectory,
                    size: isDirectory ? nil : size,
                    kind: classified.kind
                )
            )
        }

        entries.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return entries
    }

    /// Follows a symlink to decide whether it points at a directory. A broken link is
    /// reported as a file, which is what the row needs to show for it.
    private static func resolvesToDirectory(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else {
            return false
        }
        return isDirectory.boolValue
    }
}
