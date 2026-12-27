import Foundation

/// What the "Show Original Location" action can do, given the recorded put-back path.
///
/// Windows' Recycle Bin can open the folder an item was deleted from because Windows
/// records the full original path for every item. macOS does not: only Finder writes a
/// put-back record into the trash's `.DS_Store` (and only for items it trashed itself).
/// So the action often has nowhere to go — and reporting *why* is better than a button
/// that silently does nothing.
public enum OriginalLocationStatus: Equatable, Sendable {

    /// A recorded original path whose parent folder still exists.
    case available(path: String, directory: String)

    /// The path was recorded, but the folder no longer exists (renamed, deleted, or on
    /// an unmounted volume).
    case missingFolder(originalPath: String)

    /// macOS recorded nothing for this item (`rm`, Terminal, other tools), so the app
    /// cannot know where it came from.
    case notRecorded
}

public enum OriginalLocation {

    public static func resolve(
        originalPath: String?,
        fileExists: (String) -> Bool
    ) -> OriginalLocationStatus {
        guard let originalPath, !originalPath.isEmpty else { return .notRecorded }
        let directory = URL(fileURLWithPath: originalPath).deletingLastPathComponent().path
        guard !directory.isEmpty, fileExists(directory) else {
            return .missingFolder(originalPath: originalPath)
        }
        return .available(path: originalPath, directory: directory)
    }

    public static func resolve(for item: TrashItem) -> OriginalLocationStatus {
        resolve(originalPath: item.originalPath) { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
    }
}
