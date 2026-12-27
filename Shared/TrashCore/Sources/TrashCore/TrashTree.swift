import Foundation

/// One row of the trash's own directory structure.
///
/// "Structure" here means the folders that actually sit inside the trash folder on
/// disk — the same thing the Finder's Trash window shows when it is opened — and not
/// a hierarchy rebuilt from the put-back records.
public struct TrashTreeRow: Identifiable, Sendable, Hashable {

    public let item: TrashItem
    /// How deep the row sits. The trash's own top level is 0.
    public let depth: Int
    /// Whether the folder is open.
    public let isExpanded: Bool

    public var id: String { item.id }
    public var isDirectory: Bool { item.isDirectory }

    public init(item: TrashItem, depth: Int, isExpanded: Bool) {
        self.item = item
        self.depth = depth
        self.isExpanded = isExpanded
    }
}

/// Turns the trash's top level into the rows of a tree.
///
/// Kept in `TrashCore` (and unit-tested there) for the same reason as `ItemSort` and
/// `ColumnLayout`: which rows are visible, and how deep they sit, is a rule rather
/// than a drawing.
public enum TrashTree {

    /// The deepest a tree is opened. A symlink loop inside the trash cannot make the
    /// list recurse for ever.
    public static let maxDepth = 16

    /// The rows that are on screen: the roots, and under every opened folder the
    /// children that have been read — and under those, their own children if they are
    /// opened too.
    ///
    /// The tree is the only shape the list has: the trash is a folder tree on disk, and
    /// a file is found by where it sits in it, not by being counted.
    ///
    /// - Parameters:
    ///   - roots: the trash's own top level, already filtered and sorted.
    ///   - children: the contents of the opened folders, keyed by the folder's path.
    ///   - expanded: the paths of the folders that are open.
    ///   - kind: when set, only the items of that kind are listed. The folders stay
    ///     either way: they are the structure the items sit in.
    public static func rows(
        roots: [TrashItem],
        children: [String: [TrashItem]],
        expanded: Set<String>,
        maxDepth: Int = TrashTree.maxDepth,
        kind: TrashItemKind? = nil
    ) -> [TrashTreeRow] {
        var result: [TrashTreeRow] = []
        for root in roots where isListed(root, kind: kind) {
            append(root, depth: 0, children: children, expanded: expanded, maxDepth: maxDepth, kind: kind, into: &result)
        }
        return result
    }

    /// Whether a row belongs in the tree.
    ///
    /// A kind filter narrows what is listed, never the structure: the folders stay,
    /// because they are how the items are arranged on disk. Without a filter
    /// everything is listed.
    public static func isListed(_ item: TrashItem, kind: TrashItemKind?) -> Bool {
        guard let kind else { return true }
        if item.kind == kind { return true }
        return item.kind == .folder
    }

    /// The folders first, then everything else, each group in the order it came in.
    ///
    /// The trash's top level is mostly loose files, and the folders are the structure
    /// the list is read through, so they go first — the way a file browser shows them.
    public static func foldersFirst(_ items: [TrashItem]) -> [TrashItem] {
        var folders: [TrashItem] = []
        var rest: [TrashItem] = []
        for item in items {
            if item.kind == .folder { folders.append(item) } else { rest.append(item) }
        }
        return folders + rest
    }

    private static func append(
        _ item: TrashItem,
        depth: Int,
        children: [String: [TrashItem]],
        expanded: Set<String>,
        maxDepth: Int,
        kind: TrashItemKind?,
        into result: inout [TrashTreeRow]
    ) {
        let isExpanded = item.isDirectory && expanded.contains(item.url.path)
        result.append(TrashTreeRow(item: item, depth: depth, isExpanded: isExpanded))

        guard isExpanded, depth < maxDepth else { return }
        guard let kids = children[item.url.path] else { return }
        for kid in kids where isListed(kid, kind: kind) {
            append(kid, depth: depth + 1, children: children, expanded: expanded, maxDepth: maxDepth, kind: kind, into: &result)
        }
    }
}
