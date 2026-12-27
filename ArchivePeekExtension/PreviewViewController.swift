import Cocoa
import QuickLookUI
import UniformTypeIdentifiers
import ImageIO
import PDFKit
import ArchiveCore

/// The Quick Look extension's entry point.
///
/// Two things matter here and both are easy to get wrong:
///
/// 1. **The work happens off the main actor.** Parsing a large archive on the main thread
///    freezes the preview panel, and the watchdog kills the extension instead of waiting.
///    `ArchiveInspector` is synchronous by design, so `Task.detached` is what moves it off.
/// 2. **The completion handler is always called with `nil`.** Passing an error makes Quick
///    Look throw away our view and show its own generic failure. We render the failure
///    ourselves so the message can be specific ("encrypted" vs "damaged" vs "too large").
@MainActor
final class PreviewViewController: NSViewController, @preconcurrency QLPreviewingController {

    private struct Outcome: Sendable {
        let snapshot: ArchiveSnapshot?
        let title: String?
        let detail: String?
    }

    /// Wraps the completion handler so it can cross the actor boundary. Function types are
    /// not `Sendable`, so passing it straight into `Task.detached` would not compile.
    private final class Completion: @unchecked Sendable {
        private let handler: (Error?) -> Void
        init(_ handler: @escaping (Error?) -> Void) { self.handler = handler }
        func finish() { handler(nil) }
    }

    private var snapshot: ArchiveSnapshot?
    private var failure: (title: String, detail: String)?

    private var headerField: NSTextField!
    private var statusField: NSTextField!
    private var spinner: NSProgressIndicator!

    /// The archive being previewed.
    private var treeView: ArchiveTreeView!
    /// The pane under the tree: what is inside the file that was picked.
    private var memberPane: MemberPaneView!

    /// How deep the nested archives go. Three levels is plenty to see what an archive
    /// holds; deeper than that is a curiosity, not a workflow.
    private static let maximumDepth = 3

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 440))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = NSSize(width: 620, height: 440)
        buildUI()
        refresh()
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        snapshot = nil
        failure = nil
        refresh()

        let completion = Completion(handler)

        Task.detached(priority: .userInitiated) { [completion] in
            let outcome: Outcome
            do {
                let snapshot = try ArchiveInspector().inspect(fileAt: url)
                outcome = Outcome(snapshot: snapshot, title: nil, detail: nil)
            } catch {
                let typed = error as? ArchiveInspectionError
                outcome = Outcome(
                    snapshot: nil,
                    title: typed?.shortTitle ?? "Cannot preview",
                    detail: error.localizedDescription
                )
            }

            await MainActor.run {
                self.snapshot = outcome.snapshot
                if let title = outcome.title {
                    self.failure = (title, outcome.detail ?? "")
                }
                self.refresh()
                completion.finish()
            }
        }
    }

    // MARK: - UI

    private func buildUI() {
        treeView = ArchiveTreeView()
        treeView.onSelectFile = { [weak self] path in
            self?.previewMember(at: path)
        }

        memberPane = MemberPaneView()

        headerField = NSTextField(labelWithString: "")
        headerField.font = .systemFont(ofSize: 13, weight: .semibold)
        headerField.lineBreakMode = .byTruncatingMiddle
        headerField.translatesAutoresizingMaskIntoConstraints = false

        statusField = NSTextField(wrappingLabelWithString: "")
        statusField.font = .systemFont(ofSize: 12)
        statusField.textColor = .secondaryLabelColor
        statusField.translatesAutoresizingMaskIntoConstraints = false

        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        for subview in [headerField!, treeView!, memberPane!, statusField!, spinner!] {
            view.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            headerField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            headerField.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),

            treeView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            treeView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            treeView.topAnchor.constraint(equalTo: headerField.bottomAnchor, constant: 8),
            treeView.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),

            memberPane.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            memberPane.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            memberPane.topAnchor.constraint(equalTo: treeView.bottomAnchor, constant: 8),
            memberPane.heightAnchor.constraint(equalToConstant: 200),

            statusField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statusField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            statusField.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            statusField.topAnchor.constraint(greaterThanOrEqualTo: memberPane.bottomAnchor, constant: 8),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    private func refresh() {
        guard isViewLoaded else { return }

        if let snapshot {
            spinner.stopAnimation(nil)
            headerField.stringValue = Self.header(for: snapshot)
            statusField.stringValue = Self.footer(for: snapshot)
            treeView.show(snapshot: snapshot)
            memberPane.showMessage(
                "Select a file to see what is inside it.",
                title: nil
            )
            return
        }

        treeView.show(snapshot: nil)
        memberPane.showMessage("", title: nil)

        if let failure {
            spinner.stopAnimation(nil)
            headerField.stringValue = failure.title
            statusField.stringValue = failure.detail
            return
        }

        spinner.startAnimation(nil)
        headerField.stringValue = "Reading archive…"
        statusField.stringValue = ""
    }

    private static func header(for snapshot: ArchiveSnapshot) -> String {
        "\(snapshot.url.lastPathComponent) — \(snapshot.format.displayName) · \(snapshot.subtitle)"
    }

    private static func footer(for snapshot: ArchiveSnapshot) -> String {
        var parts = ["\(ArchiveFormatting.byteCount(snapshot.fileSize)) on disk"]
        if let ratio = snapshot.compressionRatio {
            parts.append(String(format: "%.2fx", ratio))
        }
        parts.append(contentsOf: snapshot.notes)
        return parts.joined(separator: " · ")
    }

    // MARK: - Previewing a member

    /// Reads the file that was picked and shows what is inside it.
    ///
    /// A file that is itself an archive gets a tree of its own, and picking a file in
    /// *that* tree opens it in turn — so an archive inside an archive inside an archive
    /// can be opened without leaving the preview.
    private func previewMember(at path: String, depth: Int = 0) {
        guard let source = currentSource() else { return }
        let name = (path as NSString).lastPathComponent

        memberPane.showMessage("Reading \(name)…", title: nil)

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<MemberContent, Error> in
                do {
                    let data = try source.readMember(at: path)
                    let kind = ArchiveMemberClassifier.kind(forFileNamed: name, data: data)
                    return .success(MemberContent(name: name, kind: kind, data: data))
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled else { return }

            switch result {
            case .success(let content):
                show(content: content, source: source, depth: depth)
            case .failure(let error):
                let typed = error as? ArchiveInspectionError
                memberPane.showMessage(
                    error.localizedDescription,
                    title: typed?.shortTitle ?? "Cannot open this file"
                )
            }
        }
    }

    /// Puts a member on screen, depending on what it turned out to be.
    private func show(content: MemberContent, source: MemberSource, depth: Int) {
        switch content.kind {
        case .text:
            memberPane.showText(
                MemberContent.decodeText(content.data),
                title: "\(content.name) · \(ArchiveFormatting.byteCount(UInt64(content.data.count)))"
            )
        case .image:
            if let image = MemberContent.decodeImage(content.data) {
                memberPane.showImage(
                    image,
                    title: "\(content.name) · \(ArchiveFormatting.byteCount(UInt64(content.data.count)))"
                )
            } else {
                memberPane.showMessage(
                    "This image cannot be decoded.",
                    title: content.name
                )
            }
        case .pdf:
            memberPane.showPDF(
                content.data,
                title: "\(content.name) · \(ArchiveFormatting.byteCount(UInt64(content.data.count)))"
            )
        case .archive:
            showNestedArchive(content: content, source: source, depth: depth)
        case .binary:
            memberPane.showMessage(
                "\(ArchiveFormatting.byteCount(UInt64(content.data.count))) of data that cannot be shown here.",
                title: content.name
            )
        }
    }

    /// An archive inside an archive: it gets a tree of its own in the pane.
    private func showNestedArchive(content: MemberContent, source: MemberSource, depth: Int) {
        guard depth < Self.maximumDepth else {
            memberPane.showMessage(
                "This archive is nested too deeply to open any further.",
                title: content.name
            )
            return
        }

        let format = ArchiveFormatDetector().detect(data: content.data)
        guard format.isSupported else {
            memberPane.showMessage("This archive cannot be read.", title: content.name)
            return
        }

        let data = content.data
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<ArchiveSnapshot, Error> in
                do {
                    let snapshot = try ArchiveInspector().inspect(
                        data: data,
                        format: format,
                        fileName: content.name
                    )
                    return .success(snapshot)
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled else { return }

            switch result {
            case .success(let snapshot):
                let tree = ArchiveTreeView()
                tree.onSelectFile = { [weak self] path in
                    self?.previewNestedMember(at: path, in: data, format: format, depth: depth + 1)
                }
                tree.show(snapshot: snapshot)
                memberPane.showTree(
                    tree,
                    title: "\(content.name) · \(snapshot.format.displayName) · \(snapshot.subtitle)"
                )
            case .failure(let error):
                let typed = error as? ArchiveInspectionError
                memberPane.showMessage(
                    error.localizedDescription,
                    title: typed?.shortTitle ?? "Cannot open this archive"
                )
            }
        }
    }

    /// Opens a file that lives inside a nested archive.
    private func previewNestedMember(at path: String, in data: Data, format: ArchiveFormat, depth: Int) {
        let name = (path as NSString).lastPathComponent
        memberPane.showMessage("Reading \(name)…", title: nil)

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<MemberContent, Error> in
                do {
                    let payload = try ArchiveMemberReader().readMember(at: path, in: data, format: format)
                    let kind = ArchiveMemberClassifier.kind(forFileNamed: name, data: payload)
                    return .success(MemberContent(name: name, kind: kind, data: payload))
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled else { return }

            switch result {
            case .success(let content):
                show(content: content, source: .memory(data: data, format: format), depth: depth)
            case .failure(let error):
                let typed = error as? ArchiveInspectionError
                memberPane.showMessage(
                    error.localizedDescription,
                    title: typed?.shortTitle ?? "Cannot open this file"
                )
            }
        }
    }

    /// Where the members of the tree on screen come from.
    private func currentSource() -> MemberSource? {
        guard let snapshot else { return nil }
        return .file(snapshot.url)
    }
}

// MARK: - Members

/// One file inside an archive, and what it turned out to be.
private struct MemberContent {
    let name: String
    let kind: ArchiveMemberKind
    let data: Data

    /// The head of a text file; anything that is not UTF-8 is reported rather than
    /// shown as mojibake.
    static func decodeText(_ data: Data) -> String {
        let limit = 512 * 1_024
        let head = data.prefix(limit)
        guard let text = String(data: head, encoding: .utf8) else {
            return "This file is not UTF-8 text."
        }
        return data.count >= limit ? text + "\n\n… preview truncated at 512 KB" : text
    }

    /// Decodes an image without rasterising it at full size.
    static func decodeImage(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_048,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

/// Where the members of a level come from: the file on disk, or an archive that was
/// already read into memory.
private enum MemberSource: Sendable {
    case file(URL)
    case memory(data: Data, format: ArchiveFormat)

    /// Reads one member out of this source.
    func readMember(at path: String) throws -> Data {
        switch self {
        case .file(let url):
            return try ArchiveMemberReader().readMember(at: path, in: url)
        case .memory(let data, let format):
            return try ArchiveMemberReader().readMember(at: path, in: data, format: format)
        }
    }
}

// MARK: - Archive tree

/// One level of an archive: the list of what it contains.
///
/// The same view serves the archive being previewed and the archives inside it, so a
/// nested archive looks exactly like the outer one.
final class ArchiveTreeView: NSView {

    /// Called when a file is picked. The path is relative to this level's archive.
    var onSelectFile: ((String) -> Void)?

    private let outlineView = NSOutlineView()
    private var snapshot: ArchiveSnapshot?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildTable()
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(snapshot: ArchiveSnapshot?) {
        self.snapshot = snapshot
        outlineView.reloadData()
        guard let snapshot else { return }
        // Open the top level so the user sees directories immediately, but not the
        // whole tree: expanding everything in a 5,000-entry archive is slow.
        for child in snapshot.root.children {
            outlineView.expandItem(child)
        }
    }

    private func buildTable() {
        outlineView.rowHeight = 22
        outlineView.usesAlternatingRowBackgroundColors = true
        outlineView.allowsMultipleSelection = false
        outlineView.dataSource = self
        outlineView.delegate = self

        let columns: [(id: String, title: String, width: CGFloat)] = [
            ("name", "Name", 320),
            ("size", "Size", 90),
            ("kind", "Kind", 110),
            ("modified", "Modified", 150),
        ]
        for column in columns {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.resizingMask = column.id == "name" ? .autoresizingMask : []
            outlineView.addTableColumn(tableColumn)
        }
        outlineView.outlineTableColumn = outlineView.tableColumns[0]

        let scrollView = NSScrollView()
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

// MARK: - Archive tree data

extension ArchiveTreeView: NSOutlineViewDataSource, NSOutlineViewDelegate {

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let snapshot else { return 0 }
        return node(for: item, in: snapshot).children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let snapshot else { return ArchiveNode(rootNamed: "") }
        return node(for: item, in: snapshot).children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? ArchiveNode else { return false }
        return !node.children.isEmpty
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        viewFor tableColumn: NSTableColumn?,
        item: Any
    ) -> NSView? {
        guard let node = item as? ArchiveNode, let snapshot else { return nil }
        let identifier = tableColumn?.identifier.rawValue ?? "name"

        let cellIdentifier = NSUserInterfaceItemIdentifier("ArchiveCell")
        let cell = (outlineView.makeView(withIdentifier: cellIdentifier, owner: self)
                    as? NSTableCellView) ?? makeCell(identifier: cellIdentifier)

        cell.textField?.stringValue = Self.text(for: node, column: identifier, snapshot: snapshot)
        if identifier == "name" {
            cell.imageView?.image = NSWorkspace.shared.icon(for: Self.contentType(for: node))
        }
        return cell
    }

    /// A file was picked: the pane underneath shows what is inside it.
    func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = outlineView.selectedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? ArchiveNode,
              !node.isDirectory else { return }
        onSelectFile?(node.path)
    }

    private func makeCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier

        let imageView = NSImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyDown

        let textField = NSTextField(labelWithString: "")
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.lineBreakMode = .byTruncatingTail

        cell.addSubview(imageView)
        cell.addSubview(textField)
        cell.imageView = imageView
        cell.textField = textField

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 16),
            imageView.heightAnchor.constraint(equalToConstant: 16),
            textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 4),
            textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func node(for item: Any?, in snapshot: ArchiveSnapshot) -> ArchiveNode {
        (item as? ArchiveNode) ?? snapshot.root
    }

    private static func text(for node: ArchiveNode, column: String, snapshot: ArchiveSnapshot) -> String {
        switch column {
        case "size":
            return node.isDirectory
                ? ArchiveFormatting.byteCount(node.cumulativeSize)
                : ArchiveFormatting.byteCount(node.entry?.size)
        case "kind":
            if node.isDirectory { return "Folder" }
            if node.entry?.kind == .symlink { return "Symlink" }
            return (node.name as NSString).pathExtension.uppercased().isEmpty
                ? "File"
                : ((node.name as NSString).pathExtension.uppercased() + " file")
        case "modified":
            return ArchiveFormatting.date(node.entry?.modificationDate)
        default:
            return node.isDirectory ? "\(node.name)  (\(node.fileCount))" : node.name
        }
    }

    private static func contentType(for node: ArchiveNode) -> UTType {
        if node.isDirectory { return .folder }
        let ext = (node.name as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return .data }
        return type
    }
}

// MARK: - Member pane

/// The pane under the tree: what is inside the file that was picked.
///
/// It shows the head of a text file, a picture, a PDF, or — when the file is an archive
/// of its own — the tree of what that archive contains.
final class MemberPaneView: NSView {

    private let titleField = NSTextField(labelWithString: "")
    private let contentView = NSView()
    private var currentContent: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showMessage(_ message: String, title: String?) {
        titleField.stringValue = title ?? ""
        replaceContent(with: Self.makeMessage(message))
    }

    func showText(_ text: String, title: String) {
        titleField.stringValue = title
        replaceContent(with: Self.makeText(text))
    }

    func showImage(_ image: NSImage, title: String) {
        titleField.stringValue = title
        replaceContent(with: Self.makeImage(image))
    }

    func showPDF(_ data: Data, title: String) {
        titleField.stringValue = title
        replaceContent(with: Self.makePDF(data))
    }

    /// A nested archive: its own tree, shown in the same pane.
    func showTree(_ tree: ArchiveTreeView, title: String) {
        titleField.stringValue = title
        replaceContent(with: tree)
    }

    private func buildUI() {
        titleField.font = .systemFont(ofSize: 11, weight: .semibold)
        titleField.textColor = .secondaryLabelColor
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.translatesAutoresizingMaskIntoConstraints = false

        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleField)
        addSubview(contentView)

        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            titleField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            titleField.topAnchor.constraint(equalTo: topAnchor),

            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 4),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// Swaps what the pane shows.
    private func replaceContent(with view: NSView) {
        currentContent?.removeFromSuperview()
        currentContent = view
        view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            view.topAnchor.constraint(equalTo: contentView.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    private static func makeMessage(_ message: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        return label
    }

    private static func makeText(_ text: String) -> NSView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.string = text
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 4, height: 6)
        scrollView.documentView = textView
        return scrollView
    }

    private static func makeImage(_ image: NSImage) -> NSView {
        let imageView = NSImageView()
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        return imageView
    }

    private static func makePDF(_ data: Data) -> NSView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.document = PDFDocument(data: data)
        return pdfView
    }
}

