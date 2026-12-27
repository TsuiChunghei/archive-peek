import SwiftUI
import AppKit
import ImageIO
import PDFKit
import AVKit
import Quartz
import TrashCore

/// Detail column: preview on top, facts and actions underneath.
struct DetailView: View {

    let item: TrashItem
    let onRestore: (TrashItem) -> Void
    let onDelete: (TrashItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            FilePreviewView(url: item.url, kind: item.kind)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()

            facts
                .padding(16)
                .background(.quaternary.opacity(0.25))
        }
    }

    // MARK: - Facts

    private var facts: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    onRestore(item)
                } label: {
                    Label(item.originalPath == nil ? "Restore to…" : "Restore", systemImage: "arrow.uturn.backward")
                        .labelStyle(.titleAndIcon)
                }
                Button(role: .destructive) {
                    onDelete(item)
                } label: {
                    Label("Delete", systemImage: "trash.slash")
                        .labelStyle(.titleAndIcon)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                fact("Kind", item.kind.displayName)
                fact("Size", item.size.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                } ?? "—")
                if let count = item.fileCount {
                    fact("Items", "\(count)")
                }
                fact("Created", item.createdAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                fact("Modified", item.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                fact("Deleted", item.deletedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                fact("Original location", originalLocationDescription)
                fact("In trash at", item.url.deletingLastPathComponent().path)
            }
        }
    }

    private var originalLocationDescription: String {
        switch OriginalLocation.resolve(for: item) {
        case .available(_, let directory): return directory
        case .missingFolder: return "\(item.originalPath ?? "") (folder no longer exists)"
        case .notRecorded: return "Not recorded by macOS"
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 108, alignment: .trailing)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Preview routing

/// Picks a preview engine for one file.
///
/// Shared by the detail pane and by the folder browser, so a file reached by walking into
/// a trashed folder previews exactly like one selected at the top level.
struct FilePreviewView: View {

    let url: URL
    let kind: TrashItemKind

    var body: some View {
        if kind == .image, SVGDetector.isSVG(url) {
            // SVG is classified as an image by its UTI, but ImageIO cannot decode it.
            SVGPreview(url: url)
                .help("Scroll or pinch to zoom")
        } else {
            switch kind {
            case .image:
                ImagePreview(url: url)
            case .pdf:
                PDFPreview(url: url)
            case .video, .audio:
                MediaPreview(url: url)
            case .text:
                TextPreview(url: url)
            case .archive:
                ArchivePreview(url: url)
            case .folder:
                FolderBrowserView(url: url)
            case .application:
                ApplicationPreview(url: url)
            case .other:
                QuickLookPreview(url: url)
            }
        }
    }
}

// MARK: - Application

/// An application bundle: its own icon and what its `Info.plist` says about it.
///
/// The metadata is what tells one app from another — two apps in the trash are
/// often both called "Utility.app", and the icon is what tells them apart at a
/// glance.
struct ApplicationPreview: View {

    let url: URL

    @State private var icon: NSImage?
    @State private var info: ApplicationBundle.Info?

    var body: some View {
        VStack(spacing: 20) {
            iconView
            if let info {
                facts(info)
            } else {
                Text("This bundle has no readable Info.plist.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(24)
        .task(id: url) { await load() }
    }

    // MARK: - Pieces

    private var iconView: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
            } else {
                Image(systemName: "app")
                    .font(.system(size: 56))
                    .foregroundStyle(FileIconStyle.kindColor(.application))
                    .frame(width: 96, height: 96)
            }
        }
    }

    private func facts(_ info: ApplicationBundle.Info) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let name = info.name { fact("Name", name) }
            if let identifier = info.identifier { fact("Identifier", identifier) }
            if let version = info.version { fact("Version", version) }
            if let build = info.build { fact("Build", build) }
            if let minimum = info.minimumSystem { fact("Minimum macOS", minimum) }
            if let executable = info.executable { fact("Executable", executable) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 108, alignment: .trailing)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Loading

    private func load() async {
        let target = url
        let loaded = await Task.detached { ApplicationBundle.icon(at: target, maxPixel: 192) }.value
        guard !Task.isCancelled else { return }
        icon = loaded
        info = await Task.detached { ApplicationBundle.Info.read(at: target) }.value
    }
}

// MARK: - Image

/// Images are decoded through ImageIO and downsampled, so a 60 MP photo never gets
/// rasterised at full size just to be shown in a preview pane.
///
/// The decode size follows the pane rather than a fixed ceiling: a small pane does not
/// need 4096 px, and the result is cached so walking back through a list costs nothing.
struct ImagePreview: View {

    let url: URL

    @State private var image: NSImage?
    @State private var failure: ImageLoader.Failure?

    private struct Request: Hashable {
        let url: URL
        let maxPixel: Int
    }

    var body: some View {
        GeometryReader { proxy in
            let maxPixel = Self.maxPixel(for: proxy.size)
            Group {
                if let image {
                    ZoomableImageView(image: image)
                        .help("Scroll or pinch to zoom · double-click to switch between fit and actual size")
                } else if let failure {
                    EmptyStateView(
                        failure.title,
                        systemImage: "photo.badge.exclamationmark",
                        description: failure.detail
                    )
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: Request(url: url, maxPixel: maxPixel)) {
                await load(maxPixel: maxPixel)
            }
        }
    }

    private func load(maxPixel: Int) async {
        let target = url
        let loaded = await ImageLoader.loadWithRetry(at: target, maxPixel: maxPixel)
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

    /// Decode budget for a pane of `size` points.
    ///
    /// Two screens' worth of pixels of headroom keeps zooming in sharp, and quantising to
    /// 512 px steps stops a live window resize from re-decoding on every frame.
    private static func maxPixel(for size: CGSize) -> Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let longest = max(size.width, size.height) * scale
        let wanted = max(longest * 2, 512)
        let quantised = (wanted / 512).rounded(.up) * 512
        return Int(min(quantised, 8_192))
    }
}

/// Fits an image to the pane and lets the user zoom and pan.
///
/// A plain `Image().scaledToFit()` inside a `ScrollView` sizes against the image's natural
/// dimensions instead of the pane, which is why large pictures used to overflow and need
/// dragging. Here the document view is kept exactly as large as the clip view, so
/// magnification 1.0 always means "whole picture visible".
struct ZoomableImageView: NSViewRepresentable {

    let image: NSImage

    func makeNSView(context: Context) -> ImageScrollView {
        let scroll = ImageScrollView()
        scroll.allowsMagnification = true
        scroll.minMagnification = 1.0
        scroll.maxMagnification = 32.0
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.image = image
        scroll.documentView = imageView
        scroll.setImage(image)
        return scroll
    }

    func updateNSView(_ nsView: ImageScrollView, context: Context) {
        nsView.setImage(image)
    }
}

/// `NSScrollView` that keeps its image view exactly as large as the visible area, so the
/// image always fits at magnification 1.0 and zooming grows from there.
final class ImageScrollView: NSScrollView {

    private var imageView: NSImageView? {
        documentView as? NSImageView
    }

    func setImage(_ image: NSImage) {
        guard let imageView else { return }
        guard imageView.image !== image else { return }
        imageView.image = image
        // A new picture should start fitted rather than inheriting the previous zoom.
        magnification = 1.0
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let imageView else { return }
        // The clip view's *frame* is the unscaled visible size; its bounds shrink once
        // magnified, so using bounds here would make the document collapse as you zoom.
        let size = contentView.frame.size
        guard size.width > 0, size.height > 0 else { return }
        if imageView.frame.size != size {
            imageView.frame = NSRect(origin: .zero, size: size)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            toggleActualSize()
        } else {
            super.mouseDown(with: event)
        }
    }

    /// Double-click toggles between "fits the pane" and the image's own pixel size.
    private func toggleActualSize() {
        guard let imageView, let image = imageView.image else { return }
        let visible = contentView.frame.size
        guard visible.width > 0, visible.height > 0 else { return }

        let natural = image.size
        guard natural.width > 0, natural.height > 0 else { return }

        if magnification > 1.01 {
            magnification = 1.0
            return
        }
        let fitScale = min(visible.width / natural.width, visible.height / natural.height)
        guard fitScale > 0 else { return }
        let actual = min(max(1.0 / fitScale, minMagnification), maxMagnification)
        // Centre the zoom on whatever the user was looking at.
        let centre = contentView.bounds.midX / magnification
        let centreY = contentView.bounds.midY / magnification
        magnification = actual
        let newBounds = contentView.bounds.size
        contentView.scroll(to: NSPoint(
            x: centre - newBounds.width / 2,
            y: centreY - newBounds.height / 2
        ))
        reflectScrolledClipView(contentView)
    }
}

// MARK: - PDF

/// Loads the document off the main actor: `PDFDocument(url:)` parses the page tree and
/// can take long enough to drop frames on a large file.
struct PDFPreview: NSViewRepresentable {

    let url: URL

    final class Coordinator {
        var task: Task<Void, Never>?
        var loadedURL: URL?

        deinit { task?.cancel() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        load(into: view, context: context)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        load(into: nsView, context: context)
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.task?.cancel()
        nsView.document = nil
    }

    /// Carries a freshly parsed document back to the main actor.
    ///
    /// `PDFDocument` is a non-`Sendable` class, so it cannot be returned from a detached
    /// task directly. It is created on the background thread and only ever touched on the
    /// main actor afterwards, which is what makes this hand-off safe.
    private struct LoadedDocument: @unchecked Sendable {
        let document: PDFDocument?
    }

    private func load(into view: PDFView, context: Context) {
        let target = url
        context.coordinator.loadedURL = target
        context.coordinator.task?.cancel()
        context.coordinator.task = Task { @MainActor in
            let loaded = await Task.detached { LoadedDocument(document: PDFDocument(url: target)) }.value
            guard !Task.isCancelled, context.coordinator.loadedURL == target else { return }
            view.document = loaded.document
        }
    }
}

// MARK: - Audio / video

struct MediaPreview: NSViewRepresentable {

    let url: URL

    final class Coordinator {
        var loadedURL: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        context.coordinator.loadedURL = url
        view.player = AVPlayer(url: url)
        return view
    }

    /// Swaps the player when the selection moves to another file. Without this the view
    /// kept playing the first file it was ever given.
    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        nsView.player?.pause()
        nsView.player = AVPlayer(url: url)
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

// MARK: - Text

/// Shows the head of a text file; anything that is not valid UTF-8 is reported rather
/// than dumped as mojibake.
struct TextPreview: View {

    let url: URL

    @State private var text: String?
    @State private var note: String?

    private static let limit = 512 * 1_024

    var body: some View {
        Group {
            if let text {
                ScrollView {
                    Text(text)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            } else if let note {
                EmptyStateView("Can't show this file", systemImage: "doc.questionmark", description: note)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            // `Self.limit` is main-actor isolated (SwiftUI View), so capture it before
            // hopping to the detached task.
            let limit = Self.limit
            let loaded = await Task.detached { () -> (String?, String?) in
                let handle: FileHandle
                do {
                    handle = try FileHandle(forReadingFrom: url)
                } catch {
                    // macOS says why it will not hand the file over — keep that.
                    return (nil, FileReadFailure.reason(for: error))
                }
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: limit), !data.isEmpty else {
                    return (nil, "The file is empty.")
                }
                guard let decoded = String(data: data, encoding: .utf8) else {
                    return (nil, "This file is not UTF-8 text.")
                }
                let truncated = data.count >= limit ? "\n\n… preview truncated at 512 KB" : ""
                return (decoded + truncated, nil)
            }.value
            guard !Task.isCancelled else { return }
            text = loaded.0
            note = loaded.1
        }
    }
}

// MARK: - Quick Look fallback

/// Last resort for formats this app has no reader for. Quick Look is only used here —
/// never as the primary path — so a system-wide Quick Look failure degrades to this one
/// pane instead of the whole app.
struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = TopAlignedQLPreviewView(frame: .zero, style: .normal)
        view.autostarts = true
        view.previewItem = url as QLPreviewItem
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        guard (nsView.previewItem as? URL) != url else { return }
        nsView.previewItem = url as QLPreviewItem
    }

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: ()) {
        // Only the pinning timer is stopped here. Touching `previewItem` or calling
        // `close()` moves Quick Look's own state out of "activated", and its teardown
        // then asserts (`-[QLPreviewView deactivate]`) and takes the app down with
        // it — which is exactly what happened when the detail pane was rebuilt.
        (nsView as? TopAlignedQLPreviewView)?.stopPinning()
    }
}

/// Quick Look centres small previews (like a folder/disk-image file list) inside its
/// layer tree, and re-centres them asynchronously after layout. Re-pinning container-sized
/// child layers to the top-left keeps list previews flush with the pane instead of floating.
final class TopAlignedQLPreviewView: QLPreviewView {

    private var pinTimer: Timer?

    override init(frame: NSRect, style: QLPreviewViewStyle) {
        super.init(frame: frame, style: style)
        startPinning()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        startPinning()
    }

    deinit { stopPinning() }

    func stopPinning() {
        pinTimer?.invalidate()
        pinTimer = nil
    }

    private func startPinning() {
        pinTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.window != nil, let root = self.layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.pinLayers(root)
            CATransaction.commit()
        }
    }

    private func pinLayers(_ l: CALayer) {
        let b = l.bounds
        guard b.width > 50, b.height > 50 else { return }
        for s in l.sublayers ?? [] where !s.isHidden {
            let fillsWidth = abs(s.frame.width - b.width) < 2
            let fillsHeight = abs(s.frame.height - b.height) < 2
            if fillsWidth && fillsHeight {
                pinLayers(s)
            } else if s.frame.width >= 80, s.frame.height >= 40, !(s is CATextLayer) {
                s.position = CGPoint(
                    x: 12 + s.bounds.width / 2,
                    y: b.maxY - 12 - s.bounds.height / 2
                )
            }
        }
    }
}

// MARK: - Image loading

/// Thread-safe cache of decoded previews, keyed by file and decode size.
///
/// Without it every click through a list of photos re-ran the ImageIO decode from
/// scratch, which is what made switching between formats feel laggy.
final class ImageCache: @unchecked Sendable {

    static let shared = ImageCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 48
        // Roughly 400 MB of decoded pixels; large enough for a screenful of previews,
        // small enough never to be the reason a machine swaps.
        cache.totalCostLimit = 400 * 1_024 * 1_024
    }

    private func key(_ url: URL, _ maxPixel: Int) -> NSString {
        "\(url.path)#\(maxPixel)" as NSString
    }

    func image(for url: URL, maxPixel: Int) -> NSImage? {
        cache.object(forKey: key(url, maxPixel))
    }

    func insert(_ image: NSImage, for url: URL, maxPixel: Int) {
        let pixels = image.size.width * image.size.height
        cache.setObject(image, forKey: key(url, maxPixel), cost: Int(pixels * 4))
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

/// Why a file could not be read.
///
/// macOS words a refusal to open a file as a refusal to *save* it, which reads as
/// nonsense in a preview pane. A permission answer is shorter, and true.
enum FileReadFailure {

    static func reason(for error: Error) -> String {
        let ns = error as NSError
        let denied = (ns.domain == NSCocoaErrorDomain
            && (ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError))
            || (ns.domain == NSPOSIXErrorDomain
                && (ns.code == Int(EPERM) || ns.code == Int(EACCES)))
        guard denied else { return ns.localizedDescription }
        return "macOS does not allow this app to read this file. A picture that came out of the photo library keeps a protection of its own, and no other app can open it."
    }
}

enum ImageLoader {

    /// Why a picture could not be shown.
    ///
    /// The two cases need different words. A file macOS refuses to hand over is not a
    /// broken picture: photos that came out of the photo library keep a protection of
    /// their own — Finder itself cannot copy them out of the trash — and no third-party
    /// app can open them. Telling the user their image is damaged sends them looking
    /// for the wrong problem.
    enum Failure: Equatable, Error {
        /// The file could not be opened at all.
        case cannotOpen(reason: String)
        /// The file opened, but its bytes are not a picture this system can decode.
        case cannotDecode

        var title: String {
            switch self {
            case .cannotOpen: return "Can't open this file"
            case .cannotDecode: return "Can't show this image"
            }
        }

        var detail: String {
            switch self {
            case .cannotOpen(let reason): return reason
            case .cannotDecode: return "The file could not be decoded as an image."
            }
        }
    }

    /// Loads a picture, and says why when it cannot.
    static func load(at url: URL, maxPixel: Int) -> Result<NSImage, Failure> {
        if let cached = ImageCache.shared.image(for: url, maxPixel: maxPixel) {
            return .success(cached)
        }
        // Opening the file is what macOS refuses for a protected picture, and it says
        // why — so the reason is worth keeping rather than replacing with "no image".
        do {
            let handle = try FileHandle(forReadingFrom: url)
            try handle.close()
        } catch {
            return .failure(.cannotOpen(reason: FileReadFailure.reason(for: error)))
        }
        guard let image = downsample(url: url, maxPixel: maxPixel)
                ?? plainDecode(url: url, maxPixel: maxPixel) else {
            return .failure(.cannotDecode)
        }
        ImageCache.shared.insert(image, for: url, maxPixel: maxPixel)
        return .success(image)
    }

    /// Loads a picture, and tries once more when the file could be read but not
    /// decoded.
    ///
    /// A file that was still being written when it was trashed cannot be decoded for a
    /// moment — the picture is half a PNG — and it decodes perfectly once the writer is
    /// done. One short retry catches that, instead of leaving the user with a picture
    /// that claims to be broken.
    static func loadWithRetry(at url: URL, maxPixel: Int) async -> Result<NSImage, Failure> {
        let first = await Task.detached { load(at: url, maxPixel: maxPixel) }.value
        guard case .failure(.cannotDecode) = first else { return first }
        try? await Task.sleep(nanoseconds: 400_000_000)
        return await Task.detached { load(at: url, maxPixel: maxPixel) }.value
    }

    static func thumbnail(at url: URL, maxPixel: Int) -> NSImage? {
        if let cached = ImageCache.shared.image(for: url, maxPixel: maxPixel) { return cached }
        guard case .success(let image) = load(at: url, maxPixel: maxPixel) else { return nil }
        return image
    }

    /// Decodes the whole picture when the thumbnailer refuses it.
    ///
    /// Only for pictures small enough to hold in memory: a 60 MP photo would be
    /// 240 MB, which is exactly what the thumbnail path exists to avoid.
    private static func plainDecode(url: URL, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width * height <= 16_000_000,
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let longest = max(width, height)
        guard longest > maxPixel else {
            return NSImage(cgImage: decoded, size: NSSize(width: width, height: height))
        }
        let scale = Double(maxPixel) / Double(longest)
        let scaledWidth = Int(Double(width) * scale)
        let scaledHeight = Int(Double(height) * scale)
        guard let context = CGContext(
            data: nil,
            width: scaledWidth,
            height: scaledHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: scaledWidth, height: scaledHeight))
        guard let scaled = context.makeImage() else { return nil }
        return NSImage(cgImage: scaled, size: NSSize(width: scaled.width, height: scaled.height))
    }

    /// Decodes an image down to `maxPixel`. Application icons are ordinary
    /// image files inside the bundle, so they are read the same way.
    static func downsample(url: URL, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
