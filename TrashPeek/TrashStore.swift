import Foundation
import Combine
import TrashCore

/// Main-actor state for the trash browser: what was found, what is selected, and the
/// (always user-confirmed) destructive actions.
///
/// An ObservableObject rather than an @Observable class: the Observation framework is
/// macOS 14+, and this app runs on macOS 12. The properties the views read are marked
/// @Published so they still redraw when they change.
@MainActor
final class TrashStore: ObservableObject {

    /// The three Finder-style ways of showing the same list.
    enum ViewMode: String, CaseIterable, Identifiable {
        case list = "List"
        case icons = "Icons"
        case columns = "Columns"

        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .list: return "list.bullet"
            case .icons: return "square.grid.2x2"
            case .columns: return "rectangle.split.3x1"
            }
        }
    }

    @Published private(set) var locations: [TrashLocation] = []
    @Published private(set) var items: [TrashItem] = []
    @Published private(set) var isScanning = false
    @Published private(set) var deniedLocationIDs: Set<String> = []
    @Published private(set) var message: String?

    var selectedLocationID: String? {
        get { sidebarFilter.locationID }
        set { sidebarFilter.locationID = newValue }
    }
    @Published var selection: Set<TrashItem.ID> = []
    @Published var searchText = ""
    /// Which column the list is ordered by, and in which direction. Driven by the
    /// clickable column headers above the list (see `SortHeaderView`); the rules live in
    /// `ItemSort` so they are unit-tested.
    @Published var sort = ItemSort()
    @Published var viewMode: ViewMode = .list

    /// Which trash folder and which file kind are being shown.
    ///
    /// The rules for moving between the two live in `SidebarFilter` (unit-tested) rather
    /// than in the view, because they are not a plain selection: choosing a location has to
    /// drop any kind filter, and the two are views of the trash rather than filters stacked
    /// on top of each other.
    @Published var sidebarFilter = SidebarFilter()

    var kindFilter: TrashItemKind? {
        get { sidebarFilter.kind }
        set { sidebarFilter.kind = newValue }
    }

    /// Optional extension-based filter (e.g. png, or jpg + jpeg). Like a kind filter,
    /// it looks across the trash and shows a flat list.
    @Published var extensionFilter: Set<String>?

    var hasTypeFilter: Bool {
        kindFilter != nil || extensionFilter != nil
    }

    // MARK: - The structure inside the trash

    /// The folders that are open, by their path.
    @Published private(set) var expandedFolders: Set<String> = []
    /// What is inside the folders that have been read, by the folder's path.
    @Published private(set) var folderChildren: [String: [TrashItem]] = [:]
    /// The folders whose contents are being read right now.
    @Published private(set) var loadingFolders: Set<String> = []
    /// Folders that contain nothing the list would show. Probed for the top level
    /// after a scan so an empty folder does not wear an expansion triangle before
    /// it has ever been opened.
    @Published private(set) var emptyFolders: Set<String> = []

    /// The rows the list shows.
    ///
    /// The list is always the trash's own folder structure: the top level, with the
    /// folders that are open showing what is inside them. The structure is the one
    /// that is really on disk — the folders that sit in the trash, with their own
    /// contents — not a hierarchy rebuilt from the put-back records.
    ///
    /// There is no flat list of everything: a file is found by where it sits in the
    /// trash, not by being counted, and a folder that holds only files is still a
    /// folder you can open.
    ///
    /// A kind filter narrows what is listed inside that structure, not the structure
    /// itself: the folders stay, because they are how the items are arranged.
    var listRows: [TrashTreeRow] {
        TrashTree.rows(
            roots: treeRoots,
            children: folderChildren,
            expanded: expandedFolders,
            kind: kindFilter
        )
    }

    /// The top of the tree.
    ///
    /// The items the current filter lets through, plus the folders — a kind filter
    /// narrows what is listed, but the folders are how the items sit in the trash and
    /// are always there. The folders come first, the way a file browser shows them.
    private var treeRoots: [TrashItem] {
        TrashTree.foldersFirst(visibleTreeItems)
    }

    /// The items the tree can show at its top level.
    ///
    /// `visibleItems` answers what the flat views show; the tree needs the folders
    /// as well, because they are the structure the other items hang from.
    private var visibleTreeItems: [TrashItem] {
        let listed = visibleItems
        guard hasTypeFilter else { return listed }
        let already = Set(listed.map(\.id))
        let folders = items.filter { $0.kind == .folder && !already.contains($0.id) }
        return listed + folders
    }

    /// The items on screen, in the order they are on screen.
    var onScreenItems: [TrashItem] {
        listRows.map(\.item)
    }

    /// Opens a folder, or closes it again.
    ///
    /// Opening reads what is inside it the first time. That happens off the main
    /// actor, because a trashed folder can hold a lot.
    func toggleFolder(_ item: TrashItem) {
        guard item.isDirectory else { return }
        let path = item.url.path
        if expandedFolders.contains(path) {
            expandedFolders.remove(path)
            return
        }
        expandedFolders.insert(path)
        Task { await loadChildren(of: item) }
    }

    private func loadChildren(of item: TrashItem) async {
        let path = item.url.path
        guard folderChildren[path] == nil, !loadingFolders.contains(path) else { return }
        loadingFolders.insert(path)
        defer { loadingFolders.remove(path) }

        let url = item.url
        let locationID = item.locationID
        let deletedAt = item.deletedAt
        let result = await Task.detached { () -> Result<[TrashItem], TrashError> in
            do {
                return .success(try TrashScanner.contents(of: url, locationID: locationID, deletedAt: deletedAt))
            } catch let error as TrashError {
                return .failure(error)
            } catch {
                return .failure(.unreadable(url, detail: error.localizedDescription))
            }
        }.value

        guard case .success(let children) = result else { return }
        if children.isEmpty {
            emptyFolders.insert(path)
        } else {
            emptyFolders.remove(path)
        }
        // Folders first, then by name — the order a file browser shows them in.
        folderChildren[path] = children.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        // The sub-folders just appeared; find out which of them are themselves empty
        // so none of them wears a triangle that leads nowhere.
        await probeEmptyFolders(children)
    }

    /// Checks folders for emptiness without reading them fully.
    ///
    /// The check stops at the first visible entry, so a large folder is not
    /// enumerated. Folders whose contents are already loaded are decided from those
    /// contents instead.
    private func probeEmptyFolders(_ candidates: [TrashItem]) async {
        for folder in candidates where folder.kind == .folder {
            let path = folder.url.path
            guard folderChildren[path] == nil else { continue }
            let url = folder.url
            let hasContents = await Task.detached {
                TrashScanner.hasVisibleContents(url)
            }.value
            if !hasContents && folderChildren[path] == nil {
                emptyFolders.insert(path)
            }
        }
    }

    /// Bumped every time the selection is moved on the user's behalf (after a delete or a
    /// restore). The list watches it to scroll the new selection into view — a plain
    /// selection change carries no such intent, so it must not be used as the trigger.
    @Published private(set) var scrollRequest = 0

    private var measuring = Set<TrashItem.ID>()

    // MARK: - Derived

    var selectedLocation: TrashLocation? {
        locations.first { $0.id == selectedLocationID }
    }

    var visibleItems: [TrashItem] {
        // A kind filter is a question about the whole trash; without one, the list is
        // the folder that was chosen. The rule lives in `SidebarFilter` so that it is
        // pinned by unit tests rather than by what the view happens to do.
        var result: [TrashItem]
        if let extensionFilter {
            result = items.filter {
                extensionFilter.contains($0.url.pathExtension.lowercased())
            }
        } else {
            result = items.filter {
                sidebarFilter.includes(locationID: $0.locationID, itemKind: $0.kind)
            }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || ($0.originalPath?.localizedCaseInsensitiveContains(query) ?? false)
            }
        }

        return sort.sorted(result)
    }

    var selectedItems: [TrashItem] {
        let ids = selection
        var found = items.filter { ids.contains($0.id) }
        // The contents of an opened folder are not in `items`, but they are on screen
        // and can be picked, previewed and deleted like anything else.
        for children in folderChildren.values {
            found.append(contentsOf: children.filter { ids.contains($0.id) })
        }
        return found
    }

    /// Drops selected ids that the current location / kind / search filter hides.
    ///
    /// Without this the detail pane keeps describing rows that are no longer on screen — the
    /// list reads "Nothing here" while the pane says "9 items selected". Called whenever the
    /// filters change, and after a reload replaces the item set.
    func pruneSelectionToVisible() {
        guard !selection.isEmpty else { return }
        // The rows on screen include the contents of the opened folders, so a file
        // inside one of them stays selected when the filters change.
        let visible = Set(onScreenItems.map(\.id))
        let kept = selection.intersection(visible)
        if kept != selection {
            selection = kept
        }
    }

    var selectedTotalSize: UInt64 {
        selectedItems.reduce(0) { $0 + ($1.size ?? 0) }
    }

    // MARK: - Selection handoff

    /// The row that should take over the selection once `removed` disappears from the list.
    ///
    /// Delegates to `SelectionHandoff`, which holds the rule and is unit-tested in
    /// `TrashCoreTests`.
    private func successor(afterRemoving removed: Set<TrashItem.ID>) -> TrashItem.ID? {
        // The rows on screen, not just the trash's top level: with a folder open, the
        // file that takes over must be the one the user can actually see.
        SelectionHandoff.successor(
            in: onScreenItems.map(\.id),
            removing: removed
        )
    }

    /// Moves the selection onto the neighbouring row once items have left the list.
    ///
    /// Must be called **before** the rows are dropped from `items`: the neighbour is worked
    /// out from the list as the user was looking at it. A selection that still has surviving
    /// rows is left alone — deleting one row from a multi-selection must not steal it.
    private func handOffSelection(afterRemoving removed: Set<TrashItem.ID>) {
        selection.subtract(removed)
        guard selection.isEmpty else { return }

        if let next = successor(afterRemoving: removed) {
            selection = [next]
        }
        scrollRequest += 1
    }

    // MARK: - Sidebar actions

    func selectLocation(_ id: String) {
        extensionFilter = nil
        sidebarFilter.selectLocation(id)
        pruneSelectionToVisible()
    }

    func selectAllKinds() {
        extensionFilter = nil
        sidebarFilter.selectAllKinds()
        pruneSelectionToVisible()
    }

    func selectKind(_ kind: TrashItemKind) {
        extensionFilter = nil
        sidebarFilter.selectKind(kind)
        pruneSelectionToVisible()
    }

    func selectExtensions(_ extensions: Set<String>) {
        sidebarFilter.selectAllKinds()
        extensionFilter = extensions
        pruneSelectionToVisible()
    }

    // MARK: - Check boxes

    /// The row whose check box was clicked last, which is where a Shift-click on another
    /// box starts its run. Cleared when the boxes are used as a group (the header's box).
    @Published private(set) var checkAnchor: TrashItem.ID?

    /// Clicks the check box on `item`.
    ///
    /// Unlike clicking the row, this leaves the other checked rows alone, so a selection
    /// is built up one tick at a time. The rules live in `CheckedSelection` (unit-tested).
    ///
    /// - Parameters:
    ///   - ordered: the rows as the user sees them, which is what a Shift-click's run
    ///     is measured along.
    ///   - extendsRange: Shift was held — check every row from the anchor to this one.
    func toggleChecked(_ item: TrashItem, in ordered: [TrashItem], extendsRange: Bool) {
        let result = CheckedSelection.toggle(
            selection,
            item: item.id,
            anchor: checkAnchor,
            in: ordered.map(\.id),
            extendsRange: extendsRange
        )
        selection = result.selection
        checkAnchor = result.anchor
    }

    /// Clicks the box in the list header: check every row, or clear them all when they
    /// already are.
    func toggleAllChecked(in ordered: [TrashItem]) {
        selection = CheckedSelection.headerToggle(selection: selection, rows: ordered.map(\.id))
        checkAnchor = nil
    }

    // MARK: - Loading

    func reload() async {
        isScanning = true
        message = nil
        defer { isScanning = false }

        if locations.isEmpty {
            locations = TrashLocator.discover()
            selectedLocationID = locations.first?.id
        }

        var collected: [TrashItem] = []
        var denied: Set<String> = []
        var failure: String?

        for location in locations {
            let result = await Task.detached { () -> Result<[TrashItem], TrashError> in
                do {
                    return .success(try TrashScanner().scan(location))
                } catch let error as TrashError {
                    return .failure(error)
                } catch {
                    return .failure(.unreadable(location.url, detail: error.localizedDescription))
                }
            }.value

            switch result {
            case .success(let found):
                collected.append(contentsOf: found)
            case .failure(let error):
                if error.isPermissionProblem {
                    denied.insert(location.id)
                } else {
                    failure = error.errorDescription
                }
            }
        }

        items = collected
        deniedLocationIDs = denied
        message = failure
        selection = selection.filter { id in collected.contains { $0.id == id } }

        emptyFolders = []
        Task { await probeEmptyFolders(items) }
    }

    // MARK: - Measurement

    /// Fills in a directory's size and file count the first time it is needed.
    func measureIfNeeded(_ item: TrashItem) async {
        guard item.isDirectory, item.size == nil, !measuring.contains(item.id) else { return }
        measuring.insert(item.id)
        defer { measuring.remove(item.id) }

        let url = item.url
        let result = await Task.detached { TrashScanner.measure(url) }.value

        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = items[index].measured(size: result.size, fileCount: result.files)
            return
        }
        // The item may be inside a folder that is open, in which case it is not in
        // `items` but in that folder's contents.
        for (path, children) in folderChildren {
            guard let index = children.firstIndex(where: { $0.id == item.id }) else { continue }
            var updated = children
            updated[index] = updated[index].measured(size: result.size, fileCount: result.files)
            folderChildren[path] = updated
        }
    }

    // MARK: - Destructive actions (always behind a UI confirmation)

    /// Permanently deletes exactly the items it is given.
    ///
    /// There is deliberately no "empty the whole trash" entry point: every deletion has to
    /// start from an explicit selection, so a stray click can never wipe a whole trash.
    func deletePermanently(_ targets: [TrashItem]) async {
        guard !targets.isEmpty else { return }
        let urls = targets.map(\.url)
        let results = await Task.detached { TrashOperations.deletePermanently(urls) }.value

        var failures: [String] = []
        for (url, result) in results {
            if case .failure(let error) = result {
                failures.append(error.errorDescription ?? url.lastPathComponent)
            }
        }

        let removed = Set(targets.map(\.id))
        // Hand off while the old ordering still exists, so the neighbour is the row the
        // user actually saw next to the deleted ones.
        handOffSelection(afterRemoving: removed)
        items.removeAll { removed.contains($0.id) }
        // A file that was inside an opened folder is not in `items`; drop it from the
        // folder's contents as well, or the tree keeps showing a file that is gone.
        folderChildren = folderChildren.mapValues { $0.filter { !removed.contains($0.id) } }

        message = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    // MARK: - Restore

    /// - Returns: the restored URL, or `nil` when the move failed (see `message`).
    @discardableResult
    func restore(_ item: TrashItem, to destination: URL? = nil) async -> URL? {
        let result = await Task.detached { () -> Result<URL, TrashError> in
            do {
                return .success(try TrashOperations.restore(item, to: destination))
            } catch let error as TrashError {
                return .failure(error)
            } catch {
                return .failure(.operationFailed(item.url, detail: error.localizedDescription))
            }
        }.value

        switch result {
        case .success(let url):
            handOffSelection(afterRemoving: [item.id])
            items.removeAll { $0.id == item.id }
            folderChildren = folderChildren.mapValues { $0.filter { $0.id != item.id } }
            message = "Restored to \(url.path)"
            return url
        case .failure(let error):
            message = [error.errorDescription, error.recoverySuggestion].compactMap { $0 }.joined(separator: "\n")
            return nil
        }
    }
}
