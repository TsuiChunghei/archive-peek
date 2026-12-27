import Foundation

/// Decides which row takes over the selection after rows disappear from a list.
///
/// Kept as a pure function in `TrashCore` — rather than buried in the app's store — so the
/// rule that drives "delete, delete, delete" can be unit-tested without a UI.
public enum SelectionHandoff {

    /// The element that should become selected once `removed` is gone.
    ///
    /// Prefers the first surviving element *after* the last removed one, so deleting
    /// repeatedly walks down the list the way Finder does. When the tail of the list is
    /// what got removed, it falls back to the nearest surviving element *before* the first
    /// removed one, so the selection lands on something the user can still see rather than
    /// clearing to nothing.
    ///
    /// - Parameters:
    ///   - ordered: The list as the user saw it, before the removal.
    ///   - removed: The elements that are leaving.
    /// - Returns: The surviving neighbour, or `nil` when the removal empties the list or
    ///   `removed` matches nothing in `ordered`.
    public static func successor<ID: Hashable>(
        in ordered: [ID],
        removing removed: Set<ID>
    ) -> ID? {
        let indices = ordered.indices.filter { removed.contains(ordered[$0]) }
        guard let first = indices.first, let last = indices.last else { return nil }

        if let next = ordered.indices.first(where: { $0 > last && !removed.contains(ordered[$0]) }) {
            return ordered[next]
        }
        if let previous = ordered.indices.last(where: { $0 < first && !removed.contains(ordered[$0]) }) {
            return ordered[previous]
        }
        return nil
    }
}
