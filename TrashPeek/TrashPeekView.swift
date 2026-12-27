import SwiftUI
import AppKit
import TrashCore

struct TrashPeekView: View {

    /// The store is an ObservableObject (not an @Observable class): the Observation
    /// framework is macOS 14+, and this app runs on macOS 12.
    @ObservedObject var store: TrashStore

    @State private var pendingDeletion: [TrashItem] = []
    @State private var isConfirmingDeletion = false
    @State private var restoreTarget: TrashItem?

    /// The view the list is shown in.
    ///
    /// Deliberately *not* remembered between launches: the app always opens on the
    /// structure of the trash — the folders that sit in it, expandable — because that
    /// is what a trash browser is for. Icons and Columns are one click away in the
    /// toolbar, but the first thing on screen is the structure.
    @State private var viewModeRaw = TrashStore.ViewMode.list.rawValue

    /// Whether rows carry a check box, the way Windows Explorer's "Item check boxes" do.
    /// On by default: an unchecked box stays hidden until its row is hovered, so it costs
    /// nothing until it is wanted.
    @AppStorage("trashpeek.checkBoxes") private var showsCheckBoxes = true

    /// How tight or loose the rows sit. Also remembered between launches.
    @AppStorage("trashpeek.rowDensity") private var densityRaw = RowDensity.standard.rawValue

    /// Which columns the list shows and how wide they are. The user's own settings,
    /// so they survive a relaunch.
    @StateObject private var columns = ColumnLayoutStore()

    private var viewMode: TrashStore.ViewMode {
        get { TrashStore.ViewMode(rawValue: viewModeRaw) ?? .list }
        nonmutating set { viewModeRaw = newValue.rawValue }
    }

    private var density: RowDensity {
        get { RowDensity(rawValue: densityRaw) ?? .standard }
        nonmutating set { densityRaw = newValue.rawValue }
    }

    /// Everything the list puts in front of its first column, plus the gap that follows
    /// it: the check box slot (when shown) and the icon. The header and the rows must
    /// agree on this number or their columns drift apart.
    private var listLeadingWidth: CGFloat {
        let checkbox = showsCheckBoxes ? TrashListLayout.checkboxColumnWidth + TrashListLayout.spacing : 0
        return checkbox + density.iconSize
    }

    /// Whether Shift is being held right now — read when a check box is clicked, so a
    /// Shift-click can check a run of rows the way it does in Explorer.
    private static var shiftHeld: Bool {
        NSEvent.modifierFlags.contains(.shift)
    }

    /// What the toolbar's folder menu calls the place being shown.
    ///
    /// In the by-kind view the list is not about one folder, so it says that instead.
    private var locationTitle: String {
        if store.hasTypeFilter {
            return "All Trash"
        }
        return store.selectedLocation?.displayName ?? "Trash"
    }

    var body: some View {
        // The list is the main content, so it must not sit in a split view's sidebar
        // slot: a sidebar takes the window title and the toolbar with it, which leaves
        // the list looking like an accessory and the empty preview pane holding the
        // window's name. A plain horizontal split gives the list the window's title
        // bar and its toolbar, and keeps the preview as the secondary pane it is.
        HSplitView {
            content
                .frame(minWidth: 520, idealWidth: 720)
                // `HSplitView` sizes itself to what its children ask for, so without
                // this the two panes float in the middle of the window instead of
                // filling it from top to bottom.
                .frame(maxHeight: .infinity)
            // Keep the list as the first child at all times; only add the preview pane
            // when something is selected. With no selection the list fills the window
            // instead of leaving an empty column, and the list's identity (and scroll
            // position) survives a selection change.
            if !store.selection.isEmpty {
                detail
                    .frame(minWidth: 280, idealWidth: 360)
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "Search trash")
        .modifier(RemoveDefaultToolbarTitle())
        .onChange(of: restoreTarget) { target in
            guard let target else { return }
            restoreTarget = nil
            performRestore(target)
        }
        // The folder and kind actions already prune; this covers search, which is typed
        // rather than tapped.
        .onChange(of: store.searchText) { _ in store.pruneSelectionToVisible() }
        .modifier(LocationMenuToolbar(store: store, title: locationTitle))
        .toolbar { toolbar }
        .confirmationDialog(
            deletionTitle,
            isPresented: $isConfirmingDeletion,
            titleVisibility: .visible
        ) {
            Button("Delete Permanently", systemImage: "trash.slash", role: .destructive) {
                let targets = pendingDeletion
                pendingDeletion = []
                Task { await store.deletePermanently(targets) }
            }
            Button("Cancel", systemImage: "xmark", role: .cancel) { pendingDeletion = [] }
        } message: {
            Text("This cannot be undone. The items will not go to the Trash again.")
        }
    }

    // MARK: - Content

    /// The list, with the type filter above it.
    private var content: some View {
        VStack(spacing: 0) {
            typeFilterBar
            Divider()
            contentBody
                // ContentUnavailableView does not stretch on its own; without this the
                // VStack vertically centres filter bar + empty state together.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if !store.hasTypeFilter,
           let location = store.selectedLocation,
           store.deniedLocationIDs.contains(location.id) {
            AccessDeniedView(location: location) {
                Task { await store.reload() }
            }
        } else if store.isScanning && store.items.isEmpty {
            ProgressView("Scanning trash…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.visibleItems.isEmpty {
            EmptyStateView(
                store.searchText.isEmpty ? "Nothing here" : "No matches",
                systemImage: "trash",
                description: store.searchText.isEmpty
                    ? "This trash folder is empty."
                    : "Nothing in the trash matches “\(store.searchText)”."
            )
        } else {
            switch viewMode {
            case .list:
                listMode
            case .icons:
                IconGridView(
                    items: store.visibleItems,
                    selection: $store.selection,
                    sort: $store.sort,
                    scrollRequest: store.scrollRequest,
                    density: density,
                    showsCheckbox: showsCheckBoxes,
                    onToggleChecked: { item, extendsRange in
                        store.toggleChecked(item, in: store.visibleItems, extendsRange: extendsRange)
                    },
                    onRestore: { restoreTarget = $0 },
                    onDelete: { requestDeletion([$0]) },
                    onMeasure: { await store.measureIfNeeded($0) }
                )
            case .columns:
                ColumnBrowserView(
                    items: store.visibleItems,
                    selection: $store.selection,
                    density: density,
                    showsCheckbox: showsCheckBoxes,
                    onToggleChecked: { item, extendsRange in
                        store.toggleChecked(item, in: store.visibleItems, extendsRange: extendsRange)
                    },
                    onRestore: { restoreTarget = $0 },
                    onDelete: { requestDeletion([$0]) },
                    onMeasure: { await store.measureIfNeeded($0) }
                )
            }
        }
    }

    /// Whether the row's disclosure triangle may be clicked.
    ///
    /// Only the structure views have levels: under a kind filter the list is flat, so
    /// the triangle would be a control that does nothing — except for "Folder", which
    /// is a tree of folders.
    ///
    /// In that tree a folder that has been read and holds no folders of its own is a
    /// leaf: there is nothing under it to show, so it gets no triangle, the same rule
    /// Finder uses for an empty folder. What is inside it is still one click away, in
    /// the detail pane.
    private func isExpandable(_ row: TrashTreeRow) -> Bool {
        guard store.showsStructure, row.item.isDirectory else { return false }
        guard store.kindFilter == .folder else { return true }
        guard let children = store.folderChildren[row.item.url.path] else { return true }
        return children.contains { $0.kind == .folder }
    }

    /// Finder's list view: sortable column headers pinned above the rows. The header
    /// reports clicks into `store.sort`; the rows share its column geometry
    /// (`TrashListLayout`) so every column lines up.
    ///
    /// The column widths are the user's own and are fitted to the window here, so a
    /// narrow window shrinks the columns instead of cutting the last one off.
    private var listMode: some View {
        GeometryReader { geometry in
            // Row content starts at rowContentInset (listRowInsets + .inset style inset),
            // so sizing the budget with the same inset keeps header and row widths equal.
            let contentWidth = max(0, geometry.size.width - TrashListLayout.rowContentInset * 2)
            let widths = fittedColumnWidths(layout: columns, contentWidth: contentWidth, leadingWidth: listLeadingWidth)
            let rows = store.listRows
            let rowItems = rows.map(\.item)

            VStack(alignment: .leading, spacing: 0) {
                SortHeaderView(
                    sort: $store.sort,
                    columns: columns,
                    widths: widths,
                    availableWidth: contentWidth,
                    leadingWidth: listLeadingWidth,
                    iconSize: density.iconSize,
                    // The header's box stands for the whole list: ticked when every row
                    // on screen is checked, a dash when only some are.
                    checkboxState: showsCheckBoxes
                        ? CheckedSelection.headerState(selection: store.selection, rows: rowItems.map(\.id))
                        : nil,
                    onToggleAll: { store.toggleAllChecked(in: rowItems) }
                )
                Divider()

                ScrollViewReader { proxy in
                    List(selection: $store.selection) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            ItemRow(
                                item: row.item,
                                visible: columns.visibleColumns,
                                widths: widths,
                                depth: row.depth,
                                // Only the structure views have levels. Under a
                                // kind filter the list is flat, so the triangle would be
                                // a control that does nothing — except for "Folder",
                                // which is a tree of folders.
                                isExpandable: isExpandable(row),
                                isExpanded: row.isExpanded,
                                isLoading: store.loadingFolders.contains(row.item.url.path),
                                onToggle: { store.toggleFolder(row.item) },
                                density: density,
                                showsCheckbox: showsCheckBoxes,
                                isSelected: store.selection.contains(row.item.id),
                                // A tick adds the row to the selection without clearing
                                // the other ticks; the rows as they sit on screen are
                                // what a Shift-click's run is measured along.
                                onToggleChecked: {
                                    store.toggleChecked(row.item, in: rowItems, extendsRange: Self.shiftHeld)
                                }
                            )
                            .id(row.item.id)
                            .tag(row.item.id)
                            // The stripes are drawn here rather than left to
                            // `alternatesRowBackgrounds`: the system stripes and the
                            // selection highlight are painted by different code paths, and on
                            // macOS 26 they disagree about how far the fill reaches — so a
                            // selected row read as taller than its neighbours. One
                            // `Rectangle` for both states keeps every row the same shape.
                            .listRowInsets(EdgeInsets(
                                top: 0, leading: TrashListLayout.rowInset, bottom: 0, trailing: TrashListLayout.rowInset
                            ))
                            .listRowBackground(
                                Rectangle().fill(
                                    store.selection.contains(row.item.id)
                                        ? Color.accentColor.opacity(0.22)
                                        : (index.isMultiple(of: 2) ? Color.primary.opacity(0.05) : Color.clear)
                                )
                            )
                            .listRowSeparatorHidden()
                            .task { await store.measureIfNeeded(row.item) }
                            .contextMenu {
                                if isExpandable(row) {
                                    Button(row.isExpanded ? "Hide What Is Inside" : "Show What Is Inside",
                                          systemImage: row.isExpanded ? "chevron.down" : "chevron.right") {
                                        store.toggleFolder(row.item)
                                    }
                                }
                                Button("Restore", systemImage: "arrow.uturn.backward") { restoreTarget = row.item }
                                Button("Delete Permanently", systemImage: "trash.slash", role: .destructive) {
                                    requestDeletion([row.item])
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listStyle(.inset)
                    .environment(\.listColumnWidths, widths)
                    .onChange(of: store.scrollRequest) { _ in
                        // The store moved the selection on the user's behalf (after a delete or a
                        // restore); follow it so the next item is both visible and previewed.
                        guard let id = store.selection.first else { return }
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        let selected = store.selectedItems
        if selected.count == 1, let item = selected.first {
            // No `.id(item.id)` here on purpose: it tore the whole detail column down and
            // rebuilt it on every selection change. Each preview keys itself on the URL
            // instead, which is both cheaper and enough to swap content correctly.
            DetailView(
                item: item,
                onRestore: { restoreTarget = $0 },
                onDelete: { requestDeletion([$0]) }
            )
        } else if selected.count > 1 {
            // A batch of photos (or documents) is worth seeing all at once rather than
            // collapsing into a "N items selected" summary. Order follows the rows on
            // screen, so the first tile is the topmost selected row.
            MultiPreviewView(
                items: previewSelection,
                totalSize: store.selectedTotalSize,
                onOpen: { store.selection = [$0.id] },
                onRestore: { restoreTarget = $0 },
                onDelete: { requestDeletion($0) }
            )
        } else {
            EmptyStateView(
                "Select an item",
                systemImage: "eye",
                description: "Pick something in the trash to preview it."
            )
        }
    }

    /// The selected rows in the order the user sees them, for the multi-preview waterfall.
    private var previewSelection: [TrashItem] {
        let ids = store.selection
        return store.onScreenItems.filter { ids.contains($0.id) }
    }

    // MARK: - Type filter

    /// The type filter: a row of buttons under the toolbar.
    ///
    /// Every kind carries its name, because the icons alone cannot tell a PDF page from
    /// a text page. The row sits in its own strip rather than in the toolbar: nine
    /// labelled buttons do not fit beside the view switch, the search field and the
    /// rest.
    private var typeFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(typeChoices) { group in
                    typeGroupButton(group)
                }
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(0.05))
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    struct FormatItem: Identifiable {
        let name: String
        let extensions: Set<String>
        var id: String { name }
    }

    private struct TypeGroup: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let kind: TrashItemKind?
        let isAll: Bool
        let formats: [FormatItem]
    }

    private var typeChoices: [TypeGroup] {
        var groups: [TypeGroup] = [TypeGroup(
            id: "all",
            name: "All",
            symbol: "square.stack.3d.down.right",
            kind: nil,
            isAll: true,
            formats: []
        )]
        for kind in TrashItemKind.allCases {
            groups.append(TypeGroup(
                id: "kind-\(kind.rawValue)",
                name: kind.displayName,
                symbol: kind.symbolName,
                kind: kind,
                isAll: false,
                formats: formats(for: kind)
            ))
        }
        return groups
    }

    private func formats(for kind: TrashItemKind) -> [FormatItem] {
        switch kind {
        case .folder, .pdf, .application:
            // Folders have no suffix, an application only has .app, and PDF only has
            // .pdf — so none of them needs a dropdown level.
            return []
        case .image:
            return [
                FormatItem(name: "PNG", extensions: ["png"]),
                FormatItem(name: "JPG", extensions: ["jpg", "jpeg"]),
                FormatItem(name: "GIF", extensions: ["gif"]),
                FormatItem(name: "HEIC", extensions: ["heic", "heif"]),
                FormatItem(name: "TIFF", extensions: ["tif", "tiff"]),
                FormatItem(name: "WEBP", extensions: ["webp"]),
                FormatItem(name: "SVG", extensions: ["svg"]),
                FormatItem(name: "BMP", extensions: ["bmp"]),
            ]
        case .video:
            return [
                FormatItem(name: "MP4", extensions: ["mp4"]),
                FormatItem(name: "MOV", extensions: ["mov"]),
                FormatItem(name: "M4V", extensions: ["m4v"]),
                FormatItem(name: "MKV", extensions: ["mkv"]),
                FormatItem(name: "AVI", extensions: ["avi"]),
            ]
        case .audio:
            return [
                FormatItem(name: "MP3", extensions: ["mp3"]),
                FormatItem(name: "M4A", extensions: ["m4a"]),
                FormatItem(name: "WAV", extensions: ["wav"]),
                FormatItem(name: "FLAC", extensions: ["flac"]),
                FormatItem(name: "AAC", extensions: ["aac"]),
            ]
        case .text:
            return [
                FormatItem(name: "TXT", extensions: ["txt"]),
                FormatItem(name: "MD", extensions: ["md", "markdown"]),
                FormatItem(name: "JSON", extensions: ["json"]),
                FormatItem(name: "CSV", extensions: ["csv"]),
                FormatItem(name: "HTML", extensions: ["html", "htm"]),
                FormatItem(name: "PY", extensions: ["py"]),
            ]
        case .archive:
            return [
                FormatItem(name: "ZIP", extensions: ["zip"]),
                FormatItem(name: "RAR", extensions: ["rar"]),
                FormatItem(name: "7Z", extensions: ["7z"]),
                FormatItem(name: "TAR", extensions: ["tar"]),
                FormatItem(name: "GZ", extensions: ["gz", "tgz"]),
            ]
        case .other:
            return [
                FormatItem(name: "DOCX", extensions: ["docx"]),
                FormatItem(name: "DOC", extensions: ["doc"]),
                FormatItem(name: "XLSX", extensions: ["xlsx"]),
                FormatItem(name: "XLS", extensions: ["xls"]),
                FormatItem(name: "PPTX", extensions: ["pptx"]),
                FormatItem(name: "DMG", extensions: ["dmg"]),
            ]
        }
    }

    private func typeGroupButton(_ group: TypeGroup) -> some View {
        // Which format of this group (if any) is currently chosen.
        let activeFormat = group.formats.first { store.extensionFilter == $0.extensions }
        let kindIsActive: Bool
        if group.isAll {
            kindIsActive = !store.hasTypeFilter
        } else if let kind = group.kind {
            kindIsActive = activeFormat != nil || (store.extensionFilter == nil && store.kindFilter == kind)
        } else {
            kindIsActive = false
        }
        let labelTitle = activeFormat?.name ?? group.name
        let foreground: Color = kindIsActive ? Color.accentColor : Color.secondary

        return HStack(spacing: 0) {
            // Main body: single click filters the entire type (all files of that kind).
            Button {
                if group.isAll {
                    store.selectAllKinds()
                    viewMode = .list
                } else if let kind = group.kind {
                    store.selectKind(kind)
                    // The folder tree only exists in the list view, and the column
                    // browser cannot show levels either — so both go back to the list.
                    if kind == .folder || viewMode == .columns { viewMode = .list }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: group.symbol)
                        .font(.system(size: 11))
                        .frame(width: 14, height: 14)
                    Text(labelTitle)
                        .font(.system(size: 11, weight: kindIsActive ? .medium : .regular))
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.leading, 8)
                .padding(.trailing, group.formats.isEmpty ? 8 : 4)
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !group.formats.isEmpty, let kind = group.kind {
                TypeFormatChevron(
                    groupName: group.name,
                    kind: kind,
                    formats: group.formats,
                    isGroupAllSelected: store.kindFilter == kind && store.extensionFilter == nil,
                    activeExtensions: store.extensionFilter,
                    store: store
                )
            }
        }
        .foregroundStyle(foreground)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(kindIsActive ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .help(group.isAll
            ? "Show the whole trash, by folder"
            : (group.kind == .folder
                ? "Show the trash's folders as a tree"
                : "Click to show all \(group.name.lowercased()) files\(group.formats.isEmpty ? "" : ", or use the arrow for a specific format")"))
    }

    // MARK: - Toolbar

    // Every control carries both an icon and a word: an icon alone leaves the user guessing,
    // and toolbar `Label`s collapse to the glyph by default, so `.titleAndIcon` is explicit.
    //
    // There is no "empty trash" button here on purpose. Deleting only ever acts on what the
    // user selected, so no single click can wipe an entire trash folder.
    fileprivate static var toolbarItemPlacement: ToolbarItemPlacement {
        if #available(macOS 26.0, *) { return .navigation }
        return .automatic
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // The trash-folder menu is not in here: it lives in its own modifier (see
        // `LocationMenuToolbar`), because a conditional inside a toolbar builder needs
        // macOS 13 and the app runs on macOS 12.
        ToolbarItem(placement: Self.toolbarItemPlacement) {
            viewModeSwitcher
                .help("Choose how the trash is displayed")
        }

        ToolbarItem(placement: Self.toolbarItemPlacement) {
            visibleColumnsControl
        }

        ToolbarItem(placement: Self.toolbarItemPlacement) {
            densityControl
        }

        ToolbarItem(placement: Self.toolbarItemPlacement) {
            Button {
                Task { await store.reload() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.titleAndIcon)
            }
            .modifier(ToolbarActionButtonStyle())
            .modifier(ToolbarItemControlSize())
            .disabled(store.isScanning)
            .help("Rescan the trash")
        }
    }

    @ViewBuilder
    private var viewModeSwitcher: some View {
        if #available(macOS 26.0, *) {
            // One glass capsule holding three plain labels instead of an NSSegmentedControl:
            // the segmented control draws its own inset grey track, which sits as a second
            // smaller box inside the toolbar's glass capsule.
            HStack(spacing: 0) {
                ForEach(TrashStore.ViewMode.allCases) { mode in
                    let selected = viewMode == mode
                    Button {
                        viewMode = mode
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 14, weight: selected ? .medium : .regular))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(.background)
                                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                                }
                            }
                            .padding(.horizontal, 4)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            Picker("View", selection: Binding(get: { viewMode }, set: { viewMode = $0 })) {
                ForEach(TrashStore.ViewMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.symbolName)
                        .labelStyle(.titleAndIcon)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
    }

    private var visibleColumnsControl: some View {
        Menu {
            Toggle("Check Boxes", isOn: $showsCheckBoxes)
            ForEach(ItemSort.Column.allCases) { column in
                Toggle(column.displayName, isOn: Binding(
                    get: { columns.isVisible(column) },
                    set: { _ in columns.toggle(column) }
                ))
            }
            Divider()
            Button("Reset Columns", systemImage: "arrow.counterclockwise") {
                columns.reset()
            }
        } label: {
            // Not "Columns": the view picker right next to it already says that.
            Label("Visible Columns", systemImage: "slider.horizontal.3")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 14))
                .modifier(ToolbarMenuLabelFill())
        }
        .modifier(ToolbarItemControlSize())
        .help("Choose which columns the list shows")
    }

    private var densityControl: some View {
        // Flat single-level native menu: Compact / Standard / Relaxed directly inside,
        // without a "Row Density" submenu wrapper.
        Menu {
            ForEach(RowDensity.allCases) { level in
                Toggle(level.displayName, isOn: Binding(
                    get: { density == level },
                    set: { isOn in if isOn { density = level } }
                ))
            }
        } label: {
            Label("Density", systemImage: density.symbolName)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 14))
                .modifier(ToolbarMenuLabelFill())
        }
        .modifier(ToolbarItemControlSize())
        .help("How tight or loose the rows sit")
    }

    private var deletionTitle: String {
        pendingDeletion.count == 1
            ? "Delete “\(pendingDeletion[0].name)” permanently?"
            : "Delete \(pendingDeletion.count) items permanently?"
    }

    private func requestDeletion(_ targets: [TrashItem]) {
        guard !targets.isEmpty else { return }
        pendingDeletion = targets
        isConfirmingDeletion = true
    }

    // MARK: - Restore

    private func performRestore(_ item: TrashItem) {
        if item.originalPath != nil {
            Task { await store.restore(item) }
            return
        }

        // No put-back record: the user has to say where it should go.
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Restore Here"
        panel.message = "“\(item.name)” has no recorded original location. Choose where to put it."
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        Task { await store.restore(item, to: directory) }
    }
}

/// The trash-folder menu in the toolbar.
///
/// It is a modifier of its own rather than an item in the toolbar builder: a
/// conditional inside a toolbar builder needs macOS 13 (`buildIf`), and the app runs
/// on macOS 12 — so the branch has to sit in a view builder, where it is allowed.
///
/// The menu only shows up when there is something to choose: most machines have one
/// trash folder, and a button that can only ever say "Home Trash" is just noise.
private struct LocationMenuToolbar: ViewModifier {
    @ObservedObject var store: TrashStore
    let title: String

    func body(content: Content) -> some View {
        if store.locations.count > 1 {
            content.toolbar {
                ToolbarItem(placement: TrashPeekView.toolbarItemPlacement) {
                    Menu {
                        ForEach(store.locations) { location in
                            Button {
                                store.selectLocation(location.id)
                            } label: {
                                HStack {
                                    Image(systemName: store.selectedLocationID == location.id
                                        ? "checkmark"
                                        : "trash")
                                    Text(location.displayName)
                                    if store.deniedLocationIDs.contains(location.id) {
                                        Image(systemName: "lock.fill")
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    } label: {
                        Label(title, systemImage: "trash")
                            .labelStyle(.titleAndIcon)
                            .modifier(ToolbarMenuLabelFill())
                    }
                    .modifier(ToolbarItemControlSize())
                    .help("Choose which trash folder is shown")
                }
            }
        } else {
            content
        }
    }
}

// MARK: - Toolbar appearance

// On macOS 26+ the toolbar draws its own 36pt glass capsules (the same glass Finder
// uses). Every label is drawn straight onto those capsules with no inner track or
// button of its own, so all capsules share one height and one glass material. Older
// macOS versions keep the stock toolbar styling.

private struct TypeFormatChevron: View {
    let groupName: String
    let kind: TrashItemKind
    let formats: [TrashPeekView.FormatItem]
    let isGroupAllSelected: Bool
    let activeExtensions: Set<String>?
    let store: TrashStore

    @State private var isHovering = false

    var body: some View {
        FormatPopupMenu(
            entries: buildEntries(),
            isHovering: isHovering
        )
        .frame(width: 20, height: 22)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isHovering ? Color.accentColor.opacity(0.22) : Color.clear)
        )
        .onHover { hovering in
            isHovering = hovering
        }
        .help("Hover or click to filter \(groupName.lowercased()) by format")
    }

    private func buildEntries() -> [FormatMenuEntry] {
        var list: [FormatMenuEntry] = [
            FormatMenuEntry(
                title: "All \(groupName)",
                isChecked: isGroupAllSelected
            ) { [store, kind] in
                store.selectKind(kind)
            }
        ]
        list.append(FormatMenuEntry(title: "", isSeparator: true))
        for format in formats {
            list.append(FormatMenuEntry(
                title: format.name,
                isChecked: activeExtensions == format.extensions
            ) { [store, format] in
                store.selectExtensions(format.extensions)
            })
        }
        return list
    }
}

private struct FormatMenuEntry {
    let title: String
    var isSeparator = false
    var isChecked = false
    var action: () -> Void = {}
}

private final class MenuAnchorButton: NSButton {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

private struct FormatPopupMenu: NSViewRepresentable {
    let entries: [FormatMenuEntry]
    let isHovering: Bool

    final class Coordinator: NSObject, @unchecked Sendable {
        var entries: [FormatMenuEntry] = []
        weak var button: NSButton?
        private var isMenuOpen = false
        private var activeMenu: NSMenu?
        var hoverOpenedAlready = false
        private var pendingHoverWork: DispatchWorkItem?
        private let hoverDelay: TimeInterval = 0.2

        @objc func openMenu() {
            guard !isMenuOpen, let button else { return }
            isMenuOpen = true
            defer {
                isMenuOpen = false
                activeMenu = nil
                currentActions = []
            }

            let menu = NSMenu()
            activeMenu = menu
            for (index, entry) in entries.enumerated() {
                if entry.isSeparator {
                    menu.addItem(.separator())
                    continue
                }
                let item = NSMenuItem(
                    title: entry.title,
                    action: #selector(chooseItem(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = index
                item.state = entry.isChecked ? .on : .off
                menu.addItem(item)
            }
            // Blocking menu-tracking loop until the menu closes; entries are read up front.
            let snapshot = entries
            self.currentActions = snapshot.map(\.action)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: button)
        }

        private var currentActions: [() -> Void] = []

        @objc private func chooseItem(_ sender: NSMenuItem) {
            let i = sender.tag
            let action = currentActions.indices.contains(i) ? currentActions[i] : nil
            // Stop menu tracking first so the menu disappears immediately on click release,
            // before the list re-renders for the new filter.
            activeMenu?.cancelTracking()
            action?()
        }

        func requestOpenAsync() {
            DispatchQueue.main.async { [weak self] in
                self?.openMenu()
            }
        }

        func setHovering(_ hovering: Bool) {
            pendingHoverWork?.cancel()
            pendingHoverWork = nil
            if !hovering {
                hoverOpenedAlready = false
                return
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.hoverOpenedAlready, !self.isMenuOpen else { return }
                self.hoverOpenedAlready = true
                self.openMenu()
            }
            pendingHoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + hoverDelay, execute: work)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MenuAnchorButton {
        let button = MenuAnchorButton(frame: NSRect(x: 0, y: 0, width: 20, height: 22))
        button.title = ""
        button.contentTintColor = .secondaryLabelColor
        button.isBordered = false
        button.imageScaling = .scaleNone
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Formats")?
            .withSymbolConfiguration(config)
        let coordinator = context.coordinator
        coordinator.button = button
        coordinator.entries = entries
        button.onClick = { [weak coordinator] in
            coordinator?.hoverOpenedAlready = true
            coordinator?.requestOpenAsync()
        }
        return button
    }

    func updateNSView(_ nsView: MenuAnchorButton, context: Context) {
        context.coordinator.entries = entries
        context.coordinator.setHovering(isHovering)
    }

    static func dismantleNSView(_ nsView: MenuAnchorButton, coordinator: Coordinator) {
        nsView.onClick = nil
    }
}

private struct RemoveDefaultToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

private struct ToolbarItemControlSize: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.controlSize(.regular)
        } else {
            content.controlSize(.small)
        }
    }
}

private struct ToolbarActionButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private struct ToolbarMenuLabelFill: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            // SwiftUI's open-menu highlight wraps the label's inner content box, which is
            // otherwise ~24pt tall inside a 36pt glass capsule. Padding expands that box
            // so the open highlight fills the capsule instead of shrinking inside it.
            content.padding(.vertical, 5).padding(.horizontal, 3)
        } else {
            content
        }
    }
}

