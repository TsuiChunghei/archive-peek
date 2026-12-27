import Foundation

/// The rules behind the row check boxes — Windows Explorer's "Item check boxes".
///
/// A check box is not a second selection: ticking a box adds the row to the one
/// selection every view shares, so the preview pane, the Delete button and the
/// Command-click highlight all read the same set. What the boxes add is a way to grow
/// that set one row at a time without holding a modifier key, plus a box in the header
/// that checks every row at once.
///
/// Kept as pure functions in `TrashCore`, like `SelectionHandoff`, so the rules are
/// pinned by unit tests rather than by where a click happens to land.
public enum CheckedSelection {

    /// What the header's box shows: ticked when every row is checked, a dash when only
    /// some are, empty when none are.
    public enum HeaderState: Equatable, Sendable {
        case off
        case mixed
        case on
    }

    /// The selection after the box on `item` is clicked.
    ///
    /// A plain click toggles that one row and leaves every other checked row alone — the
    /// difference from clicking the row itself, which makes that row the whole selection.
    /// A Shift-click (`extendsRange`) checks every row between the anchor — the last box
    /// that was clicked on its own — and this one, without unchecking anything, which is
    /// how a run of rows is picked without clicking each of them.
    ///
    /// - Parameters:
    ///   - selection: the rows checked so far.
    ///   - item: the row whose box was clicked.
    ///   - anchor: the row a Shift-click extends from, if any.
    ///   - ordered: the rows in the order the user sees them.
    ///   - extendsRange: whether Shift was held.
    /// - Returns: the new selection, and the anchor the next Shift-click should use.
    public static func toggle<ID: Hashable>(
        _ selection: Set<ID>,
        item: ID,
        anchor: ID?,
        in ordered: [ID],
        extendsRange: Bool
    ) -> (selection: Set<ID>, anchor: ID?) {
        // An anchor that is no longer on screen (its folder was closed, say) cannot
        // start a run, so the click falls back to a plain tick.
        if extendsRange,
           let anchor,
           let start = ordered.firstIndex(of: anchor),
           let end = ordered.firstIndex(of: item) {
            let run = ordered[min(start, end)...max(start, end)]
            return (selection.union(run), anchor)
        }

        var result = selection
        if result.contains(item) {
            result.remove(item)
        } else {
            result.insert(item)
        }
        return (result, item)
    }

    /// What the header's box shows for a selection.
    ///
    /// Only the rows that are on screen count: a row checked earlier but hidden by a
    /// filter must not keep the box from reading as "everything is checked".
    public static func headerState<ID: Hashable>(selection: Set<ID>, rows: [ID]) -> HeaderState {
        guard !rows.isEmpty else { return .off }
        let checked = rows.filter { selection.contains($0) }.count
        if checked == 0 { return .off }
        return checked == rows.count ? .on : .mixed
    }

    /// The selection after the header's box is clicked: every row while anything is
    /// unchecked, nothing once everything is.
    public static func headerToggle<ID: Hashable>(selection: Set<ID>, rows: [ID]) -> Set<ID> {
        headerState(selection: selection, rows: rows) == .on ? [] : Set(rows)
    }
}
