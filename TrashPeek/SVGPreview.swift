import SwiftUI
import AppKit
import WebKit

/// Renders SVG files.
///
/// macOS ships no ImageIO decoder for SVG — `CGImageSourceCreateThumbnailAtIndex`
/// returns `nil` for it — which is why SVG files used to land on the "can't show this
/// image" placeholder. WebKit is the only SVG renderer available without a third-party
/// dependency, so the file is handed to a `WKWebView` and allowed to scale itself.
///
/// Zoom comes free from `WKWebView.allowsMagnification`; the document is written to fit,
/// so magnification 1.0 shows the whole drawing.
struct SVGPreview: NSViewRepresentable {

    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(Self.fitScript)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsMagnification = true
        view.magnification = 1.0
        load(into: view)
        return view
    }

    /// Standalone SVGs open at their intrinsic pixel size in WKWebView, so a small icon
    /// sits in the corner and a large drawing overflows. Forcing the root SVG to the
    /// viewport with `meet` makes magnification 1.0 mean "whole drawing visible", the
    /// same behaviour as the bitmap preview.
    private static var fitScript: WKUserScript {
        let source = """
        (function () {
          function fitSVG() {
            var root = document.documentElement;
            if (!root || root.tagName.toLowerCase() !== 'svg') return;
            root.style.setProperty('width', '100vw', 'important');
            root.style.setProperty('height', '100vh', 'important');
            root.style.setProperty('max-width', '100vw', 'important');
            root.style.setProperty('max-height', '100vh', 'important');
            root.setAttribute('preserveAspectRatio', 'xMidYMid meet');
            root.style.display = 'block';
            document.documentElement.style.margin = '0';
            document.documentElement.style.padding = '0';
            document.documentElement.style.background = 'transparent';
            if (document.body) {
              document.body.style.margin = '0';
              document.body.style.padding = '0';
              document.body.style.background = 'transparent';
            }
          }
          fitSVG();
          document.addEventListener('DOMContentLoaded', fitSVG);
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        guard nsView.url != url else { return }
        load(into: nsView)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.stopLoading()
    }

    private func load(into view: WKWebView) {
        // Read access is granted to the containing folder: SVG files routinely reference
        // sibling assets (images, stylesheets, fonts) with relative paths.
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
}

/// Decides whether a file should go to the WebKit renderer rather than ImageIO.
enum SVGDetector {

    /// Extension-based on purpose: this runs while a view body is being evaluated, so it
    /// must not touch the file's contents on the main thread. Files whose SVG nature is
    /// only discoverable from their bytes still fall through to the ImageIO attempt.
    static func isSVG(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "svg": return true
        default: return false
        }
    }
}
