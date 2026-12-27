import Foundation
import TrashCore

// Verification CLI for TrashCore. Everything defaults to read-only; the `restore` and
// `delete` subcommands only ever run against a directory you name explicitly.

let arguments = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(code)
}

func usage() -> Never {
    print("""
    trashpeek — TrashCore verification CLI

      list [dir]            scan a trash folder (default: every real trash location)
      dsstore <file>        dump every record in a .DS_Store plus its put-back entries
      classify <file>       show which preview engine would handle a file
      measure <path>        recursive size / file count
      probe                 report whether the real trash is readable from this process

    `list` and `dsstore` are read-only. Nothing here deletes or moves anything.
    """)
    exit(0)
}

func formatted(_ date: Date?) -> String {
    guard let date else { return "—" }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
}

func bytes(_ value: UInt64?) -> String {
    guard let value else { return "—" }
    return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
}

guard let command = arguments.first else { usage() }

switch command {

case "list":
    let locations: [TrashLocation]
    if let path = arguments.dropFirst().first {
        locations = [TrashLocator.custom(URL(fileURLWithPath: path), name: "Fixture")]
    } else {
        locations = TrashLocator.discover()
    }

    for location in locations {
        print("=== \(location.displayName) — \(location.url.path)")
        do {
            let items = try TrashScanner().scan(location)
            print("    \(items.count) item(s)")
            for item in items.sorted(by: { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }) {
                let original = item.originalPath.map { "  ← \($0)" } ?? ""
                print("    \(item.kind.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) "
                      + "\(bytes(item.size).padding(toLength: 10, withPad: " ", startingAt: 0)) "
                      + "\(formatted(item.deletedAt))  \(item.name)\(original)")
            }
        } catch let error as TrashError {
            print("    ✗ \(error.errorDescription ?? "failed")")
            if let hint = error.recoverySuggestion { print("      → \(hint)") }
            if error.isPermissionProblem { exit(2) }
        } catch {
            print("    ✗ \(error.localizedDescription)")
        }
    }

case "dsstore":
    guard let path = arguments.dropFirst().first else { fail("dsstore needs a file path") }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
        fail("cannot read \(path)")
    }

    let parsed = DSStoreReader.readRecords(from: data)
    print("records: \(parsed.records.count)  complete: \(parsed.isComplete)")
    if let failure = parsed.failure { print("parse stopped: \(failure)") }

    let putBack = DSStoreReader.putBackRecords(from: data)
    print("put-back entries: \(putBack.count)")
    for record in putBack {
        print("  \(record.trashName)")
        print("    ptbN: \(record.originalName ?? "—")")
        print("    ptbL: \(record.originalLocation ?? "—")")
        print("    path: \(record.originalPath ?? "—")")
    }

    if arguments.contains("--all") {
        for record in parsed.records {
            print("  [\(record.fileName)] \(record.tag) (\(record.dataType)) \(record.value)")
        }
    }

case "classify":
    guard let path = arguments.dropFirst().first else { fail("classify needs a file path") }
    let url = URL(fileURLWithPath: path)
    var isDirectory: ObjCBool = false
    _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    let result = TrashItemClassifier.classify(url: url, isDirectory: isDirectory.boolValue)
    print("kind: \(result.kind.rawValue)  uti: \(result.typeIdentifier ?? "—")")

case "measure":
    guard let path = arguments.dropFirst().first else { fail("measure needs a path") }
    let result = TrashScanner.measure(URL(fileURLWithPath: path))
    print("size: \(bytes(result.size))  files: \(result.files)  partial: \(result.isPartial)")

case "probe":
    for location in TrashLocator.discover() {
        let readable = (try? FileManager.default.contentsOfDirectory(atPath: location.url.path)) != nil
        print("\(readable ? "readable  " : "DENIED    ") \(location.url.path)")
    }
    print("note: a DENIED home trash means this process lacks Full Disk Access.")

default:
    usage()
}
