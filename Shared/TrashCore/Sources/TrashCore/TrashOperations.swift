import Foundation

/// Destructive and restorative file operations on a trash folder.
///
/// Everything here is opt-in from the UI behind a confirmation: this app never deletes
/// anything on its own.
public enum TrashOperations {

    // MARK: - Delete

    /// Permanently removes items. Each entry reports its own outcome so one failure
    /// (permissions, a file already gone) does not abort the rest.
    @discardableResult
    public static func deletePermanently(_ urls: [URL]) -> [URL: Result<Void, TrashError>] {
        var results: [URL: Result<Void, TrashError>] = [:]
        for url in urls {
            do {
                try FileManager.default.removeItem(at: url)
                results[url] = .success(())
            } catch {
                results[url] = .failure(TrashError.mapping(error, url: url))
            }
        }
        return results
    }

    // MARK: - Restore

    /// Moves an item out of the trash.
    ///
    /// - Parameter destination: directory to restore into. When `nil`, the original
    ///   parent directory recorded in the trash `.DS_Store` is used; if there is no
    ///   record, the call fails rather than guessing.
    /// - Returns: the URL the item ended up at. An existing file is never overwritten —
    ///   the name is made unique instead.
    @discardableResult
    public static func restore(_ item: TrashItem, to destination: URL? = nil) throws -> URL {
        let directory: URL
        if let destination {
            directory = destination
        } else if let originalPath = item.originalPath {
            directory = URL(fileURLWithPath: originalPath).deletingLastPathComponent()
        } else {
            throw TrashError.operationFailed(
                item.url,
                detail: "no original location is recorded for this item — choose a folder to restore into"
            )
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw TrashError.mapping(error, url: directory)
        }

        let name = item.originalPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? item.name
        let target = uniqueURL(for: name, in: directory)

        do {
            try FileManager.default.moveItem(at: item.url, to: target)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && error.code == NSFileWriteFileExistsError {
            throw TrashError.operationFailed(item.url, detail: "\(target.lastPathComponent) already exists")
        } catch {
            // Moving across volumes (a file trashed on an external disk, restored to the
            // boot volume) needs a copy-then-remove.
            if isCrossDevice(error) {
                do {
                    try FileManager.default.copyItem(at: item.url, to: target)
                    try FileManager.default.removeItem(at: item.url)
                } catch {
                    throw TrashError.mapping(error, url: item.url)
                }
            } else {
                throw TrashError.mapping(error, url: item.url)
            }
        }

        return target
    }

    /// `foo.txt` → `foo.txt`, then `foo 2.txt`, `foo 3.txt`, … Never overwrites.
    public static func uniqueURL(for name: String, in directory: URL) -> URL {
        let candidate = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var index = 2
        while index < 10_000 {
            let numbered = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let url = directory.appendingPathComponent(numbered)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            index += 1
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    }

    private static func isCrossDevice(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == EXDEV { return true }
        return nsError.localizedDescription.lowercased().contains("different volume")
            || nsError.localizedDescription.lowercased().contains("cross-device")
    }
}
