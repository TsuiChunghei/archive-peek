import Foundation

/// Finder-style column sorting: which column is active, and which direction it reads.
///
/// Kept as a plain value type with no UI in it, for the same reason as `SidebarFilter`:
/// the click rules (a new column starts in its natural direction, clicking the active
/// column reverses it) and every comparator are pinned by unit tests rather than by
/// whether a header click happens to land.
public struct ItemSort: Equatable, Sendable {

    // `Codable` so a column layout can be saved with its name: the raw value is the
    // column's identity, and it is what a stored layout refers to.
    public enum Column: String, CaseIterable, Sendable, Identifiable, Codable {
        case name
        case fileExtension
        case size
        case created
        case modified
        case deleted
        case originalLocation

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .name: return "Name"
            case .fileExtension: return "Extension"
            case .size: return "Size"
            case .created: return "Date Created"
            case .modified: return "Date Modified"
            case .deleted: return "Date Deleted"
            case .originalLocation: return "Original Location"
            }
        }

        /// Icon used by the column header and the icon view's "Sort By" menu.
        public var symbolName: String {
            switch self {
            case .name: return "textformat"
            case .fileExtension: return "doc"
            case .size: return "number"
            case .created: return "calendar.badge.plus"
            case .modified: return "pencil"
            case .deleted: return "clock"
            case .originalLocation: return "folder"
            }
        }

        /// The direction a column starts in when first clicked, the way Finder does it:
        /// names, extensions and paths read A→Z; sizes and dates read biggest/newest
        /// first.
        public var defaultAscending: Bool {
            switch self {
            case .name, .fileExtension, .originalLocation: return true
            case .size, .created, .modified, .deleted: return false
            }
        }
    }

    public var column: Column
    public var ascending: Bool

    /// The default order is "recently deleted first", which is what the trash is for.
    public init(column: Column = .deleted, ascending: Bool = false) {
        self.column = column
        self.ascending = ascending
    }

    /// A column header was clicked.
    ///
    /// A new column starts in its natural direction; clicking the active column again
    /// reverses it. Selecting the active column must not reset the direction — that is
    /// the whole point of the second click.
    public mutating func select(_ column: Column) {
        if column == self.column {
            ascending.toggle()
        } else {
            self.column = column
            ascending = column.defaultAscending
        }
    }

    /// Orders items by the active column. Ties fall back to the name (natural,
    /// case-insensitive), and the fallback reverses with the direction too, so the
    /// descending list is exactly the ascending list read backwards.
    public func sorted(_ items: [TrashItem]) -> [TrashItem] {
        items.sorted { lhs, rhs in
            let order: ComparisonResult
            switch column {
            case .name:
                order = lhs.name.localizedStandardCompare(rhs.name)
            case .fileExtension:
                // Alphabetically by the extension's first letter, so equal suffixes
                // group together instead of being lumped under a broad kind like "File".
                // An empty extension is an unknown value and falls to the bottom in A→Z
                // (and to the top in Z→A, keeping the reverse exact).
                let left = lhs.extensionLabel
                let right = rhs.extensionLabel
                switch (left.isEmpty, right.isEmpty) {
                case (true, true): order = .orderedSame
                case (true, false): order = .orderedDescending
                case (false, true): order = .orderedAscending
                case (false, false): order = left.localizedStandardCompare(right)
                }
            case .size:
                // Unmeasured directories and unknown sizes count as zero.
                order = Self.compare(lhs.size ?? 0, rhs.size ?? 0)
            case .created:
                order = Self.compareDates(lhs.createdAt, rhs.createdAt)
            case .modified:
                order = Self.compareDates(lhs.modifiedAt, rhs.modifiedAt)
            case .deleted:
                // No recorded date counts as the oldest possible item.
                order = Self.compareDates(lhs.deletedAt, rhs.deletedAt)
            case .originalLocation:
                // Unknown origin falls to the bottom in A→Z and to the top in Z→A.
                let left = lhs.originalDirectory
                let right = rhs.originalDirectory
                switch (left, right) {
                case (nil, nil): order = .orderedSame
                case (nil, _): order = .orderedDescending
                case (_, nil): order = .orderedAscending
                case let (l?, r?): order = l.localizedStandardCompare(r)
                }
            }

            let resolved = order == .orderedSame
                ? lhs.name.localizedStandardCompare(rhs.name)
                : order
            if resolved == .orderedSame { return false }
            return ascending ? resolved == .orderedAscending : resolved == .orderedDescending
        }
    }

    /// Numeric comparison that keeps equal values tied (so the name fallback applies).
    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    /// Dates compare with `nil` as the oldest possible value.
    private static func compareDates(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        compare(lhs ?? .distantPast, rhs ?? .distantPast)
    }
}
