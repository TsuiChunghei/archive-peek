import SwiftUI
import AppKit
import TrashCore

/// Finder's column view: a horizontal strip of columns, each showing one folder.
///
/// Selecting a folder opens the next column; selecting a file below the top level previews
/// it in a trailing column. The first column is the filtered trash list, so search and the
/// type filter keep working; deeper columns read the filesystem through `FolderContentsLoader`.
///
/// Selection is handled with explicit taps rather than `List(selection:)` bindings because
/// a tap has to do two things at once: move the highlight and decide whether to open
/// another column.
struct ColumnBrowserView: View {

    let items: [TrashItem]
    @Binding var selection: Set<TrashItem.ID>
    /// How tight or loose the rows of every column sit.
    var density: RowDensity = .standard
    /// Whether the top column's rows carry a check box. The deeper columns browse the
    /// disk rather than the trash's selection, so they have no box to tick.
    var showsCheckbox = false
    /// Clicks a row's check box. The second argument says whether Shift was held.
    var onToggleChecked: (TrashItem, _ extendsRange: Bool) -> Void = { _, _ in }
    let onRestore: (TrashItem) -> Void
    let onDelete: (TrashItem) -> Void
    let onMeasure: (TrashItem) async -> Void

    /// Folders drilled into below the top level.
    @State private var levels: [URL] = []
    /// Highlight per level, keyed by that level's folder path.
    @State private var selectedByLevel: [String: DirectoryEntry.ID] = [:]
    /// The file selected below the top level, previewed as the trailing column.
    @State private var deepPreview: DirectoryEntry?
    /// The top-column row under the pointer, which is what reveals its check box.
    @State private var hoveredID: TrashItem.ID?

    private let columnWidth: CGFloat = 232

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 0) {
                topColumn
                    .frame(width: columnWidth)
                Divider()

                ForEach(Array(levels.enumerated()), id: \.element.path) { index, folder in
                    SubColumn(
                        url: folder,
                        selectedID: selectedByLevel[folder.path],
                        density: density,
                        onSelect: { handle($0, at: index) }
                    )
                    .frame(width: columnWidth)
                    Divider()
                }

                if let deepPreview {
                    FilePreviewView(url: deepPreview.url, kind: deepPreview.kind)
                        .frame(width: columnWidth + 120)
                }
            }
        }
        // Switching trash location (or filtering the list) invalidates every deeper column.
        // Compared by a cheap fingerprint rather than `items.map(\.id)`, which allocated an
        // array of every id on every single redraw.
        .onChange(of: fingerprint) { _, _ in
            levels.removeAll()
            selectedByLevel.removeAll()
            deepPreview = nil
        }
    }

    private var fingerprint: String {
        "\(items.count)|\(items.first?.id ?? "")|\(items.last?.id ?? "")"
    }

    // MARK: - Top column

    private var topColumn: some View {
        List {
            ForEach(items) { item in
                let isSelected = selection.contains(item.id)
                HStack(spacing: 8) {
                    if showsCheckbox {
                        CheckBoxButton(
                            state: isSelected ? .on : .off,
                            isRevealed: isSelected || hoveredID == item.id,
                            help: isSelected ? "Clear the check mark" : "Check this item to add it to the selection"
                        ) { onToggleChecked(item, NSEvent.modifierFlags.contains(.shift)) }
                    }
                    ThumbnailView(item: item, size: 22)
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if item.isDirectory {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, density.columnPadding)
                .contentShape(Rectangle())
                .listRowBackground(
                    isSelected ? Color.accentColor.opacity(0.22) : Color.clear
                )
                .onTapGesture { handleTopTap(item) }
                .onHover { hovering in
                    // Another row may already have taken over the hover by the time this
                    // one reports that the pointer left it.
                    if hovering {
                        hoveredID = item.id
                    } else if hoveredID == item.id {
                        hoveredID = nil
                    }
                }
                .task { await onMeasure(item) }
                .contextMenu {
                    Button("Restore", systemImage: "arrow.uturn.backward") { onRestore(item) }
                    Button("Delete Permanently", systemImage: "trash.slash", role: .destructive) { onDelete(item) }
                }
            }
        }
        .listStyle(.inset)
    }

    private func handleTopTap(_ item: TrashItem) {
        if NSEvent.modifierFlags.contains(.command) {
            if selection.contains(item.id) {
                selection.remove(item.id)
            } else {
                selection.insert(item.id)
            }
            return
        }

        selection = [item.id]
        levels.removeAll()
        selectedByLevel.removeAll()
        deepPreview = nil

        if item.isDirectory {
            levels.append(item.url)
        }
    }

    // MARK: - Deeper columns

    private func handle(_ entry: DirectoryEntry, at index: Int) {
        selectedByLevel[levels[index].path] = entry.id
        // Everything to the right of the clicked column is now stale.
        levels = Array(levels.prefix(index + 1))
        for stale in levels.dropFirst(index + 1) {
            selectedByLevel[stale.path] = nil
        }

        if entry.isDirectory {
            levels.append(entry.url)
            deepPreview = nil
        } else {
            deepPreview = entry
        }
    }
}

/// One folder's children, loaded on demand.
private struct SubColumn: View {

    let url: URL
    let selectedID: DirectoryEntry.ID?
    let density: RowDensity
    let onSelect: (DirectoryEntry) -> Void

    @State private var entries: [DirectoryEntry] = []
    @State private var failed = false
    @State private var isLoading = true

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView(
                    "Can't read this folder",
                    systemImage: "folder.badge.questionmark"
                )
            } else if entries.isEmpty && !isLoading {
                ContentUnavailableView("Empty folder", systemImage: "folder")
            } else {
                List {
                    ForEach(entries) { entry in
                        HStack(spacing: 8) {
                            ItemIconView(kind: entry.kind, url: entry.url, suffix: entry.extensionLabel, size: 18)
                            Text(entry.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            if entry.isDirectory {
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.vertical, density.columnPadding)
                        .contentShape(Rectangle())
                        .listRowBackground(
                            selectedID == entry.id
                                ? Color.accentColor.opacity(0.22)
                                : Color.clear
                        )
                        .onTapGesture { onSelect(entry) }
                    }
                }
                .listStyle(.inset)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(6)
            }
        }
        .task(id: url) {
            isLoading = true
            let loaded = await FolderContentsLoader.shared.load(at: url)
            guard !Task.isCancelled else { return }
            entries = loaded ?? []
            failed = loaded == nil
            isLoading = false
        }
    }
}
