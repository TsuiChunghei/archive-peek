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
    /// - Parameters:
    ///   - roots: the trash's own top level, already filtered and sorted.
    ///   - children: the contents of the opened folders, keyed by the folder's path.
    ///   - expanded: the paths of the folders that are open.
    public static func rows(
        roots: [TrashItem],
        children: [String: [TrashItem]],
        expanded: Set<String>,
        maxDepth: Int = TrashTree.maxDepth
    ) -> [TrashTreeRow] {
        var result: [TrashTreeRow] = []
        for root in roots {
            append(root, depth: 0, children: children, expanded: expanded, maxDepth: maxDepth, into: &result)
        }
        return result
    }

    /// The rows of the *folder* tree: the trash's directories, arranged by the
    /// structure they sit in.
    ///
    /// "Folder" is not a flat question — the trash's folders are a structure, so the
    /// answer is a tree: the folders at the top of the trash, and under every opened
    /// folder the folders inside it, to any depth.
    ///
    /// Only real folders are in it. An application bundle is a directory on disk, but
    /// it is its own kind and the folder filter is not about it; a file is not a
    /// directory at all.
    ///
    /// The folders inside a folder are found by opening it, not by walking the whole
    /// trash up front: a trashed folder can hold a lot, and the tree is read the same
    /// way the structure view is read.
    public static func folderRows(
        roots: [TrashItem],
        children: [String: [TrashItem]],
        expanded: Set<String>,
        maxDepth: Int = TrashTree.maxDepth
    ) -> [TrashTreeRow] {
        var result: [TrashTreeRow] = []
        for root in roots where root.kind == .folder {
            appendFolder(root, depth: 0, children: children, expanded: expanded, maxDepth: maxDepth, into: &result)
        }
        return result
    }

    private static func appendFolder(
        _ item: TrashItem,
        depth: Int,
        children: [String: [TrashItem]],
        expanded: Set<String>,
        maxDepth: Int,
        into result: inout [TrashTreeRow]
    ) {
        let isExpanded = expanded.contains(item.url.path)
        result.append(TrashTreeRow(item: item, depth: depth, isExpanded: isExpanded))

        guard isExpanded, depth < maxDepth else { return }
        guard let kids = children[item.url.path] else { return }
        for kid in kids where kid.kind == .folder {
            appendFolder(kid, depth: depth + 1, children: children, expanded: expanded, maxDepth: maxDepth, into: &result)
        }
    }

    private static func append(
        _ item: TrashItem,
        depth: Int,
        children: [String: [TrashItem]],
        expanded: Set<String>,
        maxDepth: Int,
        into result: inout [TrashTreeRow]
    ) {
        let isExpanded = item.isDirectory && expanded.contains(item.url.path)
        result.append(TrashTreeRow(item: item, depth: depth, isExpanded: isExpanded))

        guard isExpanded, depth < maxDepth else { return }
        guard let kids = children[item.url.path] else { return }
        for kid in kids {
            append(kid, depth: depth + 1, children: children, expanded: expanded, maxDepth: maxDepth, into: &result)
        }
    }
}
