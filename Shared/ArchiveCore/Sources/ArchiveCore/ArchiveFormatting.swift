import Foundation

/// Shared formatting used by both the CLI and the Quick Look UI, so numbers always
/// look identical wherever they are shown.
public enum ArchiveFormatting: Sendable {

    // Uses the stateless class-level formatter: a cached instance would be shared mutable
    // state, which Swift 6 concurrency rejects.
    public static func byteCount(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }

    public static func byteCount(_ value: UInt64?) -> String {
        guard let value else { return "—" }
        return byteCount(value)
    }

    // DateFormatter creation is expensive (ICU/locale setup) and dominates large-tree
    // rendering when rebuilt per row. Formatting with a shared instance is thread-safe
    // on macOS 10.9+, hence `nonisolated(unsafe)` rather than a per-call instance.
    private nonisolated(unsafe) static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale.current
        return formatter
    }()

    public static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return dateFormatter.string(from: date)
    }

    /// POSIX permissions rendered as `rwxr-xr-x`, or `—` when the archive stores none.
    public static func permissions(_ raw: UInt32?) -> String {
        guard let raw else { return "—" }
        let letters: [(UInt32, Character)] = [
            (0o0400, "r"), (0o0200, "w"), (0o0100, "x"),
            (0o0040, "r"), (0o0020, "w"), (0o0010, "x"),
            (0o0004, "r"), (0o0002, "w"), (0o0001, "x"),
        ]
        var result = ""
        for (bit, letter) in letters {
            result.append(raw & bit != 0 ? letter : "-")
        }
        return result
    }

    /// A compact one-line summary, e.g. "128 items · 42.3 MB".
    public static func summary(itemCount: Int, byteCount total: UInt64) -> String {
        "\(itemCount) item\(itemCount == 1 ? "" : "s") · \(byteCount(total))"
    }
}
