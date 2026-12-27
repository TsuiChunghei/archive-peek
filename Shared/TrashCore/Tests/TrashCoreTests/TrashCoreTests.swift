import Foundation
import Testing
import UniformTypeIdentifiers
import ArchiveCore
@testable import TrashCore

// MARK: - A minimal .DS_Store writer
//
// The real format is undocumented, so the parser is pinned down with a writer that emits
// the same container the Finder does: `00 00 00 01` + `Bud1`, a buddy-allocator root
// block with an offset table and a table of contents, a `DSDB` master block, and a
// B-tree leaf node holding the records.

struct DSStoreFixture {

    struct Record {
        enum Value {
            case string(String)
            case number(UInt32)
            case boolean(Bool)
            case data(Data)
            case wide(UInt64)
        }

        let name: String
        let tag: String
        let dataType: String
        let value: Value

        init(_ name: String, _ tag: String, _ dataType: String, _ value: Value) {
            self.name = name
            self.tag = tag
            self.dataType = dataType
            self.value = value
        }
    }

    static func make(records: [Record]) -> Data {
        let leaf = node(records: records)
        let master = be32(1) + be32(1) + be32(UInt32(records.count)) + be32(1) // root node, levels, records, nodes

        // Root block: count, guard, 256-entry padded offset table, TOC.
        // The TOC name length is in bytes and "DSDB" is four of them.
        let tocEntry: [UInt8] = [4] + Array("DSDB".utf8) + be32(0)
        let rootLength = 8 + 256 * 4 + 4 + tocEntry.count
        let rootSize = nextPowerOfTwo(rootLength)
        let masterSize = nextPowerOfTwo(master.count)
        let leafSize = nextPowerOfTwo(leaf.count)

        // A stored block address is `fileOffset - 4` with the size exponent packed into its
        // low 5 bits, so every block has to start 4 bytes past a 32-byte boundary.
        let rootStart = align32(36) + 4
        let masterStart = align32(rootStart + rootSize) + 4
        let leafStart = align32(masterStart + masterSize) + 4

        var offsets = [UInt32](repeating: 0, count: 256)
        offsets[0] = address(fileOffset: masterStart, size: masterSize)
        offsets[1] = address(fileOffset: leafStart, size: leafSize)

        var root = be32(2) + be32(2)
        for entry in offsets { root += be32(entry) }
        root += be32(1) + tocEntry

        var file: [UInt8] = [0, 0, 0, 1] + Array("Bud1".utf8)
        file += be32(UInt32(rootStart - 4))
        file += be32(UInt32(rootSize))
        file += be32(UInt32(rootStart - 4))
        file += [UInt8](repeating: 0, count: 16)
        file = padded(file, to: rootStart)
        file += root
        file = padded(file, to: rootStart + rootSize)
        file = padded(file, to: masterStart)
        file += master
        file = padded(file, to: masterStart + masterSize)
        file = padded(file, to: leafStart)
        file += leaf
        file = padded(file, to: leafStart + leafSize)

        return Data(file)
    }

    private static func node(records: [Record]) -> [UInt8] {
        var bytes = be32(0) + be32(UInt32(records.count)) // leaf: next pointer 0
        for record in records { bytes += encode(record) }
        return bytes
    }

    private static func encode(_ record: Record) -> [UInt8] {
        let name = Array(record.name.utf16)
        var bytes = be32(UInt32(name.count)) + utf16BE(name)
        bytes += Array(record.tag.utf8)
        bytes += Array(record.dataType.utf8)

        switch record.value {
        case .string(let text):
            let units = Array(text.utf16)
            bytes += be32(UInt32(units.count)) + utf16BE(units)
        case .number(let value):
            bytes += be32(value)
        case .boolean(let value):
            bytes += [value ? 1 : 0]
        case .data(let value):
            bytes += be32(UInt32(value.count)) + [UInt8](value)
        case .wide(let value):
            bytes += be64(value)
        }
        return bytes
    }

    // MARK: Byte helpers

    static func be32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    static func be64(_ value: UInt64) -> [UInt8] {
        be32(UInt32(value >> 32)) + be32(UInt32(value & 0xFFFF_FFFF))
    }

    static func utf16BE(_ units: [UInt16]) -> [UInt8] {
        units.flatMap { [UInt8($0 >> 8 & 0xFF), UInt8($0 & 0xFF)] }
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var size = 32
        while size < value { size *= 2 }
        return size
    }

    private static func align32(_ value: Int) -> Int { (value + 31) / 32 * 32 }

    private static func address(fileOffset: Int, size: Int) -> UInt32 {
        var log2: UInt32 = 0
        var probe = size
        while probe > 1 { probe /= 2; log2 += 1 }
        return UInt32(fileOffset - 4) | log2
    }

    private static func padded(_ bytes: [UInt8], to count: Int) -> [UInt8] {
        bytes.count >= count ? bytes : bytes + [UInt8](repeating: 0, count: count - bytes.count)
    }
}

// MARK: - Tests

@Suite("TrashCore")
struct TrashCoreTests {

    // MARK: Sidebar filter

    @Test("Choosing a kind keeps the current location")
    func choosingKindKeepsLocation() {
        var filter = SidebarFilter(locationID: "home")
        filter.selectKind(.image)
        #expect(filter.kind == .image)
        #expect(filter.locationID == "home")
        #expect(filter.isKindSelected(.image))
        #expect(!filter.isAllKindsSelected)
    }

    @Test("Choosing a location clears the kind filter")
    func choosingLocationClearsKind() {
        var filter = SidebarFilter(kind: .image, locationID: "home")
        filter.selectLocation("usb")
        // The folder and the kind are two ways of looking at the trash, not two filters
        // stacked on each other: choosing a folder means "show me this folder".
        #expect(filter.kind == nil)
        #expect(filter.locationID == "usb")
        #expect(filter.isAllKindsSelected)
    }

    @Test("Choosing the already-selected location still clears the kind filter")
    func reselectingSameLocationClearsKind() {
        // The location row is usually already selected, so no change event fires; the rule
        // has to live in the action itself rather than in an observer.
        var filter = SidebarFilter(kind: .pdf, locationID: "home")
        filter.selectLocation("home")
        #expect(filter.kind == nil)
        #expect(filter.isLocationSelected("home"))
    }

    @Test("Choosing All keeps the location and drops the kind filter")
    func choosingAllKeepsLocation() {
        var filter = SidebarFilter(kind: .video, locationID: "home")
        filter.selectAllKinds()
        #expect(filter.kind == nil)
        #expect(filter.locationID == "home")
    }

    @Test("A location row is not highlighted while a kind filter narrows it")
    func locationNotHighlightedUnderKindFilter() {
        let filter = SidebarFilter(kind: .image, locationID: "home")
        // In the by-kind view the list is not about one folder, so no folder row claims
        // to be the active one.
        #expect(!filter.isLocationSelected("home"))
        #expect(filter.isKindSelected(.image))
    }

    @Test("A kind filter looks at every trash folder")
    func kindFilterSpansEveryFolder() {
        let filter = SidebarFilter(kind: .image, locationID: "home")
        #expect(filter.includes(locationID: "home", itemKind: .image))
        #expect(filter.includes(locationID: "usb", itemKind: .image))
        #expect(!filter.includes(locationID: "usb", itemKind: .video))
    }

    @Test("Without a kind filter the list is the folder that was chosen")
    func withoutKindTheListIsOneFolder() {
        let filter = SidebarFilter(locationID: "home")
        #expect(filter.includes(locationID: "home", itemKind: .image))
        #expect(filter.includes(locationID: "home", itemKind: .video))
        #expect(!filter.includes(locationID: "usb", itemKind: .image))
    }

    @Test("A location row is highlighted when nothing narrows it")
    func locationHighlightedWhenUnfiltered() {
        let filter = SidebarFilter(locationID: "home")
        #expect(filter.isLocationSelected("home"))
        #expect(!filter.isLocationSelected("usb"))
        #expect(filter.isAllKindsSelected)
    }

    @Test("Only the chosen kind reads as selected")
    func onlyChosenKindSelected() {
        let filter = SidebarFilter(kind: .archive, locationID: "home")
        for kind in TrashItemKind.allCases where kind != .archive {
            #expect(!filter.isKindSelected(kind))
        }
    }

    // MARK: Selection handoff

    @Test("Deleting a row selects the one after it")
    func handoffPicksFollowingRow() {
        let ordered = ["a", "b", "c", "d"]
        #expect(SelectionHandoff.successor(in: ordered, removing: ["b"]) == "c")
    }

    @Test("Deleting the last row falls back to the one before it")
    func handoffFallsBackToPreviousRow() {
        let ordered = ["a", "b", "c", "d"]
        #expect(SelectionHandoff.successor(in: ordered, removing: ["d"]) == "c")
    }

    @Test("Deleting several rows lands after the last of them")
    func handoffAfterMultipleRemovals() {
        let ordered = ["a", "b", "c", "d", "e"]
        #expect(SelectionHandoff.successor(in: ordered, removing: ["b", "c"]) == "d")
    }

    @Test("Deleting the tail lands on the nearest surviving row above")
    func handoffWhenTailIsRemoved() {
        let ordered = ["a", "b", "c", "d", "e"]
        #expect(SelectionHandoff.successor(in: ordered, removing: ["d", "e"]) == "c")
    }

    @Test("Deleting everything leaves nothing selected")
    func handoffWhenEverythingIsRemoved() {
        let ordered = ["a", "b", "c"]
        #expect(SelectionHandoff.successor(in: ordered, removing: ["a", "b", "c"]) == nil)
    }

    @Test("A row that is not in the list is ignored")
    func handoffIgnoresUnknownRows() {
        let ordered = ["a", "b", "c"]
        #expect(SelectionHandoff.successor(in: ordered, removing: ["zzz"]) == nil)
    }

    @Test("Deleting the only row clears the selection")
    func handoffOnSingleItemList() {
        #expect(SelectionHandoff.successor(in: ["only"], removing: ["only"]) == nil)
    }

    @Test("Rows already being removed are never chosen as the successor")
    func handoffNeverReturnsARemovedRow() {
        let ordered = ["a", "b", "c", "d"]
        // "c" is the row after "b", but it is being deleted too, so "d" must win.
        #expect(SelectionHandoff.successor(in: ordered, removing: ["b", "c"]) == "d")
    }

    // MARK: Put-back metadata

    @Test("Put-back records survive a round trip")
    func parsesPutBackRecords() {
        let data = DSStoreFixture.make(records: [
            .init("photo.jpg", "ptbN", "ustr", .string("photo.jpg")),
            .init("photo.jpg", "ptbL", "ustr", .string("System/Volumes/Data/Users/echo/Desktop")),
            .init("notes.txt", "ptbN", "ustr", .string("notes.txt")),
            .init("notes.txt", "ptbL", "ustr", .string("Users/echo/Downloads")),
        ])

        let records = DSStoreReader.putBackRecords(from: data)
        #expect(records.count == 2)

        let photo = records.first { $0.trashName == "photo.jpg" }
        #expect(photo?.originalName == "photo.jpg")
        #expect(photo?.originalPath == "/Users/echo/Desktop/photo.jpg")

        let notes = records.first { $0.trashName == "notes.txt" }
        #expect(notes?.originalPath == "/Users/echo/Downloads/notes.txt")
    }

    @Test("Non put-back records are still decoded")
    func decodesOtherRecordTypes() {
        let data = DSStoreFixture.make(records: [
            .init(".", "Iloc", "blob", .data(Data(repeating: 7, count: 16))),
            .init(".", "fwsw", "long", .number(180)),
            .init(".", "dscl", "bool", .boolean(true)),
            .init(".", "logS", "comp", .wide(4096)),
        ])

        let parsed = DSStoreReader.readRecords(from: data)
        #expect(parsed.isComplete, "parse stopped: \(parsed.failure ?? "unknown")")
        #expect(parsed.records.count == 4, "decoded \(parsed.records.count) records")
        #expect(parsed.records.allSatisfy { $0.fileName == "." })
    }

    @Test("Garbage never crashes the parser")
    func survivesHostileInput() {
        for length in [0, 1, 4, 8, 36, 40, 100, 1_000] {
            let parsed = DSStoreReader.readRecords(from: Data(repeating: 0xAB, count: length))
            #expect(parsed.records.isEmpty)
        }

        // Every truncation of a valid store must decode without crashing and never invent
        // records that the intact file does not have.
        let valid = DSStoreFixture.make(records: [.init("a", "ptbN", "ustr", .string("a"))])
        let full = DSStoreReader.readRecords(from: valid)
        #expect(full.isComplete, "parse stopped: \(full.failure ?? "unknown")")

        for length in stride(from: 1, to: valid.count, by: 7) {
            let parsed = DSStoreReader.readRecords(from: Data(valid.prefix(length)))
            #expect(parsed.records.count <= full.records.count)
        }
    }

    // MARK: Scanning

    @Test("A folder scans into items with kinds, sizes and put-back paths")
    func scansFixtureTrash() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let items = try TrashScanner().scan(TrashLocator.custom(root))
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })

        #expect(items.count == 4) // .DS_Store is hidden
        #expect(byName["photo.jpg"]?.kind == .image)
        #expect(byName["photo.jpg"]?.size == 4)
        #expect(byName["bundle.zip"]?.kind == .archive)
        #expect(byName["notes.txt"]?.kind == .text)
        #expect(byName["project"]?.isDirectory == true)
        #expect(byName["project"]?.size == nil) // directories are measured lazily
        #expect(byName["photo.jpg"]?.originalPath == "/Users/echo/Desktop/photo.jpg")
        #expect(byName["notes.txt"]?.originalPath == nil) // no record for it
    }

    @Test("Directory measurement counts nested files")
    func measuresDirectory() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let project = root.appendingPathComponent("project")
        let result = TrashScanner.measure(project)
        #expect(result.files == 2)
        #expect(result.size == 9)
        #expect(!result.isPartial)
    }

    @Test("Finder metadata is not a visible file when measuring or checking emptiness")
    func finderMetadataDoesNotCountAsContent() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("trashcore-empty-\(UUID().uuidString)", isDirectory: true)
        let empty = root.appendingPathComponent("only-metadata", isDirectory: true)
        let visible = root.appendingPathComponent("has-a-file", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: visible, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("finder bookkeeping".utf8).write(to: empty.appendingPathComponent(".DS_Store"))
        try Data().write(to: empty.appendingPathComponent(".localized"))
        try Data("x".utf8).write(to: visible.appendingPathComponent("notes.txt"))
        try Data("finder bookkeeping".utf8).write(to: visible.appendingPathComponent(".DS_Store"))

        #expect(!TrashScanner.hasVisibleContents(empty))
        #expect(TrashScanner.hasVisibleContents(visible))

        let measuredEmpty = TrashScanner.measure(empty)
        #expect(measuredEmpty.files == 0)
        #expect(measuredEmpty.size == 0)

        let measuredVisible = TrashScanner.measure(visible)
        #expect(measuredVisible.files == 1)
        #expect(measuredVisible.size == 1)
    }

    // MARK: Application bundles

    @Test("An .app bundle is an application, not a folder")
    func applicationBundlesAreTheirOwnKind() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("trashcore-bundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bundle = root.appendingPathComponent("Demo.app")
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("Contents"),
            withIntermediateDirectories: true
        )
        try Data("<plist/>".utf8).write(to: bundle.appendingPathComponent("Contents/Info.plist"))

        let impostor = root.appendingPathComponent("Backup.app")
        try FileManager.default.createDirectory(at: impostor, withIntermediateDirectories: true)

        let folder = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let classified = TrashItemClassifier.classify(url: bundle, isDirectory: true)
        #expect(classified.kind == .application)
        #expect(classified.typeIdentifier == UTType.applicationBundle.identifier)

        // The suffix on its own proves nothing: a plain folder called Backup.app is
        // still a folder, because it carries no bundle.
        #expect(TrashItemClassifier.classify(url: impostor, isDirectory: true).kind == .folder)
        #expect(TrashItemClassifier.classify(url: folder, isDirectory: true).kind == .folder)
        // And a file that happens to end in .app is a file.
        #expect(TrashItemClassifier.classify(url: bundle, isDirectory: false).kind != .application)
    }

    // MARK: Operations

    @Test("Restore never overwrites an existing file")
    func restoreAvoidsOverwrite() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let item = try #require(
            try TrashScanner().scan(TrashLocator.custom(root)).first { $0.name == "photo.jpg" }
        )

        let destination = root.appendingPathComponent("restored", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("already here".utf8).write(to: destination.appendingPathComponent("photo.jpg"))

        let restored = try TrashOperations.restore(item, to: destination)
        #expect(restored.lastPathComponent == "photo 2.jpg")
        #expect(FileManager.default.fileExists(atPath: restored.path))
        #expect(!FileManager.default.fileExists(atPath: item.url.path))
    }

    @Test("Restoring without a destination needs a recorded original path")
    func restoreRequiresOriginalPath() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let item = try #require(
            try TrashScanner().scan(TrashLocator.custom(root)).first { $0.name == "notes.txt" }
        )
        #expect(item.originalPath == nil)
        #expect(throws: TrashError.self) {
            try TrashOperations.restore(item)
        }
    }

    @Test("Permanent delete reports per-item results")
    func deletesItems() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let items = try TrashScanner().scan(TrashLocator.custom(root))
        let results = TrashOperations.deletePermanently(items.map(\.url))

        #expect(results.count == items.count)
        #expect(results.values.allSatisfy { if case .success = $0 { return true } else { return false } })
        #expect(try TrashScanner().scan(TrashLocator.custom(root)).isEmpty)
    }

    // MARK: Column sorting

    @Test("The default order is recently deleted first")
    func defaultSortIsNewestFirst() {
        let old = makeSortItem("old.txt", deletedAt: Date(timeIntervalSince1970: 1_000))
        let new = makeSortItem("new.txt", deletedAt: Date(timeIntervalSince1970: 2_000))
        let sorted = ItemSort().sorted([old, new])
        #expect(sorted.map(\.name) == ["new.txt", "old.txt"])
    }

    @Test("Name sorting is natural and case-insensitive")
    func nameSortIsNatural() {
        let items = [
            makeSortItem("file10.txt"),
            makeSortItem("File2.txt"),
            makeSortItem("file1.txt"),
        ]
        var sort = ItemSort()
        sort.select(.name)
        #expect(sort.ascending)
        #expect(sort.sorted(items).map(\.name) == ["file1.txt", "File2.txt", "file10.txt"])
    }

    @Test("A new column starts in its natural direction")
    func newColumnUsesNaturalDirection() {
        var sort = ItemSort()
        sort.select(.name)
        #expect(sort.column == .name && sort.ascending)
        sort.select(.size)
        #expect(sort.column == .size && !sort.ascending)
        sort.select(.fileExtension)
        #expect(sort.column == .fileExtension && sort.ascending)
        sort.select(.deleted)
        #expect(sort.column == .deleted && !sort.ascending)
    }

    @Test("Clicking the active column reverses it, not resets it")
    func sameColumnTogglesDirection() {
        var sort = ItemSort()
        sort.select(.name)
        #expect(sort.ascending)
        sort.select(.name)
        #expect(sort.column == .name && !sort.ascending)
        sort.select(.name)
        #expect(sort.column == .name && sort.ascending)
    }

    @Test("Size sorting puts the biggest first and breaks ties by name")
    func sizeSortOrdersAndBreaksTies() {
        let items = [
            makeSortItem("small.txt", size: 10),
            makeSortItem("big.txt", size: 900),
            makeSortItem("also-small.txt", size: 10),
            makeSortItem("unmeasured", kind: .folder, size: nil),
        ]
        var sort = ItemSort()
        sort.select(.size)
        // Biggest first; the size tie reverses with the direction too, so within equal
        // sizes the names read Z→A. Unmeasured (nil) counts as zero and lands last.
        #expect(sort.sorted(items).map(\.name) == ["big.txt", "small.txt", "also-small.txt", "unmeasured"])
    }

    @Test("Extension sorting groups by suffix alphabetically, then by name")
    func extensionSortGroups() {
        let items = [
            makeSortItem("a.zip"),
            makeSortItem("b.pyi"),
            makeSortItem("c.app"),
            makeSortItem("z.pyi"),
            makeSortItem("no-extension"),
            makeSortItem("Folder", kind: .folder),
            makeSortItem("Demo.app", kind: .application),
        ]
        var sort = ItemSort()
        sort.select(.fileExtension)
        // The file and the application bundle share the suffix "app", so they sort
        // together and are told apart by name.
        #expect(sort.sorted(items).map(\.name) == [
            "c.app", "Demo.app", "b.pyi", "z.pyi", "a.zip", "Folder", "no-extension"
        ])
    }

    @Test("An extension-less item goes last in A→Z and first in Z→A")
    func extensionlessAtTheBottom() {
        let items = [makeSortItem("a.txt"), makeSortItem("plain")]
        var sort = ItemSort()
        sort.select(.fileExtension)
        #expect(sort.sorted(items).map(\.name) == ["a.txt", "plain"])
        sort.select(.fileExtension)
        #expect(sort.sorted(items).map(\.name) == ["plain", "a.txt"])
    }

    @Test("Folders carry no suffix, but an application carries its own")
    func extensionLabelsSeparateApplications() {
        #expect(makeSortItem("plain", kind: .folder).extensionLabel.isEmpty)
        #expect(makeSortItem("Bundle.app", kind: .application).extensionLabel == "app")
        #expect(makeSortItem("notes.txt").extensionLabel == "txt")
        #expect(makeSortItem("PHOTO.JPG").extensionLabel == "jpg")
    }

    @Test("Items without a deleted date count as the oldest")
    func missingDatesSortLast() {
        let dated = makeSortItem("dated.txt", deletedAt: Date(timeIntervalSince1970: 1_000))
        let undated = makeSortItem("undated.txt", deletedAt: nil)
        #expect(ItemSort().sorted([undated, dated]).map(\.name) == ["dated.txt", "undated.txt"])
    }

    @Test("Reversing the direction reverses the whole order")
    func descendingIsAscendingBackwards() {
        let items = [
            makeSortItem("b.txt", size: 5),
            makeSortItem("a.txt", size: 5),
            makeSortItem("c.txt", size: 9),
        ]
        var ascending = ItemSort(column: .size, ascending: true)
        let forward = ascending.sorted(items).map(\.name)
        ascending.select(.size)
        #expect(ascending.sorted(items).map(\.name) == Array(forward.reversed()))
    }

    // MARK: - Waterfall layout

    @Test("Waterfall gives documents slightly wider tiles than images")
    func waterfallDocumentIsWider() {
        let tiles = [
            WaterfallTile(id: "a", width: .image, aspectRatio: 1.0),
            WaterfallTile(id: "b", width: .document),
        ]
        let result = WaterfallLayout.place(tiles, in: 700)
        #expect(result.frames.count == 2)
        let image = result.frames[0]
        let document = result.frames[1]
        #expect(document.width > image.width)
        #expect(document.width / image.width < 1.6)
        // Both fit inside the pane.
        #expect(image.x >= 0 && image.x + image.width <= 700.5)
        #expect(document.x >= 0 && document.x + document.width <= 700.5)
    }

    @Test("First row of images fills columns left to right without overlap")
    func waterfallFirstRowDoesNotOverlap() {
        let tiles = (0..<3).map {
            WaterfallTile(id: "\($0)", width: .image, aspectRatio: 1.0)
        }
        let result = WaterfallLayout.place(tiles, in: 700)
        let frames = result.frames.sorted { $0.x < $1.x }
        #expect(frames.count == 3)
        for pair in zip(frames, frames.dropFirst()) {
            #expect(pair.0.x + pair.0.width <= pair.1.x)
        }
        #expect(frames.allSatisfy { $0.y == 0 })
    }

    @Test("A fourth image starts a staggered second row in the shortest column")
    func waterfallWrapsToShortestColumn() {
        // A tall portrait photo makes its column longer than the others.
        let tiles = [
            WaterfallTile(id: "portrait", width: .image, aspectRatio: 0.5),
            WaterfallTile(id: "b", width: .image, aspectRatio: 1.0),
            WaterfallTile(id: "c", width: .image, aspectRatio: 1.0),
            WaterfallTile(id: "d", width: .image, aspectRatio: 1.0),
        ]
        let result = WaterfallLayout.place(tiles, in: 700)
        let frames = result.frames
        let tall = frames[0]
        #expect(tall.height > frames[1].height)
        // The last tile lands under one of the short columns, not the tall one.
        #expect(frames[3].y > 0)
        #expect(frames[3].y < tall.y + tall.height)
        #expect(frames[3].x != tall.x)
    }

    @Test("Aspect ratio drives real stagger instead of equal-height rows")
    func waterfallUsesImageAspect() {
        let square = WaterfallLayout.place(
            [WaterfallTile(id: "a", width: .image, aspectRatio: 1.0)], in: 700
        )
        let wide = WaterfallLayout.place(
            [WaterfallTile(id: "a", width: .image, aspectRatio: 2.0)], in: 700
        )
        #expect(square.frames[0].height > wide.frames[0].height)
        // Heights stay inside the documented bounds.
        #expect(wide.frames[0].height >= WaterfallLayout.minTileHeight)
        #expect(square.frames[0].height <= WaterfallLayout.maxTileHeight)
    }

    @Test("A narrow pane degrades to one column and never overflows")
    func waterfallNarrowPane() {
        let tiles = [
            WaterfallTile(id: "a", width: .image, aspectRatio: 0.4),
            WaterfallTile(id: "b", width: .document),
            WaterfallTile(id: "c", width: .image, aspectRatio: 1.0),
        ]
        let result = WaterfallLayout.place(tiles, in: 240)
        #expect(result.columnCount == 1)
        #expect(result.frames.allSatisfy { $0.x >= 0 && $0.x + $0.width <= 240.5 })
        // Every tile is below the previous one: no room for side-by-side tiles.
        let ys = result.frames.map(\.y)
        #expect(ys == ys.sorted())
        #expect(Set(ys).count == ys.count)
        #expect(result.height > result.frames[0].height)
    }

    @Test("Empty tiles and zero width produce an empty result")
    func waterfallEmptyCases() {
        #expect(WaterfallLayout.place([], in: 700).frames.isEmpty)
        #expect(WaterfallLayout.place([], in: 700).height == 0)
        #expect(WaterfallLayout.place([WaterfallTile(id: "a", width: .image)], in: 0).frames.isEmpty)
    }

    @Test("Result height covers the last tile")
    func waterfallHeightCoversContent() {
        let tiles = (0..<9).map {
            WaterfallTile(id: "\($0)", width: $0 % 3 == 0 ? .document : .image, aspectRatio: 1.4)
        }
        let result = WaterfallLayout.place(tiles, in: 900)
        let bottom = result.frames.map { $0.y + $0.height }.max() ?? 0
        #expect(result.height >= bottom - 0.5)
        #expect(result.height < bottom + WaterfallLayout.spacing + 1)
    }

    // MARK: - Creation / modification / original location

    @Test("Creation and modification dates each have their own newest-first column")
    func dateColumnsSortNewestFirst() {
        let early = makeSortItem(
            "early.txt",
            deletedAt: Date(timeIntervalSince1970: 1_000),
            modifiedAt: Date(timeIntervalSince1970: 5_000),
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let late = makeSortItem(
            "late.txt",
            deletedAt: Date(timeIntervalSince1970: 1_000),
            modifiedAt: Date(timeIntervalSince1970: 2_000),
            createdAt: Date(timeIntervalSince1970: 900)
        )

        var sort = ItemSort()
        sort.select(.created)
        #expect(sort.ascending == false)
        // Brand-new first, regardless of deletion order or modification time.
        #expect(sort.sorted([early, late]).map(\.name) == ["late.txt", "early.txt"])

        sort.select(.modified)
        #expect(sort.ascending == false)
        // Recent modification first.
        #expect(sort.sorted([early, late]).map(\.name) == ["early.txt", "late.txt"])

        sort.select(.deleted)
        #expect(sort.ascending == false)
        // Deletion order is independent of file dates (same deletedAt → name fallback).
        #expect(sort.sorted([early, late]).map(\.name) == ["late.txt", "early.txt"])
    }

    @Test("Missing creation and modification dates count as the oldest")
    func missingFileDatesSortLast() {
        let dated = makeSortItem(
            "dated.txt",
            deletedAt: Date(timeIntervalSince1970: 1_000),
            modifiedAt: Date(timeIntervalSince1970: 1_000),
            createdAt: Date(timeIntervalSince1970: 1_000)
        )
        let undated = makeSortItem("undated.txt", deletedAt: nil, modifiedAt: nil, createdAt: nil)

        var sort = ItemSort()
        sort.select(.created)
        #expect(sort.sorted([undated, dated]).map(\.name) == ["dated.txt", "undated.txt"])
        sort.select(.modified)
        #expect(sort.sorted([undated, dated]).map(\.name) == ["dated.txt", "undated.txt"])
    }

    @Test("Original location is the parent folder of the put-back path")
    func originalLocationColumnSortsByFolder() {
        let desktop = makeSortItem("a.txt", originalPath: "/Users/echo/Desktop/a.txt")
        let downloads = makeSortItem("b.txt", originalPath: "/Users/echo/Downloads/b.txt")

        #expect(desktop.originalDirectory == "/Users/echo/Desktop")
        #expect(downloads.originalDirectory == "/Users/echo/Downloads")

        var sort = ItemSort()
        sort.select(.originalLocation)
        #expect(sort.ascending)
        // Desktop before Downloads (A→Z by folder path).
        #expect(sort.sorted([downloads, desktop]).map(\.name) == ["a.txt", "b.txt"])

        sort.select(.originalLocation)
        #expect(sort.sorted([desktop, downloads]).map(\.name) == ["b.txt", "a.txt"])
    }

    @Test("Items without a put-back record fall to the bottom of Original Location A→Z")
    func unknownOriginalLocationSortsLast() {
        let known = makeSortItem("known.txt", originalPath: "/Users/echo/Documents/known.txt")
        let unknown = makeSortItem("unknown.txt", originalPath: nil)
        let unknown2 = makeSortItem("also-unknown.txt", originalPath: nil)

        #expect(unknown.originalDirectory == nil)

        var sort = ItemSort()
        sort.select(.originalLocation)
        let sorted = sort.sorted([unknown, known, unknown2]).map(\.name)
        #expect(sorted.first == "known.txt")
        #expect(Set(sorted.suffix(2)) == Set(["unknown.txt", "also-unknown.txt"]))
        // Among unknowns the name tie-break applies.
        #expect(sorted == ["known.txt", "also-unknown.txt", "unknown.txt"])
    }

    // MARK: - Original location status

    @Test("Original location resolves to the folder that still exists")
    func originalLocationAvailable() {
        let status = OriginalLocation.resolve(
            originalPath: "/Users/echo/Desktop/photo.jpg",
            fileExists: { $0 == "/Users/echo/Desktop" }
        )
        #expect(status == .available(path: "/Users/echo/Desktop/photo.jpg", directory: "/Users/echo/Desktop"))
    }

    @Test("A recorded path whose folder is gone is reported as missing, not unavailable")
    func originalLocationMissingFolder() {
        let status = OriginalLocation.resolve(
            originalPath: "/Volumes/OldDisk/notes.txt",
            fileExists: { _ in false }
        )
        #expect(status == .missingFolder(originalPath: "/Volumes/OldDisk/notes.txt"))
    }

    @Test("Items with no put-back record report why there is nowhere to go")
    func originalLocationNotRecorded() {
        #expect(OriginalLocation.resolve(originalPath: nil, fileExists: { _ in true }) == .notRecorded)
        #expect(OriginalLocation.resolve(originalPath: "", fileExists: { _ in true }) == .notRecorded)
    }

    // MARK: Column layout

    @Test("A fresh layout shows the columns a trash list is read with")
    func columnLayoutStartsAtTheDefaults() {
        let layout = ColumnLayout()
        #expect(layout.hiddenColumns == ColumnLayout.hiddenByDefault)
        #expect(!layout.isVisible(.created))
        #expect(!layout.isVisible(.originalLocation))
        #expect(layout.visibleColumns == ItemSort.Column.allCases.filter {
            !ColumnLayout.hiddenByDefault.contains($0)
        })
        #expect(layout.width(for: .name) == ColumnLayout.metrics[.name]?.defaultWidth)
    }

    @Test("A column that is hidden by default is one click away")
    func hiddenColumnCanBeSwitchedOn() {
        var layout = ColumnLayout()
        layout.toggle(.originalLocation)
        #expect(layout.isVisible(.originalLocation))
        #expect(layout.visibleColumns.contains(.originalLocation))
    }

    @Test("Hiding a column takes it out of the list, showing it puts it back")
    func columnVisibilityToggles() {
        var layout = ColumnLayout()
        layout.toggle(.size)
        #expect(!layout.isVisible(.size))
        #expect(!layout.visibleColumns.contains(.size))
        layout.toggle(.size)
        #expect(layout.isVisible(.size))
        #expect(layout.visibleColumns.count == ItemSort.Column.allCases.count - ColumnLayout.hiddenByDefault.count)
    }

    @Test("The last visible column cannot be hidden")
    func lastVisibleColumnStays() {
        var layout = ColumnLayout()
        layout.showAll()
        for column in ItemSort.Column.allCases.dropLast() {
            layout.toggle(column)
        }
        let last = ItemSort.Column.allCases.last
        #expect(layout.visibleColumns == [last].compactMap { $0 })
        layout.toggle(.originalLocation)
        #expect(layout.isVisible(.originalLocation))
    }

    @Test("A column cannot be dragged past its own limits")
    func columnWidthIsClamped() {
        var layout = ColumnLayout()
        layout.setWidth(10_000, for: .size)
        #expect(layout.width(for: .size) == ColumnLayout.metrics[.size]?.maxWidth)
        layout.setWidth(-5, for: .size)
        #expect(layout.width(for: .size) == ColumnLayout.metrics[.size]?.minWidth)
    }

    @Test("Dragging a divider takes the space from the column on the right")
    func resizingMovesTheBoundary() {
        var layout = ColumnLayout()
        // The extension column gives up the 30 points the name column takes.
        layout.setWidth(100, for: .fileExtension)
        let before = layout.totalWidth()
        let nameDefault = ColumnLayout.metrics[.name]!.defaultWidth
        layout.resize(column: .name, by: 30, availableWidth: 2_000, spacing: 10, leadingWidth: 28)
        #expect(layout.width(for: .name) == nameDefault + 30)
        #expect(layout.width(for: .fileExtension) == 70)
        // The row keeps its total width, so nothing is pushed out of sight.
        #expect(layout.totalWidth() == before)
    }

    @Test("A column stops growing once its neighbour has nothing left to give")
    func resizingStopsAtTheNeighbourMinimum() {
        var layout = ColumnLayout()
        // The extension column is left 12 points above its minimum.
        layout.setWidth(ColumnLayout.metrics[.fileExtension]!.minWidth + 12, for: .fileExtension)
        layout.resize(column: .name, by: 500, availableWidth: 2_000, spacing: 10, leadingWidth: 28)
        #expect(layout.width(for: .name) == ColumnLayout.metrics[.name]!.defaultWidth + 12)
        #expect(layout.width(for: .fileExtension) == ColumnLayout.metrics[.fileExtension]!.minWidth)
    }

    @Test("The last column exchanges space with the column on its left")
    func lastColumnExchangesWithLeftNeighbour() {
        var layout = ColumnLayout(hiddenColumns: Set(ItemSort.Column.allCases.dropFirst(2)))
        layout.setWidth(160, for: .name)
        layout.setWidth(60, for: .fileExtension)
        let before = layout.totalWidth()
        layout.resize(column: .fileExtension, by: 30, availableWidth: 2_000, spacing: 10, leadingWidth: 28)
        #expect(layout.width(for: .fileExtension) == 90)
        #expect(layout.width(for: .name) == 130)
        #expect(layout.totalWidth() == before)
        // Neighbour stops giving once it reaches its minimum.
        layout.resize(column: .fileExtension, by: 500, availableWidth: 2_000, spacing: 10, leadingWidth: 28)
        #expect(layout.width(for: .name) == ColumnLayout.metrics[.name]!.minWidth)
        #expect(layout.totalWidth() == before)
    }

    @Test("Columns that fit are drawn at the width the user chose")
    func columnsKeepTheirWidthWhenTheyFit() {
        var layout = ColumnLayout()
        layout.setWidth(300, for: .name)
        let widths = layout.resolvedWidths(availableWidth: 2_000, spacing: 10, leadingWidth: 28)
        #expect(widths[.name] == 300)
    }

    @Test("A narrow window shrinks the columns instead of cutting the last one off")
    func columnsFitTheWindow() {
        let layout = ColumnLayout()
        // The narrowest window the app allows still holds every column at its minimum.
        let available = 680.0
        let widths = layout.resolvedWidths(availableWidth: available, spacing: 10, leadingWidth: 28)
        let total = widths.values.reduce(0, +)
        let budget = available - 28 - 10 * Double(ItemSort.Column.allCases.count)
        #expect(total <= budget + 0.001)
        // No column is squeezed below its own minimum.
        for column in layout.visibleColumns {
            #expect(widths[column]! >= ColumnLayout.metrics[column]!.minWidth)
        }
    }

    @Test("Columns keep their minimums when even those do not fit")
    func columnsNeverGoBelowTheirMinimum() {
        let layout = ColumnLayout()
        let widths = layout.resolvedWidths(availableWidth: 200, spacing: 10, leadingWidth: 28)
        for column in layout.visibleColumns {
            #expect(widths[column]! >= ColumnLayout.metrics[column]!.minWidth)
        }
    }

    @Test("Resetting brings back the default columns and the default widths")
    func resettingTheLayout() {
        var layout = ColumnLayout()
        layout.showAll()
        layout.setWidth(400, for: .name)
        layout.reset()
        #expect(layout.hiddenColumns == ColumnLayout.hiddenByDefault)
        #expect(layout.visibleColumns == ItemSort.Column.allCases.filter {
            !ColumnLayout.hiddenByDefault.contains($0)
        })
        #expect(layout.width(for: .name) == ColumnLayout.metrics[.name]?.defaultWidth)
    }

    @Test("A saved layout survives a round trip")
    func columnLayoutRoundTrip() throws {
        var layout = ColumnLayout()
        layout.toggle(.originalLocation)
        layout.setWidth(321, for: .name)
        let data = try JSONEncoder().encode(layout)
        let decoded = try JSONDecoder().decode(ColumnLayout.self, from: data)
        #expect(decoded == layout)
    }

    // MARK: Helpers

    private func makeSortItem(
        _ name: String,
        kind: TrashItemKind = .text,
        size: UInt64? = 1,
        deletedAt: Date? = Date(timeIntervalSince1970: 1_000),
        modifiedAt: Date? = nil,
        createdAt: Date? = nil,
        originalPath: String? = nil
    ) -> TrashItem {
        TrashItem(
            url: URL(fileURLWithPath: "/trash/\(name)"),
            locationID: "home",
            name: name,
            isDirectory: kind == .folder || kind == .application,
            isSymbolicLink: false,
            size: size,
            fileCount: nil,
            deletedAt: deletedAt,
            modifiedAt: modifiedAt,
            createdAt: createdAt,
            originalPath: originalPath,
            typeIdentifier: nil,
            kind: kind
        )
    }

    private func makeFixture() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("trashcore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: root.appendingPathComponent("photo.jpg"))
        try Data("hello".utf8).write(to: root.appendingPathComponent("notes.txt"))
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: root.appendingPathComponent("bundle.zip"))

        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("abcd".utf8).write(to: project.appendingPathComponent("a.txt"))
        try Data("efghi".utf8).write(to: project.appendingPathComponent("b.txt"))

        let store = DSStoreFixture.make(records: [
            .init("photo.jpg", "ptbN", "ustr", .string("photo.jpg")),
            .init("photo.jpg", "ptbL", "ustr", .string("System/Volumes/Data/Users/echo/Desktop")),
        ])
        try store.write(to: root.appendingPathComponent(".DS_Store"))

        return root
    }
}

// MARK: - The structure inside the trash

@Suite("Trash tree")
struct TrashTreeTests {

    @Test("The roots are the only rows when nothing is opened")
    func rootsOnly() {
        let folder = makeItem("folder", directory: true)
        let file = makeItem("file.txt")

        let rows = TrashTree.rows(roots: [folder, file], children: [:], expanded: [])

        let depths = rows.map { $0.depth }
        #expect(rows.count == 2)
        #expect(depths == [0, 0])
        #expect(rows.allSatisfy { !$0.isExpanded })
    }

    @Test("An opened folder shows its children one level deeper")
    func openedFolderShowsChildren() {
        let folder = makeItem("folder", directory: true)
        let child = makeItem("child.txt")

        let rows = TrashTree.rows(
            roots: [folder],
            children: [folder.url.path: [child]],
            expanded: [folder.url.path]
        )

        let depths = rows.map { $0.depth }
        #expect(rows.count == 2)
        #expect(rows[0].isExpanded)
        #expect(depths == [0, 1])
        #expect(rows[1].item.name == "child.txt")
    }

    @Test("A folder that was never opened shows no children, even if they were read")
    func closedFolderHidesChildren() {
        let folder = makeItem("folder", directory: true)
        let child = makeItem("child.txt")

        let rows = TrashTree.rows(
            roots: [folder],
            children: [folder.url.path: [child]],
            expanded: []
        )

        #expect(rows.count == 1)
    }

    @Test("Nested folders open to any depth")
    func nestedFolders() {
        let outer = makeItem("outer", directory: true)
        let inner = makeItem("inner", directory: true)
        let leaf = makeItem("leaf.txt")

        let rows = TrashTree.rows(
            roots: [outer],
            children: [
                outer.url.path: [inner],
                inner.url.path: [leaf],
            ],
            expanded: [outer.url.path, inner.url.path]
        )

        let depths = rows.map { $0.depth }
        let names = rows.map { $0.item.name }
        #expect(depths == [0, 1, 2])
        #expect(names == ["outer", "inner", "leaf.txt"])
    }

    @Test("An opened folder whose contents were never read shows nothing under it")
    func openedButUnreadFolder() {
        let folder = makeItem("folder", directory: true)

        let rows = TrashTree.rows(
            roots: [folder],
            children: [:],
            expanded: [folder.url.path]
        )

        #expect(rows.count == 1)
        #expect(rows[0].isExpanded)
    }

    @Test("The tree never recurses for ever, even with a symlink loop")
    func depthIsCapped() {
        // A folder that contains itself: the only way to get this without a real
        // filesystem, and the reason the depth cap exists.
        let folder = makeItem("loop", directory: true)
        let child = makeItem("loop", directory: true)

        let rows = TrashTree.rows(
            roots: [folder],
            children: [folder.url.path: [child]],
            expanded: [folder.url.path, child.url.path],
            maxDepth: 3
        )

        let depths = rows.map { $0.depth }
        #expect(rows.count == 4)
        #expect(depths.last == 3)
    }

    @Test("A file is never treated as expandable")
    func filesAreNotExpandable() {
        let file = makeItem("file.txt")

        let rows = TrashTree.rows(
            roots: [file],
            children: [file.url.path: [makeItem("child.txt")]],
            expanded: [file.url.path]
        )

        #expect(rows.count == 1)
        #expect(!rows[0].isExpanded)
    }

    @Test("The folder tree leaves out everything that is not a folder")
    func folderRowsKeepOnlyFolders() {
        let folder = makeItem("folder", directory: true)
        let app = makeItem("Demo.app", kind: .application)
        let file = makeItem("file.txt")

        let rows = TrashTree.rows(roots: [folder, app, file], children: [:], expanded: [], kind: .folder)

        #expect(rows.map { $0.item.name } == ["folder"])
    }

    @Test("An opened folder shows the folders inside it, not its files")
    func folderRowsShowNestedFoldersOnly() {
        let outer = makeItem("outer", directory: true)
        let inner = makeItem("inner", directory: true)
        let file = makeItem("photo.jpg")

        let rows = TrashTree.rows(
            roots: [outer],
            children: [outer.url.path: [inner, file]],
            expanded: [outer.url.path],
            kind: .folder
        )

        #expect(rows.map { $0.item.name } == ["outer", "inner"])
        #expect(rows.map { $0.depth } == [0, 1])
    }

    @Test("The folder tree keeps nesting to any depth")
    func folderRowsNest() {
        let outer = makeItem("outer", directory: true)
        let inner = makeItem("inner", directory: true)
        let leaf = makeItem("leaf", directory: true)

        let rows = TrashTree.rows(
            roots: [outer],
            children: [
                outer.url.path: [inner],
                inner.url.path: [leaf],
            ],
            expanded: [outer.url.path, inner.url.path],
            kind: .folder
        )

        #expect(rows.map { $0.item.name } == ["outer", "inner", "leaf"])
        #expect(rows.map { $0.depth } == [0, 1, 2])
    }

    @Test("An application inside a folder is not part of the folder tree")
    func folderRowsLeaveApplicationsOut() {
        let folder = makeItem("folder", directory: true)
        let app = makeItem("Demo.app", kind: .application)

        let rows = TrashTree.rows(
            roots: [folder],
            children: [folder.url.path: [app]],
            expanded: [folder.url.path],
            kind: .folder
        )

        #expect(rows.map { $0.item.name } == ["folder"])
    }

    @Test("The folder tree never recurses for ever, even with a symlink loop")
    func folderRowsAreDepthCapped() {
        let folder = makeItem("loop", directory: true)
        let child = makeItem("loop", directory: true)

        let rows = TrashTree.rows(
            roots: [folder],
            children: [folder.url.path: [child]],
            expanded: [folder.url.path, child.url.path],
            maxDepth: 2,
            kind: .folder
        )

        #expect(rows.count == 3)
        #expect(rows.map { $0.depth } == [0, 1, 2])
    }

    @Test("A kind filter narrows the items but keeps the folders")
    func rowsKeepTheFoldersUnderAKindFilter() {
        let folder = makeItem("folder", directory: true)
        let image = makeItem("photo.jpg", kind: .image)
        let text = makeItem("notes.txt", kind: .text)

        let rows = TrashTree.rows(
            roots: [image, text, folder],
            children: [:],
            expanded: [],
            kind: .image
        )

        #expect(rows.map { $0.item.name } == ["photo.jpg", "folder"])
    }

    @Test("An opened folder shows only the items of the kind that is being shown")
    func rowsFilterTheContentsOfAnOpenedFolder() {
        let folder = makeItem("folder", directory: true)
        let image = makeItem("photo.jpg", kind: .image)
        let text = makeItem("notes.txt", kind: .text)

        let rows = TrashTree.rows(
            roots: [folder],
            children: [folder.url.path: [image, text]],
            expanded: [folder.url.path],
            kind: .image
        )

        #expect(rows.map { $0.item.name } == ["folder", "photo.jpg"])
    }

    @Test("A folder that holds only files is still worth opening")
    func foldersWithOnlyFilesAreListed() {
        let folder = makeItem("folder", directory: true)
        let text = makeItem("notes.txt", kind: .text)

        #expect(TrashTree.isListed(folder, kind: .text))
        #expect(TrashTree.isListed(text, kind: .text))
        #expect(!TrashTree.isListed(text, kind: .image))
    }

    @Test("The folders come first in the tree")
    func foldersComeFirst() {
        let folder = makeItem("folder", directory: true)
        let other = makeItem("other", directory: true)
        let file = makeItem("notes.txt", kind: .text)
        let image = makeItem("photo.jpg", kind: .image)

        let ordered = TrashTree.foldersFirst([file, folder, image, other])

        #expect(ordered.map { $0.name } == ["folder", "other", "notes.txt", "photo.jpg"])
    }

    // MARK: Helpers

    private func makeItem(
        _ name: String,
        directory: Bool = false,
        kind: TrashItemKind? = nil
    ) -> TrashItem {
        let resolved = kind ?? (directory ? .folder : .text)
        return TrashItem(
            url: URL(fileURLWithPath: "/trash/\(name)"),
            locationID: "home",
            name: name,
            isDirectory: resolved == .folder || resolved == .application,
            isSymbolicLink: false,
            size: 1,
            fileCount: nil,
            deletedAt: Date(timeIntervalSince1970: 1_000),
            modifiedAt: nil,
            createdAt: nil,
            originalPath: nil,
            typeIdentifier: nil,
            kind: resolved
        )
    }
}

// MARK: - Inside a trashed folder

@Suite("Folder contents")
struct FolderContentsTests {

    @Test("The contents of a folder are read as items of their own")
    func readingContents() throws {
        let root = try makeFixture()

        let contents = try TrashScanner.contents(of: root, locationID: "home")

        let names = contents.map { $0.name }
        #expect(names.contains("photo.jpg"))
        #expect(names.contains("project"))
        // Finder's own bookkeeping is never interesting.
        #expect(!names.contains(".DS_Store"))
    }

    @Test("A folder's children carry the folder's trash location")
    func childrenInheritTheLocation() throws {
        let root = try makeFixture()

        let contents = try TrashScanner.contents(of: root, locationID: "external")

        #expect(!contents.isEmpty)
        #expect(contents.allSatisfy { $0.locationID == "external" })
    }

    @Test("A child folder is a folder, and a file is not")
    func kindsAreRead() throws {
        let root = try makeFixture()

        let contents = try TrashScanner.contents(of: root, locationID: "home")
        let project = contents.first { $0.name == "project" }
        let photo = contents.first { $0.name == "photo.jpg" }

        #expect(project?.isDirectory == true)
        #expect(project?.kind == .folder)
        #expect(photo?.isDirectory == false)
        #expect(photo?.size == 4)
    }

    @Test("Children carry no put-back path of their own")
    func childrenHaveNoPutBackPath() throws {
        let root = try makeFixture()

        let contents = try TrashScanner.contents(of: root, locationID: "home")
        let photo = contents.first { $0.name == "photo.jpg" }

        // macOS records a put-back entry for the trashed item, not for the files
        // inside it, so a child must not claim an original location.
        #expect(photo?.originalPath == nil)
    }

    @Test("A child inherits the folder's deletion date when it has none of its own")
    func childrenInheritTheDeletionDate() throws {
        let root = try makeFixture()
        let deleted = Date(timeIntervalSince1970: 1_234)

        let contents = try TrashScanner.contents(
            of: root,
            locationID: "home",
            deletedAt: deleted
        )

        // Every child was thrown away with its folder, so it carries that date.
        #expect(contents.allSatisfy { $0.deletedAt != nil })
    }

    // MARK: Helpers

    private func makeFixture() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("trashcontents-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: root.appendingPathComponent("photo.jpg"))
        try Data("hello".utf8).write(to: root.appendingPathComponent("notes.txt"))

        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("abcd".utf8).write(to: project.appendingPathComponent("a.txt"))

        try Data([0x00, 0x01]).write(to: root.appendingPathComponent(".DS_Store"))

        return root
    }
}

// MARK: - Check boxes

@Suite("Checked selection")
struct CheckedSelectionTests {

    let rows = ["a", "b", "c", "d", "e"]

    @Test("Ticking a box adds the row and leaves the other checked rows alone")
    func tickKeepsOtherRows() {
        let result = CheckedSelection.toggle(["a"], item: "c", anchor: "a", in: rows, extendsRange: false)
        #expect(result.selection == ["a", "c"])
        #expect(result.anchor == "c")
    }

    @Test("Ticking a checked box unticks it")
    func tickAgainRemoves() {
        let result = CheckedSelection.toggle(["a", "c"], item: "c", anchor: "c", in: rows, extendsRange: false)
        #expect(result.selection == ["a"])
        #expect(result.anchor == "c")
    }

    @Test("Shift-click checks the run from the last box that was clicked")
    func shiftClickExtendsFromAnchor() {
        let result = CheckedSelection.toggle(["b"], item: "e", anchor: "b", in: rows, extendsRange: true)
        #expect(result.selection == ["b", "c", "d", "e"])
        // The anchor stays put, so a second Shift-click extends from the same end.
        #expect(result.anchor == "b")
    }

    @Test("Shift-click upwards works too, and keeps rows checked outside the run")
    func shiftClickUpwards() {
        let result = CheckedSelection.toggle(["a", "d"], item: "b", anchor: "d", in: rows, extendsRange: true)
        #expect(result.selection == ["a", "b", "c", "d"])
    }

    @Test("Shift-click without an anchor, or with one no longer listed, is a plain tick")
    func shiftClickNeedsAFreshAnchor() {
        let noAnchor = CheckedSelection.toggle([], item: "c", anchor: nil, in: rows, extendsRange: true)
        #expect(noAnchor.selection == ["c"])
        #expect(noAnchor.anchor == "c")

        let stale = CheckedSelection.toggle(["a"], item: "c", anchor: "gone", in: rows, extendsRange: true)
        #expect(stale.selection == ["a", "c"])
    }

    @Test("The header box reads off, mixed or on")
    func headerState() {
        #expect(CheckedSelection.headerState(selection: [], rows: rows) == .off)
        #expect(CheckedSelection.headerState(selection: ["a"], rows: rows) == .mixed)
        #expect(CheckedSelection.headerState(selection: Set(rows), rows: rows) == .on)
        #expect(CheckedSelection.headerState(selection: ["a"], rows: []) == .off)
        // A checked row the list is not showing does not count towards "everything".
        #expect(CheckedSelection.headerState(selection: ["a", "hidden"], rows: ["b", "c"]) == .off)
    }

    @Test("The header box checks every row, then clears them all")
    func headerToggle() {
        #expect(CheckedSelection.headerToggle(selection: ["a"], rows: rows) == Set(rows))
        #expect(CheckedSelection.headerToggle(selection: Set(rows), rows: rows) == [])
        #expect(CheckedSelection.headerToggle(selection: ["hidden"], rows: []) == [])
    }
}
