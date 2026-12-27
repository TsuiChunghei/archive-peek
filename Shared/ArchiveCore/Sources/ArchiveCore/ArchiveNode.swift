import Foundation

/// A node in the display tree built from a flat entry list.
///
/// A class (not a struct) because it is handed straight to `NSOutlineView` in the Quick
/// Look extension, and because the tree is fully constructed before it is published:
/// `@unchecked Sendable` is honest here only as long as callers treat a built tree as
/// immutable. `ArchiveInspector` guarantees that.
public final class ArchiveNode: Identifiable, @unchecked Sendable {

    public let name: String
    public let isDirectory: Bool
    public let entry: ArchiveEntry?
    public let path: String
    public private(set) weak var parent: ArchiveNode?
    public private(set) var children: [ArchiveNode] = []

    /// Sum of this node's own size plus all descendants. Assigned by `ArchiveTreeBuilder`.
    public private(set) var cumulativeSize: UInt64

    /// Number of file entries underneath this node (directories excluded).
    public private(set) var fileCount: Int

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        entry: ArchiveEntry?,
        parent: ArchiveNode?
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.entry = entry
        self.parent = parent
        self.cumulativeSize = entry?.size ?? 0
        self.fileCount = isDirectory ? 0 : 1
    }

    /// Root-only initialiser.
    public convenience init(rootNamed name: String) {
        self.init(name: name, path: "", isDirectory: true, entry: nil, parent: nil)
    }

    // MARK: - Mutation (build phase only)

    func addChild(_ child: ArchiveNode) {
        children.append(child)
    }

    func setChildren(_ newChildren: [ArchiveNode]) {
        children = newChildren
    }

    func setAggregate(size: UInt64, fileCount: Int) {
        cumulativeSize = size
        self.fileCount = fileCount
    }

    // MARK: - Derived

    public var isRoot: Bool { path.isEmpty }
    public var isLeaf: Bool { children.isEmpty }

    /// Directories sort before files, then case-insensitively by name.
    static func sorted(_ nodes: [ArchiveNode]) -> [ArchiveNode] {
        nodes.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
