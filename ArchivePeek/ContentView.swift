import SwiftUI
import ArchiveCore
import UniformTypeIdentifiers

/// The host app exists for two reasons: a Quick Look extension cannot ship on its own, and
/// it needs somewhere to live. Rather than being an empty shell, it doubles as the debug
/// harness for the extension — dropping a file here shows exactly what the preview will
/// show — plus a registration check for the failure mode that is otherwise invisible.
struct ContentView: View {

    private static let extensionBundleID = "com.archivepeek.ArchivePeek.QuickLookExtension"

    private enum Outcome: Sendable {
        case success(ArchiveSnapshot)
        case failure(String)
    }

    private enum Registration {
        case unknown
        case checking
        case registered(String)
        case missing
        case queryBlocked(String)
        case unavailable
    }

    private struct Row: Identifiable {
        let id: String
        let name: String
        let depth: Int
        let isDirectory: Bool
        let detail: String
    }

    @State private var outcome: Outcome?
    @State private var isDropTargeted = false
    @State private var registration: Registration = .unknown

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 620, minHeight: 440)
        .task { await checkRegistration() }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ArchivePeek")
                .font(.headline)
            Text("Drop an archive to see what the Quick Look preview will show.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        switch outcome {
        case .none:
            dropZone
        case .failure(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("Try another file") { outcome = nil }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        case .success(let snapshot):
            listing(snapshot)
        }
    }

    private var dropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.4),
                    style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                )
            VStack(spacing: 8) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                Text("Drop a .zip, .tar, .gz, .bz2 or .xz file here")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { await load(url) }
            }
            return true
        }
    }

    private func listing(_ snapshot: ArchiveSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(snapshot.url.lastPathComponent).font(.headline)
                Text(snapshot.format.displayName)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                Text(snapshot.subtitle).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { outcome = nil }
            }
            .font(.subheadline)
            .padding(12)

            List(rows(for: snapshot)) { row in
                HStack(spacing: 8) {
                    Image(systemName: row.isDirectory ? "folder" : "doc")
                        .foregroundStyle(.secondary)
                    Text(row.name).lineLimit(1)
                    Spacer()
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, CGFloat(row.depth) * 16)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(registrationColor)
                .frame(width: 8, height: 8)
            Text(registrationText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("Re-check") { Task { await checkRegistration() } }
                .font(.caption)
        }
        .padding(12)
    }

    // MARK: - Behaviour

    @MainActor
    private func load(_ url: URL) async {
        outcome = await Task.detached(priority: .userInitiated) { () -> Outcome in
            do {
                return .success(try ArchiveInspector().inspect(fileAt: url))
            } catch {
                return .failure(error.localizedDescription)
            }
        }.value
    }

    @MainActor
    private func checkRegistration() async {
        registration = .checking
        // Capture the constant on the main actor first: `Self.extensionBundleID` is
        // main-actor-isolated (ContentView is a SwiftUI View), so it cannot be read
        // from inside the detached task below.
        let bundleID = Self.extensionBundleID

        // `pluginkit -m` writes "unauthorized discovery flag (PKDiscoverAll)" to stderr
        // on recent macOS and returns nothing on stdout. Only stdout used to be read,
        // which made the UI claim the command "could not run" even when it did.
        let result = await Task.detached { () -> (stdout: String, stderr: String, status: Int32) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            process.arguments = ["-mAvv", "-i", bundleID]
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            do {
                try process.run()
            } catch {
                return ("", error.localizedDescription, -1)
            }
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? "",
                process.terminationStatus
            )
        }.value

        if result.stdout.contains(bundleID) {
            registration = .registered(result.stdout)
            return
        }
        if result.stderr.localizedCaseInsensitiveContains("unauthorized")
            || result.stderr.localizedCaseInsensitiveContains("discovery flag") {
            // The command ran but the OS refused the discovery query. This is a
            // permissions limitation of the querying process, NOT proof the extension
            // is unregistered — check System Settings instead.
            registration = .queryBlocked(result.stderr)
            return
        }
        if result.status != 0 {
            registration = .unavailable
            return
        }
        registration = .missing
    }

    private func rows(for snapshot: ArchiveSnapshot) -> [Row] {
        var rows: [Row] = []
        func walk(_ node: ArchiveNode, depth: Int) {
            for child in node.children {
                rows.append(Row(
                    id: child.path,
                    name: child.name,
                    depth: depth,
                    isDirectory: child.isDirectory,
                    detail: child.isDirectory
                        ? "\(child.fileCount) items · \(ArchiveFormatting.byteCount(child.cumulativeSize))"
                        : ArchiveFormatting.byteCount(child.entry?.size)
                ))
                walk(child, depth: depth + 1)
            }
        }
        walk(snapshot.root, depth: 0)
        return rows
    }

    private var registrationColor: Color {
        switch registration {
        case .registered: return .green
        case .checking, .unknown: return .secondary
        case .queryBlocked: return .orange
        case .missing, .unavailable: return .red
        }
    }

    private var registrationText: String {
        switch registration {
        case .unknown:
            return "Extension status unknown"
        case .checking:
            return "Checking extension registration…"
        case .registered(let text):
            return "Extension registered — \(text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces))"
        case .missing:
            return "Extension not registered. Copy ArchivePeek.app to /Applications and launch it once."
        case .queryBlocked(let stderr):
            let detail = stderr.replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            return "Cannot query PlugInKit from this process (\(detail)). Check System Settings → General → Login Items & Extensions → Quick Look."
        case .unavailable:
            return "Could not run pluginkit to check registration."
        }
    }
}
