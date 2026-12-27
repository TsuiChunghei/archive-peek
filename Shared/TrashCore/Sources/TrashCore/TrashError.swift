import Foundation

public enum TrashError: LocalizedError, Sendable, Equatable {

    /// The process is not allowed to look inside this folder.
    ///
    /// On macOS this is what you get from `~/.Trash` without **Full Disk Access** — the
    /// folder itself is readable (`stat` works) but listing its contents is refused.
    case accessDenied(URL)

    case notFound(URL)
    case unreadable(URL, detail: String)
    case operationFailed(URL, detail: String)

    public var errorDescription: String? {
        switch self {
        case .accessDenied(let url):
            return "Not allowed to read \(url.lastPathComponent)."
        case .notFound(let url):
            return "\(url.lastPathComponent) no longer exists."
        case .unreadable(let url, let detail):
            return "Could not read \(url.lastPathComponent): \(detail)"
        case .operationFailed(let url, let detail):
            return "Could not finish the operation on \(url.lastPathComponent): \(detail)"
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .accessDenied:
            return """
            Grant ArchivePeek Full Disk Access in System Settings › Privacy & Security › \
            Full Disk Access, then reopen the app. macOS blocks every non-system program \
            from listing the Trash without it.
            """
        case .notFound:
            return "The item was removed by something else. Refresh the list."
        case .unreadable, .operationFailed:
            return nil
        }
    }

    /// True when the failure is a permission problem rather than a broken file.
    public var isPermissionProblem: Bool {
        if case .accessDenied = self { return true }
        return false
    }

    /// Maps a Foundation error onto the closest `TrashError`.
    static func mapping(_ error: Error, url: URL) -> TrashError {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return .accessDenied(url)
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return .notFound(url)
            default:
                break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == EPERM || nsError.code == EACCES {
            return .accessDenied(url)
        }
        return .unreadable(url, detail: nsError.localizedDescription)
    }
}
