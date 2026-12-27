import Foundation

/// A place where macOS keeps trashed items.
public struct TrashLocation: Identifiable, Sendable, Hashable {

    public enum Kind: String, Sendable {
        /// The current user's home trash (`~/.Trash`).
        case home
        /// A per-user trash folder on another mounted volume (`<volume>/.Trashes/<uid>`).
        case volume
    }

    public let url: URL
    public let kind: Kind
    public let volumeName: String

    public var id: String { url.path }

    public var displayName: String {
        switch kind {
        case .home: return "Home Trash"
        case .volume: return volumeName.isEmpty ? "External Trash" : "\(volumeName) Trash"
        }
    }

    public init(url: URL, kind: Kind, volumeName: String) {
        self.url = url
        self.kind = kind
        self.volumeName = volumeName
    }
}

/// Finds every trash folder this user can see.
///
/// macOS does not keep all trash in one place: the boot volume uses `~/.Trash`, while
/// every other mounted volume has its own `.Trashes/<uid>` folder.
public enum TrashLocator {

    /// A location the app may read even when the folder is currently unreadable, so the
    /// UI can show it and explain what is missing instead of silently hiding it.
    public static func discover() -> [TrashLocation] {
        var locations: [TrashLocation] = []

        let home = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/.Trash", isDirectory: true)
        locations.append(TrashLocation(url: home, kind: .home, volumeName: "Macintosh HD"))

        let uid = getuid()
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeNameKey, .volumeIsReadOnlyKey],
            options: [.skipHiddenVolumes]
        ) ?? []

        for volume in volumes where volume.path != "/" {
            let values = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeIsReadOnlyKey])
            if values?.volumeIsReadOnly == true { continue }

            let candidate = volume.appendingPathComponent(".Trashes", isDirectory: true)
                .appendingPathComponent(String(uid), isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }

            locations.append(
                TrashLocation(
                    url: candidate,
                    kind: .volume,
                    volumeName: values?.volumeName ?? volume.lastPathComponent
                )
            )
        }

        return locations
    }

    /// Wraps an arbitrary directory as a trash location. Used for testing against a
    /// fixture folder so the real trash is never touched.
    public static func custom(_ url: URL, name: String = "Fixture") -> TrashLocation {
        TrashLocation(url: url, kind: .home, volumeName: name)
    }
}
