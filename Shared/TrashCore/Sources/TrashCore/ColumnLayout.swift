import Foundation

/// How the trash list's columns are laid out: which ones are shown, and how wide each
/// one is.
///
/// Kept as a plain value type with no UI in it, for the same reason as `ItemSort` and
/// `SidebarFilter`: the rules (a column cannot be dragged past its limits, moving a
/// divider takes the space from the column on the right, the columns always fit the
/// window) are pinned by unit tests rather than by whether a drag happens to land.
public struct ColumnLayout: Equatable, Sendable, Codable {

    /// The width a column takes by default, and the range a drag may move it through.
    public struct Metrics: Equatable, Sendable, Codable {
        public let defaultWidth: Double
        public let minWidth: Double
        public let maxWidth: Double

        public init(defaultWidth: Double, minWidth: Double, maxWidth: Double) {
            self.defaultWidth = defaultWidth
            self.minWidth = minWidth
            self.maxWidth = maxWidth
        }
    }

    /// The columns that are not shown until the user asks for them.
    ///
    /// A trash list is answered by "what is in here, how big is it, when did I throw it
    /// away, and when did it last change". The creation date is the one column macOS
    /// often cannot answer at all, and the original location is already spelled out in
    /// the detail pane — both are one click away in the header's menu.
    public static let hiddenByDefault: Set<ItemSort.Column> = [.created, .originalLocation]

    /// The default width and the limits of every column.
    ///
    /// The name column gets the most room and the widest range — it carries the text the
    /// user actually reads — while the numeric columns stay narrow because their values
    /// are short.
    public static let metrics: [ItemSort.Column: Metrics] = [
        .name: Metrics(defaultWidth: 180, minWidth: 80, maxWidth: 800),
        .fileExtension: Metrics(defaultWidth: 60, minWidth: 48, maxWidth: 240),
        .size: Metrics(defaultWidth: 54, minWidth: 48, maxWidth: 240),
        .created: Metrics(defaultWidth: 108, minWidth: 84, maxWidth: 260),
        .modified: Metrics(defaultWidth: 108, minWidth: 84, maxWidth: 260),
        .deleted: Metrics(defaultWidth: 108, minWidth: 84, maxWidth: 260),
        .originalLocation: Metrics(defaultWidth: 140, minWidth: 100, maxWidth: 800),
    ]

    /// The width of every column the user has touched, keyed by column.
    ///
    /// A column that is not listed uses its default, so a layout saved by an older
    /// version of the app still loads.
    public private(set) var widths: [ItemSort.Column: Double]

    /// The columns the user has hidden.
    public private(set) var hiddenColumns: Set<ItemSort.Column>

    /// A layout starts with the default widths and the columns that are not shown by
    /// default; a saved layout is read back with the user's own choices.
    public init(
        widths: [ItemSort.Column: Double] = [:],
        hiddenColumns: Set<ItemSort.Column> = ColumnLayout.hiddenByDefault
    ) {
        self.widths = widths
        self.hiddenColumns = hiddenColumns
    }

    // MARK: - Which columns are shown

    /// The visible columns, in their fixed order.
    public var visibleColumns: [ItemSort.Column] {
        ItemSort.Column.allCases.filter { !hiddenColumns.contains($0) }
    }

    public func isVisible(_ column: ItemSort.Column) -> Bool {
        !hiddenColumns.contains(column)
    }

    /// Shows or hides a column.
    ///
    /// The last visible column cannot be hidden: a list with no columns has no content at
    /// all, and the user would have no way to guess how to get it back.
    public mutating func toggle(_ column: ItemSort.Column) {
        if hiddenColumns.contains(column) {
            hiddenColumns.remove(column)
        } else if visibleColumns.count > 1 {
            hiddenColumns.insert(column)
        }
    }

    /// Shows every column again.
    public mutating func showAll() {
        hiddenColumns.removeAll()
    }

    /// Back to how the list looked the first time: the default widths, and the columns
    /// that are not shown until the user asks for them.
    public mutating func reset() {
        widths.removeAll()
        hiddenColumns = Self.hiddenByDefault
    }

    // MARK: - Widths

    /// The width a column is drawn with, whether the user set it or not.
    public func width(for column: ItemSort.Column) -> Double {
        widths[column] ?? Self.metrics[column]?.defaultWidth ?? 120
    }

    public func minWidth(for column: ItemSort.Column) -> Double {
        Self.metrics[column]?.minWidth ?? 48
    }

    public func maxWidth(for column: ItemSort.Column) -> Double {
        Self.metrics[column]?.maxWidth ?? 400
    }

    /// Sets a column's width, clamped to the column's own limits.
    public mutating func setWidth(_ width: Double, for column: ItemSort.Column) {
        widths[column] = min(max(width, minWidth(for: column)), maxWidth(for: column))
    }

    /// The width of all visible columns together.
    public func totalWidth() -> Double {
        visibleColumns.reduce(0) { $0 + width(for: $1) }
    }

    // MARK: - Fitting the window

    /// The widths to draw with, given the room the list has.
    ///
    /// The stored widths are what the user asked for; when they do not fit, every column
    /// gives space back in proportion to how much it is able to give, so a narrow window
    /// shrinks the columns instead of pushing the last one out of sight.
    ///
    /// - Parameters:
    ///   - availableWidth: the room the row content has, without the list's own inset.
    ///   - spacing: the gap between two columns.
    ///   - leadingWidth: the width of the icon column in front of them.
    public func resolvedWidths(
        availableWidth: Double,
        spacing: Double,
        leadingWidth: Double
    ) -> [ItemSort.Column: Double] {
        let columns = visibleColumns
        guard !columns.isEmpty else { return [:] }

        var result: [ItemSort.Column: Double] = [:]
        var total = 0.0
        for column in columns {
            let width = width(for: column)
            result[column] = width
            total += width
        }

        let budget = max(0, availableWidth - leadingWidth - spacing * Double(columns.count))
        guard total > budget else { return result }

        // Every column keeps its minimum; the slack above the minimum is what gets
        // shared out, so a column that is already at its minimum cannot be squeezed
        // further than the others.
        let reducible = columns.reduce(0.0) { $0 + max(0, width(for: $1) - minWidth(for: $1)) }
        guard reducible > 0 else { return result }

        let scale = min(1, (total - budget) / reducible)
        for column in columns {
            let width = width(for: column)
            let minimum = minWidth(for: column)
            result[column] = minimum + (width - minimum) * (1 - scale)
        }
        return result
    }

    // MARK: - Dragging a divider

    /// Moves the divider at the right edge of `column` by `delta` points.
    ///
    /// The space is exchanged with the neighbouring column — on the right normally, on
    /// the left for the last column (unless it is the only visible column, which uses
    /// free space at the right edge) — so the row's total width never changes and other
    /// columns never rescale unexpectedly.
    public mutating func resize(
        column: ItemSort.Column,
        by delta: Double,
        availableWidth: Double,
        spacing: Double,
        leadingWidth: Double
    ) {
        let columns = visibleColumns
        guard let index = columns.firstIndex(of: column) else { return }

        let current = width(for: column)
        var applied = min(max(delta, minWidth(for: column) - current), maxWidth(for: column) - current)

        if columns.count > 1 {
            // Last column exchanges with the column on its left; every other column
            // exchanges with the column on its right.
            let neighbourIndex = index + 1 < columns.count ? index + 1 : index - 1
            let neighbour = columns[neighbourIndex]
            let neighbourWidth = width(for: neighbour)
            let give = neighbourWidth - minWidth(for: neighbour)
            let take = maxWidth(for: neighbour) - neighbourWidth
            applied = applied > 0 ? min(applied, give) : max(applied, -take)
            applied = min(max(applied, minWidth(for: column) - current), maxWidth(for: column) - current)

            widths[column] = current + applied
            widths[neighbour] = neighbourWidth - applied
        } else {
            // Only one visible column: grow into free space at the right edge.
            let overhead = leadingWidth + spacing * Double(columns.count)
            let free = max(0, availableWidth - overhead - totalWidth())
            if applied > 0 {
                applied = min(applied, free)
            }
            widths[column] = current + applied
        }
    }

}
