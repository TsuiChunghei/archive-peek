import SwiftUI
import AppKit
import Combine
import TrashCore

/// Column geometry shared by the list header and every row, so the two line up exactly.
enum TrashListLayout {
    static let spacing: CGFloat = 10
    static let iconSize: CGFloat = 28
    /// The grab area at the right edge of a header, where the column is resized.
    static let handleWidth: CGFloat = 8
    /// Matches the horizontal inset `.listStyle(.inset)` gives its rows, so the header
    /// columns sit directly above the row columns.
    static let rowInset: CGFloat = 20
    /// Actual leading/trailing position of row content in an `.inset` List: 20pt from
    /// listRowInsets plus the list style's own ~16pt inset. Header must match this so
    /// checkbox and column cells line up pixel-for-pixel with row cells.
    static let rowContentInset: CGFloat = 36
    /// The check box at the start of a row: how big it is drawn, and the wider slot it
    /// occupies so there is more than the glyph to click on.
    static let checkboxSize: CGFloat = 18
    static let checkboxSlot: CGFloat = 22
    /// Checkbox column cell width in both the header and every row, so it lines up
    /// as a proper grid column just like Name or Size.
    static let checkboxColumnWidth: CGFloat = 22

    /// Where a column's content sits inside its own width.
    static func alignment(for column: ItemSort.Column) -> Alignment {
        switch column {
        case .name, .fileExtension, .originalLocation: return .leading
        case .size, .created, .modified, .deleted: return .trailing
        }
    }
}

/// How tight or loose the rows sit.
///
/// Finder has a single row height; this lets the same list be read three ways — packed
/// tight for a trash folder with hundreds of entries, or opened up for a handful. The
/// choice survives a relaunch like the view mode does.
enum RowDensity: String, CaseIterable, Identifiable {
    case compact
    case standard
    case relaxed

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .relaxed: return "Relaxed"
        }
    }

    var symbolName: String {
        switch self {
        case .compact: return "rectangle.compress.vertical"
        case .standard: return "rectangle"
        case .relaxed: return "rectangle.expand.vertical"
        }
    }

    /// The icon in a list row. A `List` on macOS sizes its rows to their content, so the
    /// icon and the padding below are what actually make a row taller or shorter.
    var iconSize: CGFloat {
        switch self {
        case .compact: return 18
        case .standard: return 28
        case .relaxed: return 36
        }
    }

    /// Room above and below a row's content.
    var verticalPadding: CGFloat {
        switch self {
        case .compact: return 0
        case .standard: return 3
        case .relaxed: return 8
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .compact: return 12
        case .standard: return 13
        case .relaxed: return 14
        }
    }

    /// The icon grid follows the same choice: bigger thumbnails and more air between them.
    var gridThumbnail: CGFloat {
        switch self {
        case .compact: return 48
        case .standard: return 64
        case .relaxed: return 72
        }
    }

    var gridSpacing: CGFloat {
        switch self {
        case .compact: return 8
        case .standard: return 14
        case .relaxed: return 22
        }
    }

    /// Room above and below a row of the column view, whose rows are smaller to begin with.
    var columnPadding: CGFloat {
        switch self {
        case .compact: return 0
        case .standard: return 2
        case .relaxed: return 5
        }
    }
}

/// The list's column preferences: which columns are shown and how wide they are.
///
/// The widths and the visible set belong to the user — they survive a relaunch, the way
/// Finder remembers its own column widths. The rules live in `ColumnLayout` (in
/// `TrashCore`, unit-tested); this type only adds the storage and the points the
/// SwiftUI views work in.
/// An ObservableObject rather than an @Observable class: the Observation framework
/// is macOS 14+, and this app runs on macOS 12.
final class ColumnLayoutStore: ObservableObject {

    /// The user's preferences.
    @Published private(set) var layout: ColumnLayout

    private let defaults: UserDefaults
    private let storageKey = "trashpeek.columnLayout"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(ColumnLayout.self, from: data) {
            layout = decoded
        } else {
            layout = ColumnLayout()
        }
        // One-time cleanup: Original Location sits last and is mostly "—" in the trash.
        // Hide it from saved layouts once so substantive columns sit at the end.
        if !defaults.bool(forKey: Self.originalLocationMigrationKey) {
            if layout.isVisible(.originalLocation) {
                layout.toggle(.originalLocation)
            }
            defaults.set(true, forKey: Self.originalLocationMigrationKey)
            defaults.set(try? JSONEncoder().encode(layout), forKey: storageKey)
        }
    }

    private static let originalLocationMigrationKey = "trashpeek.hideOriginalLocationMigrated"

    /// The visible columns, in their fixed order.
    var visibleColumns: [ItemSort.Column] { layout.visibleColumns }

    func isVisible(_ column: ItemSort.Column) -> Bool { layout.isVisible(column) }

    /// Moves the divider at the right edge of a column.
    func resize(
        column: ItemSort.Column,
        by delta: CGFloat,
        availableWidth: CGFloat,
        leadingWidth: CGFloat
    ) {
        layout.resize(
            column: column,
            by: Double(delta),
            availableWidth: Double(availableWidth),
            spacing: Double(TrashListLayout.spacing),
            leadingWidth: Double(leadingWidth)
        )
        save()
    }

    /// Shows or hides a column.
    func toggle(_ column: ItemSort.Column) {
        layout.toggle(column)
        save()
    }

    /// Back to the default widths, with every column shown.
    func reset() {
        layout.reset()
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

/// Finder-style column headers pinned above the trash list.
///
/// Clicking a header sorts by that column; clicking the active one reverses the
/// direction. The rule itself lives in `ItemSort` (unit-tested) — this view only reports
/// the click and draws the arrow.
///
/// The header is also the list's column control: the divider at the right edge of a
/// header resizes that column, and a right-click opens the menu that says which columns
/// are shown. Both live in `ColumnLayout`, so the header and the rows below it always
/// agree on the widths.
struct SortHeaderView: View {

    /// Stable coordinate space for column resize drags. Measuring in the handle's own
    /// space feeds back into itself: the handle moves as the column resizes, so the
    /// pointer's local position drifts and deltas flip sign, which makes columns jitter.
    static let dragCoordinateSpace = "trashListHeader"

    @Binding var sort: ItemSort
    let columns: ColumnLayoutStore
    /// The widths to draw with, already fitted to the room the list has.
    let widths: [ItemSort.Column: CGFloat]
    /// The room the row content has, without the list's own inset.
    let availableWidth: CGFloat
    /// Everything in front of the first column, plus its gap. Must be the same value the
    /// rows are laid out with, or the header columns drift away from the row columns.
    let leadingWidth: CGFloat
    /// The icon column's size, which follows the row density.
    let iconSize: CGFloat
    /// The header's own check box: ticked when every row is checked, a dash when only some
    /// are. `nil` hides the check box column entirely.
    var checkboxState: CheckedSelection.HeaderState? = nil
    /// Checks every row, or clears the selection when they all are checked already.
    var onToggleAll: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: TrashListLayout.spacing) {
            if let checkboxState {
                CheckBoxButton(
                    state: checkboxState,
                    help: "Check every row, or clear the selection"
                ) { onToggleAll?() }
                .frame(width: TrashListLayout.checkboxColumnWidth, height: 20, alignment: .center)
            }
            // The icon column carries no title, but keeps its width so names align.
            Color.clear
                .frame(width: iconSize, height: 1)

            ForEach(columns.visibleColumns) { column in
                headerCell(column)
            }
        }
        // Fixed 20pt content height so toggling the checkbox column never changes
        // the header bar's height.
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20, alignment: .leading)
        .coordinateSpace(name: Self.dragCoordinateSpace)
        .padding(.horizontal, TrashListLayout.rowContentInset)
        .padding(.vertical, 5)
        .background(.bar)
        // Right-click the header to say which columns are shown.
        .contextMenu { columnMenu }
    }

    /// One header cell: the sort button, plus the divider that resizes the column.
    private func headerCell(_ column: ItemSort.Column) -> some View {
        let alignment = TrashListLayout.alignment(for: column)
        return header(column, alignment: alignment)
            .frame(width: widths[column], alignment: alignment)
            .overlay(alignment: .trailing) {
                ColumnResizeHandle { delta in
                    columns.resize(
                        column: column,
                        by: delta,
                        availableWidth: availableWidth,
                        leadingWidth: leadingWidth
                    )
                }
            }
    }

    private func header(_ column: ItemSort.Column, alignment: Alignment) -> some View {
        let isActive = sort.column == column
        return Button {
            sort.select(column)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: column.symbolName)
                    .font(.caption)
                Text(column.displayName)
                    .fontWeight(isActive ? .semibold : .regular)
                if isActive {
                    Image(systemName: sort.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: alignment)
            // A trailing column keeps its text clear of the resize handle.
            .padding(.trailing, alignment == .trailing ? TrashListLayout.handleWidth : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? Color.primary : Color.secondary)
        .help(isActive
            ? "Reverse the order"
            : "Sort by \(column.displayName.lowercased())")
    }

    /// The menu behind a right-click on the header: which columns are shown, and a way
    /// back to the defaults.
    @ViewBuilder
    private var columnMenu: some View {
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
    }
}

/// The grab area at the right edge of a column header.
///
/// The divider belongs to the column on its left: dragging it moves that column's right
/// edge, and the space comes from the column on the right (see `ColumnLayout.resize`).
private struct ColumnResizeHandle: View {

    let onResize: (CGFloat) -> Void

    @State private var isHovering = false
    /// Pointer x in the header's fixed coordinate space at the previous move event.
    @State private var lastX: CGFloat?

    var body: some View {
        Rectangle()
            .fill(.clear)
            .frame(width: TrashListLayout.handleWidth)
            .contentShape(Rectangle())
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(isHovering ? Color.accentColor : Color.primary.opacity(0.14))
                    .frame(width: 1)
            }
            .onHover { hovering in
                isHovering = hovering
                // The double-arrow cursor is the only hint that the edge can be dragged.
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(SortHeaderView.dragCoordinateSpace))
                    .onChanged { value in
                        let x = value.location.x
                        if let lastX {
                            onResize(x - lastX)
                        }
                        lastX = x
                    }
                    .onEnded { _ in lastX = nil }
            )
    }
}

/// One row in the trash list, laid out in the same columns as `SortHeaderView`.
/// The resolved widths shared by header and rows, injected through the environment so
/// AppKit-backed `List` rows refresh whenever any column width changes (not just when
/// the outer pane width changes).
private struct ListColumnWidthsKey: EnvironmentKey {
    static let defaultValue: [ItemSort.Column: CGFloat] = [:]
}

extension EnvironmentValues {
    var listColumnWidths: [ItemSort.Column: CGFloat] {
        get { self[ListColumnWidthsKey.self] }
        set { self[ListColumnWidthsKey.self] = newValue }
    }
}

/// Widths used by both header and rows.
///
/// Stored user widths are drawn as-is; leftover space is shared equally between every
/// visible column (so no single column balloons), and when the columns are wider than the
/// pane every column is scaled by one constant factor. A column drag only exchanges width
/// between two neighbouring columns, so the total — and with it each column's share of the
/// leftover — stays constant: only the dragged column and its neighbour change, and no
/// other column resizes or jitters while dragging.
func fittedColumnWidths(
    layout: ColumnLayoutStore,
    contentWidth: CGFloat,
    leadingWidth: CGFloat
) -> [ItemSort.Column: CGFloat] {
    let visible = layout.visibleColumns
    guard !visible.isEmpty else { return [:] }

    var result: [ItemSort.Column: CGFloat] = [:]
    var total: CGFloat = 0
    for column in visible {
        let width = CGFloat(layout.layout.width(for: column))
        result[column] = width
        total += width
    }

    let budget = max(0, contentWidth - leadingWidth - TrashListLayout.spacing * CGFloat(visible.count))
    if budget >= total {
        let extra = (budget - total) / CGFloat(visible.count)
        for column in visible {
            result[column] = (result[column] ?? 0) + extra
        }
    } else if total > 0 {
        let factor = budget / total
        for column in visible {
            result[column] = (result[column] ?? 0) * factor
        }
    }
    return result
}

struct ItemRow: View {

    let item: TrashItem
    /// The columns to draw, in order.
    let visible: [ItemSort.Column]
    let widths: [ItemSort.Column: CGFloat]

    @Environment(\.listColumnWidths) private var environmentWidths

    private var effectiveWidths: [ItemSort.Column: CGFloat] {
        environmentWidths.isEmpty ? widths : environmentWidths
    }
    /// How deep the row sits in the trash's own folder structure. The trash's top
    /// level is 0.
    var depth: Int = 0
    /// Whether the row opens into what is inside the folder.
    var isExpandable: Bool = false
    /// Whether the folder is open right now.
    var isExpanded: Bool = false
    /// Whether the folder's contents are still being read.
    var isLoading: Bool = false
    /// Opens or closes the folder.
    var onToggle: (() -> Void)? = nil
    /// How tight or loose the row sits.
    var density: RowDensity = .standard
    /// Whether the row carries a check box in front of its icon.
    var showsCheckbox = false
    /// Whether the row is part of the selection — which is also what its check box shows.
    var isSelected = false
    /// Clicks the row's check box: adds the row to the selection or takes it back out,
    /// without touching the other checked rows.
    var onToggleChecked: (() -> Void)? = nil

    /// Whether the pointer is over the row, which is what reveals an unchecked box.
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: TrashListLayout.spacing) {
            if showsCheckbox {
                CheckBoxButton(
                    state: isSelected ? .on : .off,
                    // A column of empty boxes on every row is noise, so an unchecked box
                    // waits for the row to be hovered — the way Explorer does it — and
                    // stays visible once the row is checked.
                    isRevealed: isSelected || isHovering,
                    help: isSelected ? "Clear the check mark" : "Check this item to add it to the selection"
                ) { onToggleChecked?() }
                .frame(width: TrashListLayout.checkboxColumnWidth, alignment: .center)
            }
            // The top level carries the colour-coded type icon. Inside a folder the
            // rows are already one level in, and a second column of icons at the left
            // edge made every level look flush with the root — so nested rows omit
            // the icon. The frame stays (only the drawing is hidden) so the name and
            // every following column keep the same x coordinates as the header.
            if depth == 0 {
                ThumbnailView(item: item, size: density.iconSize)
            } else {
                // Not merely transparent: an invisible thumbnail would still run its
                // loading task and decode images nobody can see.
                Color.clear.frame(width: density.iconSize, height: density.iconSize)
                    .accessibilityHidden(true)
            }

            ForEach(visible) { column in
                cell(column, width: effectiveWidths[column] ?? 120)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.system(size: density.fontSize))
        .padding(.vertical, density.verticalPadding)
        .onHover { isHovering = $0 }
    }

    /// One cell of the row. The cells mirror the header exactly, so every column lines
    /// up and the values sit where their heading is.
    @ViewBuilder
    private func cell(_ column: ItemSort.Column, width: CGFloat) -> some View {
        switch column {
        case .name:
            // The disclosure lives in the name cell, and the indentation is applied
            // inside that cell — so the other columns stay lined up with their
            // headings no matter how deep the row sits.
            HStack(spacing: 4) {
                // The disclosure slot is reserved on *every* row, not only on the
                // folders that have a triangle. Without the placeholder a child file
                // starts 14pt in but its parent's name starts after a 16pt chevron,
                // so the two names land at almost the same x and the level is
                // invisible. Keeping the slot empty for leaves makes each level a
                // real, visible step to the right.
                if isExpandable {
                    Button {
                        onToggle?()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12, height: 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isExpanded ? "Hide what is inside" : "Show what is inside")
                } else {
                    Color.clear
                        .frame(width: 12, height: 12)
                }
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                }
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.leading, CGFloat(depth) * 10)
            .frame(width: width, alignment: .leading)
        case .fileExtension:
            Text(extensionText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: width, alignment: .leading)
        case .size:
            Text(sizeText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: max(0, width - TrashListLayout.handleWidth), alignment: .trailing)
                .padding(.trailing, TrashListLayout.handleWidth)
        case .created:
            Text(Self.dateText(item.createdAt))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: max(0, width - TrashListLayout.handleWidth), alignment: .trailing)
                .padding(.trailing, TrashListLayout.handleWidth)
        case .modified:
            Text(Self.dateText(item.modifiedAt))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: max(0, width - TrashListLayout.handleWidth), alignment: .trailing)
                .padding(.trailing, TrashListLayout.handleWidth)
        case .deleted:
            Text(deletedText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: max(0, width - TrashListLayout.handleWidth), alignment: .trailing)
                .padding(.trailing, TrashListLayout.handleWidth)
        case .originalLocation:
            Text(locationText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: width, alignment: .leading)
                .help(item.originalDirectory ?? "macOS has no put-back record for this item")
        }
    }

    private var extensionText: String {
        item.extensionLabel.isEmpty ? "—" : item.extensionLabel
    }

    private var sizeText: String {
        if let size = item.size {
            return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        }
        return item.isDirectory ? "measuring…" : "—"
    }

    private var deletedText: String {
        guard let deletedAt = item.deletedAt else { return "—" }
        return deletedAt.formatted(.relative(presentation: .numeric))
    }

    private var locationText: String {
        guard let directory = item.originalDirectory else { return "—" }
        return (directory as NSString).abbreviatingWithTildeInPath
    }

    /// Full day + time for the two file dates. Date Deleted stays relative ("3 days
    /// ago") because that is the question a trash list is answered by.
    static func dateText(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .numeric, time: .shortened)
    }
}

/// A check box drawn by hand rather than a stock `Toggle`.
///
/// Two things a `Toggle` cannot do: sit invisible in a list row until the row is hovered
/// or checked (the way Explorer shows its item check boxes), and show the "some of them"
/// state the header needs when only part of the list is checked.
struct CheckBox: View {

    /// Off, mixed or on — the same three states for every box. A row's box is just the
    /// one-row case; only the header's can ever be `.mixed`.
    let state: CheckedSelection.HeaderState
    /// A circle for the icon grid, where the box floats over a thumbnail.
    var isRound = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isRound ? TrashListLayout.checkboxSize / 2 : 3.5)
        let isFilled = state != .off
        ZStack {
            if isFilled {
                shape.fill(Color.accentColor)
            } else if isRound {
                // Over a photo an outline alone disappears; a disc of the window's own
                // colour keeps the empty box legible.
                shape.fill(Color(nsColor: .controlBackgroundColor))
            }
            shape.strokeBorder(
                isFilled ? Color.accentColor : Color.primary.opacity(0.4),
                lineWidth: 1
            )
            switch state {
            case .off:
                EmptyView()
            case .on:
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            case .mixed:
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: TrashListLayout.checkboxSize, height: TrashListLayout.checkboxSize)
        .shadow(color: isRound ? .black.opacity(0.25) : .clear, radius: 1, y: 0.5)
    }
}

/// The clickable check box at the start of a row or the corner of an icon.
///
/// A `Button` on purpose: inside a `List` with a selection, a button takes the click and
/// the row does not — which is exactly the point, since ticking a box must not replace
/// the selection with that one row.
struct CheckBoxButton: View {

    let state: CheckedSelection.HeaderState
    /// Whether the box can be seen. An unchecked box stays hidden until its row is hovered
    /// or selected; it still occupies its slot so nothing shifts when it appears.
    var isRevealed = true
    var isRound = false
    var help = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CheckBox(state: state, isRound: isRound)
                .frame(width: TrashListLayout.checkboxSlot, height: TrashListLayout.checkboxSlot)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isRevealed ? 1 : 0)
        .animation(.easeInOut(duration: 0.12), value: isRevealed)
        .help(help)
        .accessibilityLabel(state == .on ? "Checked" : "Check box")
    }
}

/// Small icon for a row or an icon-grid cell. Images get a real (downsampled) thumbnail;
/// everything else uses a symbol, so a list of thousands of items stays cheap.
struct ThumbnailView: View {

    let item: TrashItem
    var size: CGFloat = 34

    @State private var image: NSImage?

    var body: some View {
        let style = FileIconStyle.style(for: item)
        return ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else if item.kind == .application {
                // An application shows its own icon; the tinted glyph is only what
                // stands in until the icon has been read off the bundle.
                ItemIconView(kind: item.kind, url: item.url, suffix: item.extensionLabel, size: size)
            } else {
                // Colour + glyph + a faint tinted tile: at 22–28pt a tint alone is too
                // subtle to tell a .pyi from a .dylib at a glance.
                Image(systemName: style.symbol)
                    .font(.system(size: size * 0.53))
                    .foregroundStyle(style.color)
                    .frame(width: size, height: size)
                    .background(
                        RoundedRectangle(cornerRadius: size * 0.15)
                            .fill(style.color.opacity(0.14))
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.15))
        .task(id: item.id) {
            guard item.kind == .image else { return }
            let url = item.url
            // Thumbnails are cached, so scrolling back over the same photos is free.
            let pixels = Int(size * (NSScreen.main?.backingScaleFactor ?? 2))
            let loaded = await Task.detached { ImageLoader.thumbnail(at: url, maxPixel: pixels) }.value
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}
