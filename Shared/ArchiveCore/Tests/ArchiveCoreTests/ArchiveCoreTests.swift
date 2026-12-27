import Foundation
import Testing
import SWCompression
@testable import ArchiveCore

// Uses Swift Testing rather than XCTest on purpose: XCTest ships with Xcode, and this
// package must stay runnable with just the Command Line Tools toolchain.

@Suite("ArchiveCore")
struct ArchiveCoreTests {

    // MARK: - Format detection

    @Test("ZIP is recognised from its magic bytes")
    func detectsZipByMagicBytes() {
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<4, with: Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(
            ArchiveFormatDetector().detect(header: header, fileName: "mystery.bin") == .zip
        )
    }

    @Test("GZIP is recognised from its magic bytes")
    func detectsGzipByMagicBytes() {
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<2, with: Data([0x1F, 0x8B]))
        #expect(
            ArchiveFormatDetector().detect(header: header, fileName: "mystery.bin") == .gzip
        )
    }

    @Test("TAR is recognised from the ustar magic at offset 257")
    func detectsTarByUstarMagic() {
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(257..<262, with: Data("ustar".utf8))
        #expect(
            ArchiveFormatDetector().detect(header: header, fileName: "mystery.bin") == .tar
        )
    }

    @Test("Extension fallback prefers compound suffixes")
    func extensionFallbackPrefersCompoundSuffix() {
        #expect(ArchiveFormatDetector.detectByExtension("a.tar.gz") == .tarGzip)
        #expect(ArchiveFormatDetector.detectByExtension("a.tgz") == .tarGzip)
        #expect(ArchiveFormatDetector.detectByExtension("a.tar.bz2") == .tarBzip2)
        #expect(ArchiveFormatDetector.detectByExtension("a.tar.xz") == .tarXZ)
        #expect(ArchiveFormatDetector.detectByExtension("a.zip") == .zip)
        #expect(ArchiveFormatDetector.detectByExtension("a.bin") == .unknown)
    }

    @Test("Extension fallback can be switched off")
    func extensionFallbackCanBeDisabled() {
        let header = Data(repeating: 0x41, count: 512)
        #expect(ArchiveFormatDetector().detect(header: header, fileName: "a.zip") == .zip)
        #expect(
            ArchiveFormatDetector().detect(header: header, fileName: "a.zip", useExtensionFallback: false)
                == .unknown
        )
    }

    // MARK: - Path hygiene

    @Test("Archive paths are normalised before use as tree keys")
    func pathNormalization() {
        #expect(ArchivePath.normalize("./foo/bar.txt") == "foo/bar.txt")
        #expect(ArchivePath.normalize("/absolute/path") == "absolute/path")
        #expect(ArchivePath.normalize("a//b///c") == "a/b/c")
        #expect(ArchivePath.normalize("../escape") == "escape")
        #expect(ArchivePath.normalize("win\\style\\path") == "win/style/path")
    }

    @Test("Compressor suffixes are stripped to guess a bare file name")
    func compressionSuffixStripping() {
        #expect(ArchivePath.strippingCompressionSuffix("report.tar.gz") == "report")
        #expect(ArchivePath.strippingCompressionSuffix("notes.txt.gz") == "notes.txt")
        #expect(ArchivePath.strippingCompressionSuffix("data") == "data")
    }

    // MARK: - Tree building

    @Test("Intermediate directories are synthesised and sizes rolled up")
    func treeBuilderSynthesizesIntermediateDirectories() {
        let entries = [
            ArchiveEntry(path: "src/main.swift", size: 100, kind: .file),
            ArchiveEntry(path: "src/util/helper.swift", size: 200, kind: .file),
            ArchiveEntry(path: "README.md", size: 10, kind: .file),
        ]

        let root = ArchiveTreeBuilder().build(entries: entries, rootName: "demo.zip")

        #expect(root.children.count == 2)
        #expect(root.fileCount == 3)
        #expect(root.cumulativeSize == 310)

        let src = root.children.first { $0.name == "src" }
        #expect(src?.isDirectory == true)
        #expect(src?.fileCount == 2)
        #expect(src?.cumulativeSize == 300)

        // Directories sort before files.
        #expect(root.children.first?.isDirectory == true)
    }

    @Test("A trailing slash marks an entry as a directory")
    func treeBuilderTreatsTrailingSlashAsDirectory() {
        let entries = [ArchiveEntry(path: "folder/", size: 0, kind: .file)]
        let root = ArchiveTreeBuilder().build(entries: entries, rootName: "a.tar")
        #expect(root.children.first?.isDirectory == true)
    }

    @Test("Duplicate file entries collapse into one node")
    func treeBuilderIgnoresDuplicateFileEntries() {
        let entries = [
            ArchiveEntry(path: "a.txt", size: 1, kind: .file),
            ArchiveEntry(path: "a.txt", size: 2, kind: .file),
        ]
        let root = ArchiveTreeBuilder().build(entries: entries, rootName: "a.tar")
        #expect(root.children.count == 1)
        #expect(root.cumulativeSize == 1)
    }

    // MARK: - End to end

    @Test("A .tar.gz round-trips through the inspector")
    func inspectTarGzipRoundTrip() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tarData = try makeTar(entries: [
            ("notes.txt", Data("hello archive".utf8)),
            ("nested/inner.txt", Data("inner".utf8)),
        ])
        let gzipped = try GzipArchive.archive(data: tarData)
        let file = directory.appendingPathComponent("bundle.tar.gz")
        try gzipped.write(to: file)

        let snapshot = try ArchiveInspector().inspect(fileAt: file)

        #expect(snapshot.format == .tarGzip)
        #expect(snapshot.totalEntryCount == 2)
        #expect(snapshot.root.fileCount == 2)
        #expect(snapshot.isTruncated == false)
        #expect(snapshot.totalUncompressedSize == 18)
    }

    @Test("A bare .gz is shown as a single entry")
    func inspectBareGzipShowsSingleEntry() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let payload = Data(String(repeating: "a", count: 4_096).utf8)
        let file = directory.appendingPathComponent("plain.gz")
        try GzipArchive.archive(data: payload).write(to: file)

        let snapshot = try ArchiveInspector().inspect(fileAt: file)

        #expect(snapshot.format == .gzip)
        #expect(snapshot.totalEntryCount == 1)
        #expect(snapshot.entries.first?.path == "plain")
        #expect(snapshot.totalUncompressedSize == 4_096)
    }

    @Test("Entry caps are reported rather than silently applied")
    func truncationIsReported() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tarData = try makeTar(entries: (0..<40).map { ("f\($0).txt", Data("x".utf8)) })
        let file = directory.appendingPathComponent("many.tar")
        try tarData.write(to: file)

        var options = InspectOptions()
        options.maxEntries = 7
        let snapshot = try ArchiveInspector(options: options).inspect(fileAt: file)

        #expect(snapshot.isTruncated)
        #expect(snapshot.entries.count == 7)
        #expect(snapshot.totalEntryCount == 40)
        #expect(snapshot.notes.isEmpty == false)
    }

    @Test("Unrecognised files fail with .unknownFormat")
    func unsupportedFormatThrows() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("thing.bin")
        try Data(repeating: 0x00, count: 1_024).write(to: file)

        #expect {
            _ = try ArchiveInspector().inspect(fileAt: file)
        } throws: { error in
            guard let error = error as? ArchiveInspectionError else { return false }
            if case .unknownFormat = error { return true }
            return false
        }
    }

    @Test("A missing file fails with .inaccessible")
    func missingFileThrowsInaccessible() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let missing = directory.appendingPathComponent("nope.zip")
        #expect(throws: ArchiveInspectionError.self) {
            _ = try ArchiveInspector().inspect(fileAt: missing)
        }
    }

    // MARK: - 7z

    @Test("7z is recognised from its magic bytes")
    func detectsSevenZipByMagicBytes() {
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<6, with: Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]))
        #expect(
            ArchiveFormatDetector().detect(header: header, fileName: "mystery.bin") == .sevenZip
        )
    }

    @Test("A real .7z lists its contents")
    func inspectSevenZipListsEntries() throws {
        let fixture = try sevenZipFixture()
        let snapshot = try ArchiveInspector().inspect(fileAt: fixture)

        #expect(snapshot.format == .sevenZip)
        #expect(snapshot.totalEntryCount > 0)
        #expect(snapshot.isTruncated == false)

        // The fixture holds `zh/中文文档.txt` and `zh/中文目录/内部文件.txt`, so the tree
        // must show a `zh` folder with two children — one of them itself a folder.
        #expect(snapshot.root.children.count == 1)
        let zh = try #require(snapshot.root.children.first)
        #expect(zh.name == "zh")
        #expect(zh.isDirectory)
        #expect(zh.children.count == 2)
        #expect(zh.fileCount == 2)

        let names = Set(zh.children.map(\.name))
        #expect(names.contains("中文文档.txt"))
        #expect(names.contains("中文目录"))
    }

    @Test("A file with a 7z extension but no 7z signature is reported as damaged")
    func fakeSevenZipThrowsCorrupt() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Long enough to pass the signature-header length check, so the failure comes from
        // the signature itself rather than from a truncated read.
        let file = directory.appendingPathComponent("fake.7z")
        try Data(repeating: 0x41, count: 4_096).write(to: file)

        #expect {
            _ = try ArchiveInspector().inspect(fileAt: file)
        } throws: { error in
            guard let error = error as? ArchiveInspectionError else { return false }
            if case .corrupt = error { return true }
            return false
        }
    }

    // MARK: - Reading a member

    @Test("A stored ZIP member is read back byte for byte")
    func readsStoredZipMember() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let payload = Data("hello archive".utf8)
        let file = directory.appendingPathComponent("bundle.zip")
        try ZipFixture.make([
            .init(name: "notes.txt", data: payload, method: 0),
            .init(name: "nested/inner.txt", data: Data("inner".utf8), method: 0),
        ]).write(to: file)

        let member = try ArchiveMemberReader().readMember(at: "notes.txt", in: file)
        #expect(member == payload)
    }

    @Test("A deflated ZIP member is inflated")
    func readsDeflatedZipMember() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let payload = Data(String(repeating: "compress me ", count: 500).utf8)
        let file = directory.appendingPathComponent("bundle.zip")
        try ZipFixture.make([
            .init(name: "big.txt", data: payload, method: 8),
        ]).write(to: file)

        let member = try ArchiveMemberReader().readMember(at: "big.txt", in: file)
        #expect(member == payload)
    }

    @Test("Only the member that was asked for is read")
    func readsOneZipMemberOutOfMany() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("bundle.zip")
        try ZipFixture.make((0..<40).map { index in
            .init(name: "file\(index).txt", data: Data("payload \(index)".utf8), method: 0)
        }).write(to: file)

        let member = try ArchiveMemberReader().readMember(at: "file7.txt", in: file)
        #expect(member == Data("payload 7".utf8))
    }

    @Test("A member of a TAR archive is read back")
    func readsTarMember() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tarData = try makeTar(entries: [
            ("notes.txt", Data("hello archive".utf8)),
            ("nested/inner.txt", Data("inner".utf8)),
        ])
        let file = directory.appendingPathComponent("bundle.tar")
        try tarData.write(to: file)

        let member = try ArchiveMemberReader().readMember(at: "nested/inner.txt", in: file)
        #expect(member == Data("inner".utf8))
    }

    @Test("A member inside a .tar.gz is read back")
    func readsMemberInsideTarGzip() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tarData = try makeTar(entries: [
            ("notes.txt", Data("hello archive".utf8)),
        ])
        let file = directory.appendingPathComponent("bundle.tar.gz")
        try GzipArchive.archive(data: tarData).write(to: file)

        let member = try ArchiveMemberReader().readMember(at: "notes.txt", in: file)
        #expect(member == Data("hello archive".utf8))
    }

    @Test("A member that is not in the archive is reported")
    func missingMemberThrows() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("bundle.zip")
        try ZipFixture.make([
            .init(name: "notes.txt", data: Data("hello".utf8), method: 0),
        ]).write(to: file)

        #expect {
            _ = try ArchiveMemberReader().readMember(at: "nope.txt", in: file)
        } throws: { error in
            guard let error = error as? ArchiveInspectionError else { return false }
            if case .memberNotFound = error { return true }
            return false
        }
    }

    @Test("A member bigger than the preview budget is refused")
    func oversizedMemberThrows() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("bundle.zip")
        try ZipFixture.make([
            .init(name: "big.bin", data: Data(repeating: 0x41, count: 4_096), method: 0),
        ]).write(to: file)

        var options = InspectOptions()
        options.maxMemberBytes = 1_024

        #expect {
            _ = try ArchiveMemberReader(options: options).readMember(at: "big.bin", in: file)
        } throws: { error in
            guard let error = error as? ArchiveInspectionError else { return false }
            if case .memberTooLarge = error { return true }
            return false
        }
    }

    @Test("An archive inside an archive is recognised by its bytes")
    func classifierRecognisesNestedArchive() throws {
        let nested = try ZipFixture.make([
            .init(name: "inner.txt", data: Data("inner".utf8), method: 0),
        ])

        #expect(ArchiveMemberClassifier.kind(forFileNamed: "bundle.zip", data: nested) == .archive)
        #expect(ArchiveMemberClassifier.kind(forFileNamed: "notes.txt", data: Data("hello".utf8)) == .text)
        #expect(ArchiveMemberClassifier.kind(forFileNamed: "picture.png", data: Data([0x89, 0x50])) == .image)
        #expect(ArchiveMemberClassifier.kind(forFileNamed: "blob.bin", data: Data([0x00, 0x01, 0x02])) == .binary)
    }

    // MARK: - Helpers

    /// The checked-in `Fixtures/sample.7z`, located relative to this source file so the
    /// package manifest needs no resource declaration.
    private func sevenZipFixture() throws -> URL {
        let here = URL(fileURLWithPath: #filePath)
        let url = here
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/sample.7z")
        #expect(FileManager.default.fileExists(atPath: url.path), "missing fixture at \(url.path)")
        return url
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeTar(entries: [(name: String, data: Data)]) throws -> Data {
        let tarEntries = entries.map { name, data -> TarEntry in
            TarEntry(info: TarEntryInfo(name: name, type: .regular), data: data)
        }
        return try TarContainer.create(from: tarEntries)
    }
}

/// Builds a ZIP container byte by byte.
///
/// SWCompression reads ZIP but does not write it, so the fixture is assembled straight
/// from the format: a local header and the data per entry, then the central directory,
/// then the end-of-central-directory record.
struct ZipFixture {

    struct Entry {
        let name: String
        let data: Data
        /// 0 = stored, 8 = deflated.
        let method: UInt16

        init(name: String, data: Data, method: UInt16 = 0) {
            self.name = name
            self.data = data
            self.method = method
        }
    }

    static func make(_ entries: [Entry]) throws -> Data {
        var output = Data()
        var central = Data()
        var count: UInt16 = 0

        for entry in entries {
            let name = Data(entry.name.utf8)
            let payload = entry.method == 8 ? try Deflate.compress(data: entry.data) : entry.data
            let crc = CRC32.checksum(entry.data)
            let offset = UInt32(output.count)

            // Local file header.
            output.append(littleEndian: UInt32(0x0403_4b50))
            output.append(littleEndian: UInt16(20))          // version needed
            output.append(littleEndian: UInt16(0))           // flags
            output.append(littleEndian: entry.method)
            output.append(littleEndian: UInt16(0))           // time
            output.append(littleEndian: UInt16(0))           // date
            output.append(littleEndian: crc)
            output.append(littleEndian: UInt32(payload.count))
            output.append(littleEndian: UInt32(entry.data.count))
            output.append(littleEndian: UInt16(name.count))
            output.append(littleEndian: UInt16(0))           // extra field length
            output.append(name)
            output.append(payload)

            // Central directory entry.
            central.append(littleEndian: UInt32(0x0201_4b50))
            central.append(littleEndian: UInt16(20))         // version made by
            central.append(littleEndian: UInt16(20))         // version needed
            central.append(littleEndian: UInt16(0))          // flags
            central.append(littleEndian: entry.method)
            central.append(littleEndian: UInt16(0))          // time
            central.append(littleEndian: UInt16(0))          // date
            central.append(littleEndian: crc)
            central.append(littleEndian: UInt32(payload.count))
            central.append(littleEndian: UInt32(entry.data.count))
            central.append(littleEndian: UInt16(name.count))
            central.append(littleEndian: UInt16(0))          // extra field length
            central.append(littleEndian: UInt16(0))          // comment length
            central.append(littleEndian: UInt16(0))          // disk number
            central.append(littleEndian: UInt16(0))          // internal attributes
            central.append(littleEndian: UInt32(0))          // external attributes
            central.append(littleEndian: offset)
            central.append(name)

            count += 1
        }

        let centralOffset = UInt32(output.count)
        output.append(central)

        // End of central directory.
        output.append(littleEndian: UInt32(0x0605_4b50))
        output.append(littleEndian: UInt16(0))               // disk number
        output.append(littleEndian: UInt16(0))               // disk with the directory
        output.append(littleEndian: count)
        output.append(littleEndian: count)
        output.append(littleEndian: UInt32(central.count))
        output.append(littleEndian: centralOffset)
        output.append(littleEndian: UInt16(0))               // comment length

        return output
    }
}

/// The CRC-32 that ZIP stores for every entry.
enum CRC32 {

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {

    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
