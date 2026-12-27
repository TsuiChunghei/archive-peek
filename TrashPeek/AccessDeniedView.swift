import SwiftUI
import AppKit
import TrashCore

/// Shown when macOS refuses to let this process list a trash folder.
///
/// This is the expected state on a fresh install: `~/.Trash` is protected by TCC, and
/// no amount of sandbox tweaking changes that — the app needs Full Disk Access, granted
/// by hand, once.
struct AccessDeniedView: View {

    let location: TrashLocation
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.trianglebadge.exclamationmark")
                .font(.system(size: 44))
                .foregroundStyle(.orange)

            Text("TrashPeek needs Full Disk Access")
                .font(.title3.bold())

            Text("""
            macOS does not let any program list \(location.url.path) unless it is \
            explicitly allowed. Grant access once and the trash becomes readable.
            """)
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 460)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Open System Settings › Privacy & Security › Full Disk Access")
                Text("2. Turn on TrashPeek (add it with the + button if it is missing)")
                Text("3. Quit and reopen TrashPeek")
            }
            .font(.callout)
            .frame(maxWidth: 460, alignment: .leading)

            HStack(spacing: 12) {
                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFilesAccess") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Open System Settings", systemImage: "gearshape")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                } label: {
                    Label("Reveal App in Finder", systemImage: "magnifyingglass")
                        .labelStyle(.titleAndIcon)
                }
                .help("Drag TrashPeek into the Full Disk Access list with the + button")

                Button {
                    relaunch()
                } label: {
                    Label("Quit & Reopen", systemImage: "arrow.clockwise")
                        .labelStyle(.titleAndIcon)
                }
                .help("Full Disk Access only takes effect for a freshly launched app")

                Button(action: onRetry) {
                    Label("Check Again", systemImage: "arrow.triangle.2.circlepath")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// macOS evaluates Full Disk Access when a process starts, so a running app keeps the
    /// old (denied) answer until it is launched again.
    private func relaunch() {
        let bundleURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true

        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
