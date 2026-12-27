import SwiftUI
import TrashCore

/// Browses the contents of a trashed folder without leaving the preview pane.
///
/// The old version listed the first level of names and stopped there. This keeps a
/// navigation trail so sub-folders can be walked, shows a breadcrumb to jump back up, and
/// previews whichever child is selected — the same engines the top-level list uses.
struct FolderBrowserView: View {

    let url: URL

    /// Folders entered below `url`. Empty means the root itself is showing.
    @State private var trail: [URL] = []
    @State private var entries: [DirectoryEntry] = []
    @State private var selectedID: DirectoryEntry.ID?
    @State private var failed = false
    @State private var isLoading = true

    private var current: URL { trail.last ?? url }

    private var selectedEntry: DirectoryEntry? {
        entries.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumb
            Divider()

            if failed {
                ContentUnavailableView(
                    "Can't read this folder",
                    systemImage: "folder.badge.questionmark",
                    description: Text(trail.isEmpty
                        ? "macOS refused access to this folder."
                        : "This folder can no longer be opened.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty && !isLoading {
                ContentUnavailableView("Empty folder", systemImage: "folder")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
                if let entry = selectedEntry, !entry.isDirectory {
                    Divider()
                    FilePreviewView(url: entry.url, kind: entry.kind)
                        .frame(minHeight: 150, idealHeight: 240)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: current) { await load() }
    }

    // MARK: - Breadcrumb

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            Button {
                trail.removeLast(trail.count)
            } label: {
                Label("Back", systemImage: "chevron.left")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderless)
            .disabled(trail.isEmpty)
            .help("Back to the folder's top level")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    crumb(url.lastPathComponent, depth: 0)
                    ForEach(Array(trail.enumerated()), id: \.offset) { index, folder in
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        crumb(folder.lastPathComponent, depth: index + 1)
                    }
                }
            }

            Spacer(minLength: 0)

            if isLoading {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func crumb(_ name: String, depth: Int) -> some View {
        Button {
            trail.removeLast(trail.count - depth)
        } label: {
            Label(name, systemImage: "folder")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .fontWeight(depth == trail.count ? .semibold : .regular)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(depth == trail.count ? .primary : .secondary)
    }

    // MARK: - List

    private var list: some View {
        List(selection: $selectedID) {
            ForEach(entries) { entry in
                row(entry)
                    .tag(entry.id)
            }
        }
        .listStyle(.inset)
    }

    private func extensionText(for entry: DirectoryEntry) -> String {
        guard !entry.isDirectory else { return "Folder" }
        return entry.extensionLabel.isEmpty ? "—" : entry.extensionLabel
    }

    private func row(_ entry: DirectoryEntry) -> some View {
        HStack(spacing: 8) {
            ItemIconView(kind: entry.kind, url: entry.url, suffix: entry.extensionLabel, size: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(extensionText(for: entry))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if !entry.isDirectory {
                Text(entry.sizeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if entry.isDirectory {
                Button {
                    enter(entry)
                } label: {
                    Label("Open", systemImage: "chevron.right")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Open folder")
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture(count: 2).onEnded { if entry.isDirectory { enter(entry) } }
        )
        .contextMenu {
            if entry.isDirectory {
                Button("Open", systemImage: "chevron.right") { enter(entry) }
            }
        }
    }

    // MARK: - Navigation

    private func enter(_ entry: DirectoryEntry) {
        guard entry.isDirectory else { return }
        trail.append(entry.url)
        selectedID = nil
    }

    private func load() async {
        isLoading = true
        failed = false
        let target = current
        let loaded = await FolderContentsLoader.shared.load(at: target)
        guard !Task.isCancelled else { return }
        entries = loaded ?? []
        failed = loaded == nil
        isLoading = false
        // A selection made in the previous folder means nothing here.
        if let selectedID, !entries.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
    }
}
