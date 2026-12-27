import Foundation
import UniformTypeIdentifiers

/// How a member inside an archive can be shown.
public enum ArchiveMemberKind: Sendable, Equatable {
    /// Text: shown as monospaced text.
    case text
    /// An image: shown as a picture.
    case image
    /// A PDF: shown with PDFKit.
    case pdf
    /// Another archive: shown as its own tree, and its members can be opened too.
    case archive
    /// Anything else: only its size and type are known.
    case binary
}

/// Decides how a member inside an archive should be previewed.
public enum ArchiveMemberClassifier {

    /// The kind of a member, from its name and — more importantly — from its bytes.
    ///
    /// The bytes win: an archive inside an archive is recognised by its magic number
    /// even when its name says otherwise, which is what makes the nested preview work.
    public static func kind(forFileNamed name: String, data: Data) -> ArchiveMemberKind {
        if ArchiveFormatDetector().detect(data: data).isSupported {
            return .archive
        }

        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            // SVG is an image by its type, but nothing here can draw it; its source is
            // readable, so it is shown as text.
            if type.conforms(to: .svg) { return .text }
            if type.conforms(to: .pdf) { return .pdf }
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .text) { return .text }
        }

        return looksLikeText(data) ? .text : .binary
    }

    /// Whether the bytes read as text.
    ///
    /// The head is enough to tell: a NUL byte means binary, and so does a sequence
    /// that is not valid UTF-8.
    public static func looksLikeText(_ data: Data) -> Bool {
        let head = data.prefix(4096)
        guard !head.isEmpty else { return true }
        let text = String(decoding: head, as: UTF8.self)
        return !text.contains("\0")
    }
}
