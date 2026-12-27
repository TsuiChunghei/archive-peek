import SwiftUI
import AppKit
import ImageIO
import PDFKit
import TrashCore
import ArchiveCore

/// Detail column when more than one item is selected: a staggered waterfall of small
/// previews, so a whole batch of photos (or documents) can be eyeballed at once.
///
/// It deliberately does **not** reuse `FilePreviewView`. Those engines are built for one
/// large pane (`NSScrollView`, `PDFView`, `AVPlayerView`, `QLPreviewView`, `WKWebView`),
/// and creating a dozen of them per selection is exactly what made switching files feel
/// slow. Tiles decode a cheap snapshot off the main actor instead; clicking a tile hands
/// the file back to the single-item detail pane where the full engine lives.
struct MultiPreviewView: View {

    let items: [TrashItem]
    let totalSize: UInt64
    let onOpen: (TrashItem) -> Void
    let onRestore: (TrashItem) -> Void
    let onDelete: ([TrashItem]) -> Void

    /// Hard ceiling on tiles: beyond this, more thumbnails cost more than they help.
    private static let displayLimit = 24
    /// A WKWebView per SVG tile is the one expensive tile; allow it for small batches only.
    private static let svgEngineLimit = 8
    private static let inset: CGFloat = 12

    /// Intrinsic width/height ratios read from image metadata (no pixel decode), so real
    /// portrait and landscape photos produce a genuine stagger rather than equal rows.
    @State private var aspects: [String: CGFloat] = [:]

    private var shown: [TrashItem] { Array(items.prefix(Self.displayLimit)) }
    private var signature: String { shown.map(\.id).joined(separator: "|") }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            GeometryReader { proxy in
                let width = max(0, proxy.size.width - Self.inset * 2)
                let result = WaterfallLayout.place(shown.map(tile(for:)), in: width)

                ScrollView {
                    ZStack(alignment: .topLeading) {
                        ForEach(result.frames, id: \.id) { frame in
                            let item = shown[frame.index]
                            MultiPreviewTile(
                                item: item,
                                allowsSVGEngine: items.count <= Self.svgEngineLimit,
                                onOpen: onOpen,
                                onRestore: onRestore,
                                onDelete: { onDelete([$0]) }
                            )
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.x, y: frame.y)
                        }
                    }
                    .frame(width: width, height: result.height, alignment: .topLeading)
                    .padding(Self.inset)
                }
            }

            if items.count > Self.displayLimit { footer }
        }
        .task(id: signature) { await measureAspects() }
    }

    // MARK: - Geometry input

    private func tile(for item: TrashItem) -> WaterfallTile {
        let isImage = item.kind == .image
        return WaterfallTile(
            id: item.id,
            width: isImage ? .image : .document,
            aspectRatio: isImage ? aspects[item.id] : nil
        )
    }

    /// Reads only the header of each image file — `ImageIO` properties, not pixels.
    private func measureAspects() async {
        let targets = shown.filter { $0.kind == .image && !SVGDetector.isSVG($0.url) }
        guard !targets.isEmpty else {
            aspects = [:]
            return
        }
        let measured = await Task.detached { () -> [String: CGFloat] in
            var result: [String: CGFloat] = [:]
            for item in targets {
                guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                        as? [CFString: Any],
                      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
                      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
                      width > 0, height > 0 else { continue }
                result[item.id] = CGFloat(width / height)
            }
            return result
        }.value
        guard !Task.isCancelled else { return }
        aspects = measured
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .foregroundStyle(.secondary)
            Text("\(items.count) items selected")
                .font(.headline)
            Text(ByteCountFormatter.string(fromByteCount: Int64(totalSize), countStyle: .file))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Delete Permanently…", systemImage: "trash.slash", role: .destructive) {
                onDelete(items)
            }
            .labelStyle(.titleAndIcon)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
            Text("Showing the first \(Self.displayLimit) of \(items.count) items. Select fewer to preview the rest.")
                .font(.caption)
            Spacer()
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - One tile

/// A card with a name strip on top and a lightweight snapshot underneath.
struct MultiPreviewTile: View {

    let item: TrashItem
    let allowsSVGEngine: Bool
    let onOpen: (TrashItem) -> Void
    let onRestore: (TrashItem) -> Void
    let onDelete: (TrashItem) -> Void

    var body: some View {
        Button {
            onOpen(item)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ItemIconView(kind: item.kind, url: item.url, suffix: item.extensionLabel, size: 16)
                    Text(item.name)
                        .font(.caption)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)

                Divider()

                MultiPreviewBody(item: item, allowsSVGEngine: allowsSVGEngine)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    // The tile is one big "open" button; an embedded WKWebView must not
                    // swallow the click, and snapshot text does not need to be selectable.
                    .allowsHitTesting(false)
            }
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(.quaternary, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open “\(item.name)” on its own")
        .contextMenu {
            Button("Open Preview", systemImage: "eye") { onOpen(item) }
            Divider()
            Button("Restore", systemImage: "arrow.uturn.backward") { onRestore(item) }
            Button("Delete Permanently", systemImage: "trash.slash", role: .destructive) {
                onDelete(item)
            }
        }
    }
}

/// Routes each kind to its cheap snapshot renderer.
private struct MultiPreviewBody: View {

    let item: TrashItem
    let allowsSVGEngine: Bool

    var body: some View {
        switch item.kind {
        case .image:
            if SVGDetector.isSVG(item.url) {
                if allowsSVGEngine {
                    SVGPreview(url: item.url)
                } else {
                    TilePlaceholder(item: item, note: "SVG · open to render")
                }
            } else {
                TileImage(url: item.url)
            }
        case .pdf:
            TilePDF(url: item.url)
        case .text:
            TileText(url: item.url)
        case .archive:
            TileArchive(url: item.url)
        case .folder:
            TileFolder(url: item.url)
        case .application:
            TileApplication(url: item.url)
        case .video, .audio:
            TilePlaceholder(item: item, note: "Open to play")
        case .other:
            TilePlaceholder(item: item, note: "Open to preview")
        }
    }
}

// MARK: - Lightweight snapshot renderers

/// Downsampled bitmap, cached by `ImageLoader` so revisiting a selection is free.
private struct TileImage: View {

    let url: URL

    @State private var image: NSImage?
    @State private var failure: ImageLoader.Failure?

    private static let pixelBudget = 640

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(4)
            } else if let failure {
                TileNotice(symbol: "photo.badge.exclamationmark", note: failure.title, detail: failure.detail)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            let budget = Self.pixelBudget
            let loaded = await ImageLoader.loadWithRetry(at: url, maxPixel: budget)
            guard !Task.isCancelled else { return }
            switch loaded {
            case .success(let loaded):
                image = loaded
                failure = nil
            case .failure(let reason):
                image = nil
                failure = reason
            }
        }
    }
}

/// First page only, rasterised off the main actor; no `PDFView` per tile.
private struct TilePDF: View {

    let url: URL

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(6)
                    .shadow(radius: 1)
            } else if failed {
                TileNotice(symbol: "doc.richtext", note: "Can't render the first page")
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            let loaded = await Task.detached { () -> NSImage? in
                guard let document = PDFDocument(url: url), let page = document.page(at: 0) else {
                    return nil
                }
                return page.thumbnail(of: NSSize(width: 480, height: 640), for: .cropBox)
            }.value
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

private struct TileText: View {

    let url: URL

    @State private var text: String?

    var body: some View {
        Group {
            if let text {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(8)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            let loaded = await Task.detached { () -> String? in
                guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: 2_048),
                      let decoded = String(data: data, encoding: .utf8) else { return nil }
                return decoded.isEmpty ? " " : decoded
            }.value
            guard !Task.isCancelled else { return }
            text = loaded ?? "This file is not UTF-8 text."
        }
    }
}

private struct TileArchive: View {

    let url: URL

    @State private var caption = "Archive"
    @State private var lines: [String] = []

    var body: some View {
        TileLines(caption: caption, lines: lines)
            .task(id: url) {
                let loaded = await Task.detached { () -> (String, [String]) in
                    guard let snapshot = try? ArchiveInspector().inspect(fileAt: url) else {
                        return ("Archive", ["Could not read this archive"])
                    }
                    let names = snapshot.root.children.prefix(8).map {
                        $0.isDirectory ? "\($0.name)/" : $0.name
                    }
                    return (
                        "\(snapshot.format.displayName) · \(snapshot.totalEntryCount) entries",
                        Array(names)
                    )
                }.value
                guard !Task.isCancelled else { return }
                caption = loaded.0
                lines = loaded.1
            }
    }
}

/// An application shows its own icon, which is the whole point of keeping
/// it apart from a folder.
private struct TileApplication: View {

    let url: URL

    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "app")
                    .font(.system(size: 34))
                    .foregroundStyle(FileIconStyle.kindColor(.application))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(8)
        .task(id: url) {
            let loaded = await Task.detached { ApplicationBundle.icon(at: url, maxPixel: 128) }.value
            guard !Task.isCancelled else { return }
            icon = loaded
        }
    }
}

private struct TileFolder: View {

    let url: URL

    @State private var lines: [String] = []

    var body: some View {
        TileLines(caption: "Folder", lines: lines)
            .task(id: url) {
                let loaded = await Task.detached { () -> [String] in
                    guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
                        return ["Could not read this folder"]
                    }
                    return Array(names.filter { $0 != ".DS_Store" }.prefix(8))
                }.value
                guard !Task.isCancelled else { return }
                lines = loaded
            }
    }
}

private struct TileLines: View {

    let caption: String
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            ForEach(lines, id: \.self) { line in
                HStack(spacing: 5) {
                    Image(systemName: line.hasSuffix("/") ? "folder" : "doc")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(line)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
    }
}

/// Formats with no affordable per-tile renderer: a big colour-coded glyph and a hint.
private struct TilePlaceholder: View {

    let item: TrashItem
    let note: String

    var body: some View {
        let style = FileIconStyle.style(for: item)
        return VStack(spacing: 6) {
            Spacer(minLength: 0)
            Image(systemName: style.symbol)
                .font(.system(size: 34))
                .foregroundStyle(style.color)
                .symbolRenderingMode(.hierarchical)
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TileNotice: View {

    let symbol: String
    let note: String
    var detail: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
