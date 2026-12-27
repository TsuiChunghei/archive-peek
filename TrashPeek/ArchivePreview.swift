import SwiftUI
import AppKit
import ImageIO
import PDFKit
import ArchiveCore

/// Where an archive's contents come from: a file on disk, or an archive that was
/// already read into memory — an archive inside an archive.
enum ArchiveMemberSource: Sendable {
    case file(URL)
    case memory(data: Data, format: ArchiveFormat, name: String)

    /// Reads one file out of the archive.
    func readMember(at path: String) throws -> Data {
        switch self {
        case .file(let url):
            return try ArchiveMemberReader().readMember(at: path, in: url)
        case .memory(let data, let format, _):
            return try ArchiveMemberReader().readMember(at: path, in: data, format: format)
        }
    }

    /// Lists what the archive holds.
    func list() throws -> ArchiveSnapshot {
        switch self {
        case .file(let url):
            return try ArchiveInspector().inspect(fileAt: url)
        case .memory(let data, let format, let name):
            return try ArchiveInspector().inspect(data: data, format: format, fileName: name)
        }
    }
}

/// Archive contents, listed with the same parser the Quick Look extension uses.
///
/// This is the reason the app beats Finder's preview here: zip / tar / gz / bz2 / xz / 7z
/// listings come from `ArchiveCore` reading the container's metadata, with no Quick Look
/// involvement at all.
///
/// Picking a file shows what is inside it — the head of a text file, a picture, a PDF, or
/// the tree of an archive that is inside this one.
struct ArchivePreview: View {

    let url: URL

    var body: some View {
        ArchiveLevelView(source: .file(url), title: nil)
    }
}

/// One level of an archive: the list of what it holds, and the picked file underneath.
struct ArchiveLevelView: View {

    let source: ArchiveMemberSource
    /// A line above the list, e.g. the name of a nested archive.
    let title: String?

    @State private var snapshot: ArchiveSnapshot?
    @State private var rows: [ArchiveRow] = []
    @State private var failure: String?
    @State private var selectedPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider()

            if let failure {
                ContentUnavailableView(
                    "Can't read this archive",
                    systemImage: "archivebox.badge.questionmark",
                    description: Text(failure)
                )
            } else if rows.isEmpty, snapshot != nil {
                ContentUnavailableView("Empty archive", systemImage: "archivebox")
            } else {
                List(selection: $selectedPath) {
                    ForEach(rows) { row in
                        HStack(spacing: 6) {
                            Image(systemName: row.isDirectory ? "folder" : "doc")
                                .foregroundStyle(.secondary)
                            Text(row.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(row.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, CGFloat(row.depth) * 14)
                        .tag(row.id)
                    }
                }
            }

            if let selectedPath {
                Divider()
                ArchiveMemberPreview(source: source, path: selectedPath)
                    .frame(height: 240)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: taskID) {
            await load()
        }
    }

    private var taskID: String {
        switch source {
        case .file(let url): return url.path
        case .memory(_, _, let name): return name
        }
    }

    @ViewBuilder
    private var header: some View {
        if let snapshot {
            HStack {
                Text(title ?? snapshot.format.displayName)
                    .font(.caption.bold())
                Text(snapshot.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        } else if let title {
            Text(title)
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    /// Lists the archive. The work happens off the main actor: parsing and flattening
    /// a 50 000-entry archive on the main thread showed up as a visible stall on every
    /// redraw.
    private func load() async {
        let source = source
        let result = await Task.detached { () -> Result<(ArchiveSnapshot, [ArchiveRow]), Error> in
            do {
                let snapshot = try source.list()
                return .success((snapshot, ArchiveRow.makeRows(for: snapshot)))
            } catch {
                return .failure(error)
            }
        }.value

        guard !Task.isCancelled else { return }

        switch result {
        case .success(let value):
            snapshot = value.0
            rows = value.1
        case .failure(let error):
            failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// One file inside an archive, shown as whatever it turns out to be.
///
/// A file that is itself an archive gets a list of its own, and a file inside *that*
/// can be opened in turn — so an archive inside an archive can be opened without
/// leaving the app.
struct ArchiveMemberPreview: View {

    let source: ArchiveMemberSource
    let path: String

    @State private var content: Content = .loading

    private enum Content {
        case loading
        case failed(String)
        case text(String)
        case image(NSImage)
        case pdf(Data)
        case archive(data: Data, format: ArchiveFormat, name: String)
        case binary(UInt64)
    }

    var body: some View {
        Group {
            switch content {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView(
                    "Can't show this file",
                    systemImage: "doc.questionmark",
                    description: Text(message)
                )
            case .text(let text):
                ScrollView {
                    Text(text)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            case .image(let image):
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .pdf(let data):
                PDFDataPreview(data: data)
            case .archive(let data, let format, let name):
                ArchiveLevelView(
                    source: .memory(data: data, format: format, name: name),
                    title: name
                )
            case .binary(let size):
                ContentUnavailableView(
                    "Nothing to show",
                    systemImage: "doc",
                    description: Text("\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) of data that cannot be shown here.")
                )
            }
        }
        .task(id: path) {
            await load()
        }
    }

    /// Reads the file and works out what it is.
    private func load() async {
        let source = source
        let path = path
        let name = (path as NSString).lastPathComponent

        let result = await Task.detached { () -> Result<Content, Error> in
            do {
                let data = try source.readMember(at: path)
                let kind = ArchiveMemberClassifier.kind(forFileNamed: name, data: data)
                switch kind {
                case .text:
                    return .success(.text(Self.decodeText(data)))
                case .image:
                    guard let image = Self.decodeImage(data) else {
                        return .success(.failed("This image cannot be decoded."))
                    }
                    return .success(.image(image))
                case .pdf:
                    return .success(.pdf(data))
                case .archive:
                    let format = ArchiveFormatDetector().detect(data: data)
                    guard format.isSupported else {
                        return .success(.failed("This archive cannot be read."))
                    }
                    return .success(.archive(data: data, format: format, name: name))
                case .binary:
                    return .success(.binary(UInt64(data.count)))
                }
            } catch {
                return .failure(error)
            }
        }.value

        guard !Task.isCancelled else { return }

        switch result {
        case .success(let value):
            content = value
        case .failure(let error):
            content = .failed(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }
    }

    /// The head of a text file; anything that is not UTF-8 is reported rather than
    /// shown as mojibake.
    ///
    /// `nonisolated` because it runs in the detached task that reads the member.
    nonisolated static func decodeText(_ data: Data) -> String {
        let limit = 512 * 1_024
        let head = data.prefix(limit)
        guard let text = String(data: head, encoding: .utf8) else {
            return "This file is not UTF-8 text."
        }
        return data.count >= limit ? text + "\n\n… preview truncated at 512 KB" : text
    }

    /// Decodes an image without rasterising it at full size.
    nonisolated static func decodeImage(_ data: Data) -> NSImage? {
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

/// A PDF shown straight from memory — the file inside the archive is never written to
/// disk.
struct PDFDataPreview: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(data: data)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document == nil {
            nsView.document = PDFDocument(data: data)
        }
    }
}

/// One flattened line of the archive tree.
struct ArchiveRow: Identifiable, Sendable {
    let id: String
    let name: String
    let depth: Int
    let isDirectory: Bool
    let detail: String

    /// Flattens the tree depth-first.
    ///
    /// `nonisolated` because it is called from the detached task that lists the archive.
    nonisolated static func makeRows(for snapshot: ArchiveSnapshot) -> [ArchiveRow] {
        var result: [ArchiveRow] = []
        func walk(_ node: ArchiveNode, depth: Int) {
            for child in node.children {
                result.append(
                    ArchiveRow(
                        id: child.path,
                        name: child.name,
                        depth: depth,
                        isDirectory: child.isDirectory,
                        detail: child.isDirectory
                            ? "\(child.fileCount) items · \(ArchiveFormatting.byteCount(child.cumulativeSize))"
                            : ArchiveFormatting.byteCount(child.entry?.size)
                    )
                )
                walk(child, depth: depth + 1)
            }
        }
        walk(snapshot.root, depth: 0)
        return result
    }
}
