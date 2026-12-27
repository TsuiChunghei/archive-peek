import Foundation

/// Turns a flat list of archive entries into a display tree, synthesising the
/// intermediate directories that many archives omit (ZIP frequently, TAR occasionally).
public struct ArchiveTreeBuilder: Sendable {

    public init() {}

    /// - Parameters:
    ///   - entries: Flat entries. Paths are normalised here, so callers need not pre-normalise.
    ///   - rootName: Display name for the root node (usually the archive filename).
    public func build(entries: [ArchiveEntry], rootName: String) -> ArchiveNode {
        let root = ArchiveNode(rootNamed: rootName)

        for entry in entries {
            insert(entry, into: root)
        }

        finalize(root)
        return root
    }

    // MARK: - Insertion

    private func insert(_ entry: ArchiveEntry, into root: ArchiveNode) {
        let components = ArchivePath.components(of: entry.path)
        guard !components.isEmpty else { return }

        // A trailing slash means the final component is a folder, even if the archive
        // did not flag it as one.
        let resolvedKind: ArchiveEntryKind = entry.path.hasSuffix("/") ? .directory : entry.kind
        let effectiveEntry = resolvedKind == entry.kind ? entry : entry.retyped(as: resolvedKind)

        var cursor = root
        let lastIndex = components.count - 1

        for (index, component) in components.enumerated() {
            let isLast = index == lastIndex
            let needsDirectory = !isLast || resolvedKind == .directory
            let nodePath = components[0...index].joined(separator: "/")

            if let existing = cursor.children.first(where: { $0.name == component }) {
                if existing.isDirectory == needsDirectory {
                    // Duplicate entry (hard links, TAR PAX headers): keep the first one.
                    if isLast && !needsDirectory { return }
                    cursor = existing
                    continue
                }
                if needsDirectory {
                    // File seen first, directory now: drop the file node and rebuild as a folder.
                    cursor.setChildren(cursor.children.filter { $0 !== existing })
                } else {
                    // A directory with this name already exists; a file of the same name is bogus.
                    return
                }
            }

            let node = ArchiveNode(
                name: component,
                path: nodePath,
                isDirectory: needsDirectory,
                entry: isLast ? effectiveEntry : nil,
                parent: cursor
            )
            cursor.addChild(node)
            cursor = node

            if isLast { return }
        }
    }

    // MARK: - Finalisation

    /// Sorts children and rolls up cumulative sizes / file counts.
    @discardableResult
    private func finalize(_ node: ArchiveNode) -> (size: UInt64, files: Int) {
        node.setChildren(ArchiveNode.sorted(node.children))

        var size: UInt64 = node.entry?.size ?? 0
        var files = node.isDirectory ? 0 : 1

        for child in node.children {
            let rolled = finalize(child)
            size += rolled.size
            files += rolled.files
        }

        node.setAggregate(size: size, fileCount: files)
        return (size, files)
    }
}
