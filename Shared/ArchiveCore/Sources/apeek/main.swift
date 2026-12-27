import ArchiveCore
import Foundation

/// `apeek` — command-line front end for ArchiveCore.
///
/// Exists so the parsing logic can be exercised long before the Quick Look extension
/// is wired up: build it, point it at any archive, and see exactly what the extension
/// would show.
///
///     apeek [--limit N] [--flat] [--all] <archive>...
///
/// - `--limit N`   cap the number of listed entries (default 5000)
/// - `--flat`      print the raw entry list instead of a tree
/// - `--all`       include zero-length and directory entries in `--flat` output
@main
struct Apeek {

    static func main() {
        var arguments = Array(CommandLine.arguments.dropFirst())

        // `apeek cat` reads one file out of an archive, which is what the preview
        // panel does when a file inside an archive is picked.
        if arguments.first == "cat" {
            var rest = Array(arguments.dropFirst())
            var raw = false
            if rest.first == "--raw" {
                raw = true
                rest.removeFirst()
            }
            exit(cat(rest, raw: raw))
        }

        var limit = 5_000
        var flat = false
        var showAll = false

        // Minimal flag parsing — pulling in ArgumentParser for three flags is not worth it.
        arguments = arguments.filter { argument in
            if argument == "--flat" { flat = true; return false }
            if argument == "--all" { showAll = true; return false }
            return true
        }

        if let index = arguments.firstIndex(of: "--limit"), index + 1 < arguments.count,
           let value = Int(arguments[index + 1]) {
            limit = value
            arguments.removeSubrange(index...index + 1)
        }

        guard !arguments.isEmpty else {
            FileHandle.standardError.write(Data(Self.usage.utf8))
            exit(EXIT_FAILURE)
        }

        var options = InspectOptions()
        options.maxEntries = limit
        let inspector = ArchiveInspector(options: options)

        var exitCode: Int32 = EXIT_SUCCESS

        for path in arguments {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)

            do {
                let snapshot = try inspector.inspect(fileAt: url)
                print(Self.render(snapshot, flat: flat, showAll: showAll))
            } catch {
                FileHandle.standardError.write(Data("apeek: \(error.localizedDescription)\n".utf8))
                exitCode = EXIT_FAILURE
            }
        }

        exit(exitCode)
    }

    static let usage = """
    usage: apeek [--limit N] [--flat] [--all] <archive>...
           apeek cat <archive> <member>

    Lists what is inside an archive without extracting it.
    `cat` writes one file out of an archive to stdout.
    Supported: ZIP, TAR, GZIP, BZIP2, XZ (including .tar.gz / .tar.bz2 / .tar.xz).
    """

    // MARK: - Reading one member

    /// `apeek cat <archive> <member>`: writes one file out of an archive to stdout.
    static func cat(_ arguments: [String], raw: Bool = false) -> Int32 {
        guard arguments.count >= 2 else {
            FileHandle.standardError.write(Data("usage: apeek cat <archive> <member>\n".utf8))
            return EXIT_FAILURE
        }

        let url = URL(fileURLWithPath: (arguments[0] as NSString).expandingTildeInPath)
        let path = arguments[1]

        do {
            let data = try ArchiveMemberReader().readMember(at: path, in: url)
            let name = (path as NSString).lastPathComponent
            let kind = ArchiveMemberClassifier.kind(forFileNamed: name, data: data)

            if raw {
                FileHandle.standardOutput.write(data)
            } else {
                switch kind {
                case .text, .binary:
                    FileHandle.standardOutput.write(data)
                case .image, .pdf:
                    // Raw bytes would be nonsense on a terminal; say what it is instead.
                    print("\(kind): \(data.count) bytes")
                case .archive:
                    print("archive: \(data.count) bytes")
                }
            }
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("apeek: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    // MARK: - Rendering

    static func render(_ snapshot: ArchiveSnapshot, flat: Bool, showAll: Bool) -> String {
        var lines: [String] = []

        lines.append("\(snapshot.url.lastPathComponent)  [\(snapshot.format.displayName)]")
        lines.append("  on disk:     \(ArchiveFormatting.byteCount(snapshot.fileSize))")
        lines.append("  uncompressed:\(ArchiveFormatting.byteCount(snapshot.totalUncompressedSize))")
        if let ratio = snapshot.compressionRatio {
            lines.append(String(format: "  ratio:        %.2fx", ratio))
        }
        lines.append("  items:        \(snapshot.totalEntryCount)")
        for note in snapshot.notes {
            lines.append("  note:         \(note)")
        }
        lines.append("")

        if flat {
            for entry in snapshot.entries {
                if !showAll, entry.kind == .directory, (entry.size ?? 0) == 0 { continue }
                lines.append("  \(ArchiveFormatting.byteCount(entry.size))\t\(entry.path)")
            }
        } else {
            render(node: snapshot.root, depth: 0, into: &lines)
        }

        return lines.joined(separator: "\n")
    }

    static func render(node: ArchiveNode, depth: Int, into lines: inout [String]) {
        for child in node.children {
            let indent = String(repeating: "  ", count: depth + 1)
            let marker = child.isDirectory ? "/" : ""
            var line = "\(indent)\(child.name)\(marker)"

            if child.isDirectory {
                line += "  (\(child.fileCount) file\(child.fileCount == 1 ? "" : "s"), \(ArchiveFormatting.byteCount(child.cumulativeSize)))"
            } else {
                line += "  (\(ArchiveFormatting.byteCount(child.cumulativeSize)))"
            }
            lines.append(line)

            // Deep trees are common in archives; stop before the output becomes noise.
            guard depth < 12 else { continue }
            render(node: child, depth: depth + 1, into: &lines)
        }
    }
}
