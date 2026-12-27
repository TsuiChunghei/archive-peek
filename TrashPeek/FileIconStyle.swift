import SwiftUI
import AppKit
import TrashCore

/// A stable colour + symbol for a trashed item.
///
/// Every row used to fall back to the same grey document glyph, so a list of `.pyi`,
/// `.dylib` and `.zip` files was impossible to scan. Folders and the main media kinds get
/// a fixed colour; the remaining suffixes get one derived from the suffix itself, so the
/// same extension always looks the same and different extensions read differently.
enum FileIconStyle {

    struct Style {
        let symbol: String
        let color: Color
    }

    /// Fixed colour per broad kind — used for the row icons and the file icons.
    static func kindColor(_ kind: TrashItemKind) -> Color {
        switch kind {
        case .folder: return .blue
        case .application: return .indigo
        case .image: return .green
        case .pdf: return .red
        case .video: return .purple
        case .audio: return .pink
        case .archive: return .orange
        case .text: return .teal
        case .other: return .gray
        }
    }

    /// The glyph and the colour of an item.
    ///
    /// The kind decides, not the file system: an application is a directory too, but
    /// it is not a folder, and a plain folder is not an application.
    static func style(kind: TrashItemKind, suffix: String) -> Style {
        switch kind {
        case .application:
            // The bundle's own icon replaces this glyph in the row (see
            // `ItemIconView`) — it is the only thing that tells two apps apart.
            return Style(symbol: "app", color: kindColor(.application))
        case .folder:
            return Style(symbol: "folder.fill", color: kindColor(.folder))
        case .image:
            return Style(symbol: "photo.fill", color: kindColor(.image))
        case .pdf:
            return Style(symbol: "doc.richtext.fill", color: kindColor(.pdf))
        case .video:
            return Style(symbol: "film.fill", color: kindColor(.video))
        case .audio:
            return Style(symbol: "music.note", color: kindColor(.audio))
        case .archive:
            return Style(symbol: "archivebox.fill", color: kindColor(.archive))
        case .text, .other:
            // Code-like suffixes get a code glyph; everything else keeps a document
            // glyph but takes its colour from the suffix.
            let symbol = codeExtensions.contains(suffix)
                ? "chevron.left.forwardslash.chevron.right"
                : (kind == .text ? "doc.text.fill" : "doc.fill")
            return Style(symbol: symbol, color: paletteColor(for: suffix))
        }
    }

    static func style(for item: TrashItem) -> Style {
        style(kind: item.kind, suffix: item.extensionLabel)
    }

    /// Suffixes whose contents are source/config text rather than a document.
    private static let codeExtensions: Set<String> = [
        "py", "pyi", "js", "jsx", "ts", "tsx", "swift", "c", "h", "cpp", "cc",
        "hpp", "go", "rs", "rb", "sh", "bash", "zsh", "json", "xml", "html",
        "css", "toml", "yml", "yaml", "plist", "ini", "cfg", "sql", "md",
    ]

    /// Blue is reserved for folders, so it is not in this palette. Similar hues are
    /// spaced apart so neighbouring suffixes do not land on near-identical colours.
    private static let palette: [Color] = [
        .green, .orange, .purple, .pink, .teal, .brown, .mint, .indigo, .yellow, .cyan,
    ]

    /// Hand-picked for the suffixes this tool most often meets; the hash covers the rest.
    private static let suffixColors: [String: Color] = [
        "pyi": .purple, "py": .teal, "dylib": .brown, "so": .pink,
        "txt": .green, "md": .mint, "json": .orange, "log": .gray,
    ]

    private static func paletteColor(for suffix: String) -> Color {
        guard !suffix.isEmpty else { return .gray }
        if let fixed = suffixColors[suffix] { return fixed }
        let hash = suffix.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7FFF_FFFF }
        return palette[hash % palette.count]
    }
}

// MARK: - Application bundles

/// An application bundle: its icon and what its `Info.plist` says about it.
///
/// Both are read straight off disk, so they can be loaded off the main thread. The
/// system would answer the same questions through LaunchServices, but
/// `NSWorkspace.icon(forFile:)` is a main-thread call and the first one for a
/// bundle costs about 50 ms.
enum ApplicationBundle {

    /// What a bundle says about itself. This is the only place its identity lives.
    struct Info: Sendable {
        var identifier: String?
        var name: String?
        var version: String?
        var build: String?
        var minimumSystem: String?
        var executable: String?

        /// Reads the bundle's metadata.
        static func read(at bundleURL: URL) -> Info {
            let plist = propertyList(at: bundleURL)
            return Info(
                identifier: plist?["CFBundleIdentifier"] as? String,
                name: plist?["CFBundleName"] as? String,
                version: plist?["CFBundleShortVersionString"] as? String,
                build: plist?["CFBundleVersion"] as? String,
                minimumSystem: plist?["LSMinimumSystemVersion"] as? String,
                executable: plist?["CFBundleExecutable"] as? String
            )
        }
    }

    /// The bundle's own icon, decoded to fit `maxPixel`.
    static func icon(at bundleURL: URL, maxPixel: Int) -> NSImage? {
        if let cached = ImageCache.shared.image(for: bundleURL, maxPixel: maxPixel) { return cached }
        guard let image = loadIcon(at: bundleURL, maxPixel: maxPixel) else { return nil }
        ImageCache.shared.insert(image, for: bundleURL, maxPixel: maxPixel)
        return image
    }

    private static func loadIcon(at bundleURL: URL, maxPixel: Int) -> NSImage? {
        let resources = bundleURL.appendingPathComponent("Contents/Resources")
        for name in iconNames(at: bundleURL) {
            for candidate in candidates(named: name, in: resources) {
                guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
                if let image = ImageLoader.downsample(url: candidate, maxPixel: maxPixel) { return image }
            }
        }
        return nil
    }

    /// The icon names the bundle gives: `CFBundleIconFile` is the file itself
    /// (`AppIcon`), `CFBundleIconName` the name inside it.
    private static func iconNames(at bundleURL: URL) -> [String] {
        let plist = propertyList(at: bundleURL)
        var names: [String] = []
        if let file = plist?["CFBundleIconFile"] as? String { names.append(file) }
        if let name = plist?["CFBundleIconName"] as? String { names.append(name) }
        return names
    }

    private static func candidates(named name: String, in resources: URL) -> [URL] {
        var urls = [resources.appendingPathComponent(name)]
        if (name as NSString).pathExtension.isEmpty {
            urls.append(resources.appendingPathComponent(name + ".icns"))
        }
        return urls
    }

    private static func propertyList(at bundleURL: URL) -> [String: Any]? {
        let url = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) as? [String: Any]
    }
}

/// The icon of an item.
///
/// An application shows its own icon — in a list of apps it is the only thing that
/// tells them apart — while everything else keeps the colour-coded glyph.
struct ItemIconView: View {

    let kind: TrashItemKind
    let url: URL
    var suffix: String = ""
    var size: CGFloat = 18

    @State private var applicationIcon: NSImage?

    var body: some View {
        Group {
            if let applicationIcon {
                Image(nsImage: applicationIcon)
                    .resizable()
                    .scaledToFit()
            } else {
                // A bundle without an icon file of its own — an app built without
                // one — falls back to the glyph, drawn at the size of the other
                // rows so the cell does not look empty.
                let style = FileIconStyle.style(kind: kind, suffix: suffix)
                Image(systemName: style.symbol)
                    .font(.system(size: max(size * 0.53, 11)))
                    .foregroundStyle(style.color)
                    .frame(width: size, height: size)
                    .background(
                        RoundedRectangle(cornerRadius: size * 0.15)
                            .fill(style.color.opacity(0.14))
                    )
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            applicationIcon = await loadIcon()
        }
    }

    private func loadIcon() async -> NSImage? {
        guard kind == .application else { return nil }
        let target = url
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let pixels = max(Int(size * scale), 32)
        return await Task.detached { ApplicationBundle.icon(at: target, maxPixel: pixels) }.value
    }
}
