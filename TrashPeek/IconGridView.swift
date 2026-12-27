import SwiftUI
import AppKit
import TrashCore

/// Finder's icon view: a grid of thumbnails with names underneath.
///
/// Selection is driven by tap gestures rather than a `List` binding so that Command-click
/// can extend a selection the same way it does in the list. The check box in each icon's
/// corner extends it too, one icon at a time, without a modifier key.
struct IconGridView: View {

    let items: [TrashItem]
    @Binding var selection: Set<TrashItem.ID>
    /// The shared sort state. Icon view has no column headers, so — like Finder's icon
    /// view — the order is chosen from the context menu instead.
    @Binding var sort: ItemSort
    /// Bumped by the store only when it moved the selection itself (after a delete or a
    /// restore). Scrolling on every selection change would re-lay-out the whole grid on
    /// each click, which is exactly the stutter this avoids.
    let scrollRequest: Int
    /// How tight or loose the grid sits: the thumbnails' size and the air between them.
    var density: RowDensity = .standard
    /// Whether every icon carries a check box in its top-left corner.
    var showsCheckbox = false
    /// Clicks an icon's check box. The second argument says whether Shift was held.
    var onToggleChecked: (TrashItem, _ extendsRange: Bool) -> Void = { _, _ in }
    let onRestore: (TrashItem) -> Void
    let onDelete: (TrashItem) -> Void
    let onMeasure: (TrashItem) async -> Void

    /// The cells follow the density: the thumbnail plus room for the caption on either side.
    private var columns: [GridItem] {
        [GridItem(
            .adaptive(minimum: density.gridThumbnail + 40, maximum: density.gridThumbnail + 76),
            spacing: density.gridSpacing
        )]
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: density.gridSpacing) {
                    ForEach(items) { item in
                        IconCell(
                            item: item,
                            isSelected: selection.contains(item.id),
                            density: density,
                            showsCheckbox: showsCheckbox,
                            onToggleChecked: { onToggleChecked(item, NSEvent.modifierFlags.contains(.shift)) }
                        )
                        .id(item.id)
                        .onTapGesture { handleTap(item) }
                        .task { await onMeasure(item) }
                        .contextMenu {
                            Button("Restore", systemImage: "arrow.uturn.backward") { onRestore(item) }
                            Button("Delete Permanently", systemImage: "trash.slash", role: .destructive) { onDelete(item) }
                            Divider()
                            Menu("Sort By", systemImage: "arrow.up.arrow.down") {
                                ForEach(ItemSort.Column.allCases) { column in
                                    Button {
                                        sort.select(column)
                                    } label: {
                                        if sort.column == column {
                                            Label(
                                                "\(column.displayName) — \(sort.ascending ? "ascending" : "descending")",
                                                systemImage: sort.ascending ? "chevron.up" : "chevron.down"
                                            )
                                        } else {
                                            Label(column.displayName, systemImage: column.symbolName)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .onChange(of: scrollRequest) { _, _ in
                guard let id = selection.first else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func handleTap(_ item: TrashItem) {
        if NSEvent.modifierFlags.contains(.command) {
            if selection.contains(item.id) {
                selection.remove(item.id)
            } else {
                selection.insert(item.id)
            }
        } else {
            selection = [item.id]
        }
    }
}

private struct IconCell: View {

    let item: TrashItem
    let isSelected: Bool
    let density: RowDensity
    let showsCheckbox: Bool
    let onToggleChecked: () -> Void

    /// Hovering is what reveals an unchecked box, so it has to be tracked per cell.
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 6) {
            ThumbnailView(item: item, size: density.gridThumbnail)
                .frame(width: density.gridThumbnail, height: density.gridThumbnail)

            Text(item.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .overlay(alignment: .topLeading) {
            // The box sits on the icon's corner, where Explorer puts it, rather than in
            // a column of its own — an icon grid has no columns to line up with.
            if showsCheckbox {
                CheckBoxButton(
                    state: isSelected ? .on : .off,
                    isRevealed: isSelected || isHovering,
                    isRound: true,
                    help: isSelected ? "Clear the check mark" : "Check this item to add it to the selection"
                ) { onToggleChecked() }
                .offset(x: -5, y: -5)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}
