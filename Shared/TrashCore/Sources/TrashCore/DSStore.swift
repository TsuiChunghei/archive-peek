import Foundation

/// One record read out of a Finder `.DS_Store` file.
public struct DSStoreRecord: Sendable, Hashable {
    /// The file this record describes (`.` for the directory itself).
    public let fileName: String
    /// Four-character property code, e.g. `Iloc`, `ptbL`, `ptbN`.
    public let tag: String
    /// Four-character data type code, e.g. `ustr`, `blob`, `long`.
    public let dataType: String
    public let value: DSStoreValue
}

public enum DSStoreValue: Sendable, Hashable {
    case boolean(Bool)
    case number(UInt32)
    case fourCharCode(String)
    case string(String)
    case data(Data)
    case wide(UInt64)
    case date(Date)
}

/// Result of reading a `.DS_Store`. Parsing never throws: a truncated or hostile file
/// yields whatever was decoded before the problem, plus a description of it. Losing one
/// odd record must not cost us every put-back path in the file.
public struct DSStoreParseResult: Sendable {
    public let records: [DSStoreRecord]
    public let isComplete: Bool
    public let failure: String?

    public init(records: [DSStoreRecord], isComplete: Bool, failure: String?) {
        self.records = records
        self.isComplete = isComplete
        self.failure = failure
    }
}

/// Reader for the Finder "Desktop Services Store" (`Bud1`) container.
///
/// The format is undocumented by Apple; this follows Wim Lewis's reverse-engineered
/// `DSStoreFormat.pod` and the bounds-checked reader in the `trash-core` crate:
///
/// * 4-byte `00 00 00 01` prefix, magic `Bud1`, then the buddy-allocator header
/// * the root block holds the block-address table and a table of contents
/// * the `DSDB` entry points at a master block naming the B-tree root
/// * B-tree nodes hold records: name (UTF-16BE), 4-char tag, 4-char type, value
///
/// Every read is bounds-checked and the node walk is cycle-guarded, so a corrupt or
/// malicious file can never crash or hang the caller.
public enum DSStoreReader {

    private static let headerLength = 36
    private static let macEpochOffset: TimeInterval = 2_082_844_800 // 1904-01-01 → 1970-01-01

    public static func readRecords(from data: Data) -> DSStoreParseResult {
        let bytes = [UInt8](data)
        var failure: String?

        guard bytes.count >= headerLength else {
            return DSStoreParseResult(
                records: [],
                isComplete: false,
                failure: "truncated header (\(bytes.count) bytes, need \(headerLength))"
            )
        }

        var head = ByteCursor(bytes)
        guard let word0 = head.u32(), let magic = head.fourCC(), magic == "Bud1", word0 == 1 else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "bad magic (not a Bud1 store)")
        }
        guard let rootOffset = head.u32(),
              let rootSize = head.u32(),
              let rootOffsetCopy = head.u32() else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "truncated header")
        }
        guard rootOffset == rootOffsetCopy else {
            return DSStoreParseResult(
                records: [],
                isComplete: false,
                failure: "root offsets disagree (\(rootOffset) vs \(rootOffsetCopy))"
            )
        }

        guard let rootBlock = blockSlice(bytes, offset: rootOffset, size: rootSize) else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "root block out of bounds")
        }

        var root = ByteCursor(rootBlock)
        guard let offsetCount = root.u32() else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "no offset table")
        }
        _ = root.u32() // guard copy of the count

        let count = Int(offsetCount)
        guard count <= rootBlock.count / 4 else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "offset table count out of bounds")
        }

        // The on-disk table is padded up to a multiple of 256 entries.
        let padded = ((count + 255) / 256) * 256
        var offsets: [UInt32] = []
        offsets.reserveCapacity(count)
        for index in 0..<padded {
            guard let entry = root.u32() else {
                return DSStoreParseResult(records: [], isComplete: false, failure: "offset table truncated")
            }
            if index < count { offsets.append(entry) }
        }

        guard let tocCount = root.u32() else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "no table of contents")
        }
        var dsdbID: UInt32?
        for _ in 0..<Int(tocCount) {
            guard let nameLength = root.u8(),
                  let name = root.take(Int(nameLength)),
                  let blockID = root.u32() else {
                return DSStoreParseResult(records: [], isComplete: false, failure: "table of contents truncated")
            }
            if String(decoding: name, as: UTF8.self) == "DSDB" { dsdbID = blockID }
        }

        guard let dsdbID else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "no DSDB B-tree entry")
        }
        guard let masterBlock = blockSlice(bytes, offsets: offsets, id: dsdbID) else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "DSDB master block out of bounds")
        }

        var master = ByteCursor(masterBlock)
        guard let rootNode = master.u32() else {
            return DSStoreParseResult(records: [], isComplete: false, failure: "DSDB master block truncated")
        }
        _ = master.u32() // levels
        _ = master.u32() // record count
        let nodeCount = Int(master.u32() ?? 0)

        var records: [DSStoreRecord] = []
        var visited = Set<UInt32>()
        var stack = [rootNode]
        let budget = max(nodeCount * 2, 1024)

        while let node = stack.popLast() {
            guard visited.insert(node).inserted else { continue }
            guard visited.count <= budget else {
                failure = "node budget exceeded"
                break
            }
            guard let block = blockSlice(bytes, offsets: offsets, id: node) else {
                failure = "node \(node) out of bounds"
                break
            }

            var cursor = ByteCursor(block)
            guard let nextNode = cursor.u32(), let recordCount = cursor.u32() else {
                failure = "node \(node) header truncated"
                break
            }

            var nodeFailed = false
            for _ in 0..<Int(recordCount) {
                // An internal node interleaves a child pointer before each record.
                if nextNode != 0 {
                    guard let child = cursor.u32() else {
                        nodeFailed = true
                        break
                    }
                    stack.append(child)
                }
                switch readRecord(&cursor) {
                case .success(let record):
                    records.append(record)
                case .failure(let reason):
                    failure = reason.reason
                    nodeFailed = true
                }
                if nodeFailed { break }
            }
            if nodeFailed { break }
            if nextNode != 0 { stack.append(nextNode) }
        }

        return DSStoreParseResult(records: records, isComplete: failure == nil, failure: failure)
    }

    // MARK: - Records

    private static func readRecord(_ cursor: inout ByteCursor) -> Result<DSStoreRecord, ParseFailure> {
        guard let nameLength = cursor.u32(), let nameBytes = cursor.take(Int(nameLength) * 2) else {
            return fail("record name truncated")
        }
        guard let tag = cursor.fourCC(), let dataType = cursor.fourCC() else {
            return fail("record header truncated")
        }

        let value: DSStoreValue
        switch dataType {
        case "bool":
            guard let raw = cursor.u8() else { return fail("bool value truncated") }
            value = .boolean(raw != 0)
        case "long", "shor":
            guard let raw = cursor.u32() else { return fail("\(dataType) value truncated") }
            value = .number(raw)
        case "type":
            guard let raw = cursor.fourCC() else { return fail("type value truncated") }
            value = .fourCharCode(raw)
        case "blob":
            guard let length = cursor.u32(), let payload = cursor.take(Int(length)) else {
                return fail("blob value truncated")
            }
            value = .data(Data(payload))
        case "ustr":
            guard let length = cursor.u32(), let payload = cursor.take(Int(length) * 2) else {
                return fail("ustr value truncated")
            }
            value = .string(decodeUTF16BE(payload))
        case "comp":
            guard let raw = cursor.u64() else { return fail("comp value truncated") }
            value = .wide(raw)
        case "dutc":
            guard let raw = cursor.u64() else { return fail("dutc value truncated") }
            let seconds = Double(raw) / 65_536.0 - macEpochOffset
            value = .date(Date(timeIntervalSince1970: seconds))
        default:
            return fail("unknown data type \(dataType)")
        }

        return .success(
            DSStoreRecord(
                fileName: decodeUTF16BE(nameBytes),
                tag: tag,
                dataType: dataType,
                value: value
            )
        )
    }

    /// Why a single record could not be decoded. A parse stops at the first one, keeping
    /// whatever was read before it.
    struct ParseFailure: Error, Sendable {
        let reason: String
    }

    private static func fail<Value>(_ reason: String) -> Result<Value, ParseFailure> {
        .failure(ParseFailure(reason: reason))
    }

    // MARK: - Blocks

    /// Stored offsets skip the 4-byte `00 00 00 01` prefix, so a stored offset `o`
    /// maps to file position `o + 4`.
    private static func blockSlice(_ bytes: [UInt8], offset: UInt32, size: UInt32) -> ArraySlice<UInt8>? {
        let start = Int(offset) + 4
        let end = start + Int(size)
        guard start >= 0, end >= start, end <= bytes.count else { return nil }
        return bytes[start..<end]
    }

    /// The offset-table entry packs the block's offset in its high bits and the base-2
    /// log of its size in the low 5 bits.
    private static func blockSlice(_ bytes: [UInt8], offsets: [UInt32], id: UInt32) -> ArraySlice<UInt8>? {
        guard Int(id) < offsets.count else { return nil }
        let address = offsets[Int(id)]
        return blockSlice(bytes, offset: address & ~0x1F, size: UInt32(1) << (address & 0x1F))
    }

    static func decodeUTF16BE(_ bytes: ArraySlice<UInt8>) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var index = bytes.startIndex
        while index + 1 < bytes.endIndex {
            let high = UInt16(bytes[index])
            let low = UInt16(bytes[index + 1])
            units.append((high << 8) | low)
            index += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}

// MARK: - Put-back metadata

/// Where a trashed item came from, recovered from a Trash folder's `.DS_Store`.
///
/// macOS records the original location nowhere else: there is no sidecar file, no
/// extended attribute and no public API. Many items legitimately have no record
/// (`rm` and non-Finder deletes never write one), so a missing record is normal.
public struct PutBackRecord: Sendable, Hashable {
    /// The item's current name inside the Trash (the `.DS_Store` record key).
    public let trashName: String
    /// `ptbN` — the original filename at deletion time.
    public let originalName: String?
    /// `ptbL` — the original parent directory, verbatim (APFS firmlink form).
    public let originalLocation: String?

    /// `ptbL` + `ptbN` with the firmlink prefix normalised to a user-visible path.
    public var originalPath: String? {
        guard let originalLocation, let originalName else { return nil }
        let directory = Self.normalizeFirmlink(originalLocation)
        return directory.hasSuffix("/") ? directory + originalName : directory + "/" + originalName
    }

    static func normalizeFirmlink(_ location: String) -> String {
        var trimmed = location
        if trimmed.hasPrefix("/") { trimmed.removeFirst() }
        let prefix = "System/Volumes/Data/"
        if trimmed.hasPrefix(prefix) { trimmed.removeFirst(prefix.count) }
        return "/" + trimmed
    }
}

extension DSStoreReader {
    /// Every put-back record in a Trash `.DS_Store`, sorted by the item's current name.
    public static func putBackRecords(from data: Data) -> [PutBackRecord] {
        var names: [String: String] = [:]
        var locations: [String: String] = [:]

        for record in readRecords(from: data).records {
            guard case .string(let text) = record.value else { continue }
            switch record.tag {
            case "ptbN": names[record.fileName] = text
            case "ptbL": locations[record.fileName] = text
            default: break
            }
        }

        let keys = Set(names.keys).union(locations.keys)
        return keys.sorted().map { key in
            PutBackRecord(trashName: key, originalName: names[key], originalLocation: locations[key])
        }
    }
}

// MARK: - Cursor

/// Bounds-checked big-endian cursor over a byte slice.
struct ByteCursor {
    private let bytes: ArraySlice<UInt8>
    private var position: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        self.position = bytes.startIndex
    }

    init(_ bytes: [UInt8]) {
        self.init(bytes[...])
    }

    mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
        guard count >= 0 else { return nil }
        let end = position + count
        guard end >= position, end <= bytes.endIndex else { return nil }
        defer { position = end }
        return bytes[position..<end]
    }

    mutating func u8() -> UInt8? { take(1)?.first }

    mutating func u32() -> UInt32? {
        guard let slice = take(4) else { return nil }
        var value: UInt32 = 0
        for byte in slice { value = (value << 8) | UInt32(byte) }
        return value
    }

    mutating func u64() -> UInt64? {
        guard let slice = take(8) else { return nil }
        var value: UInt64 = 0
        for byte in slice { value = (value << 8) | UInt64(byte) }
        return value
    }

    mutating func fourCC() -> String? {
        guard let slice = take(4) else { return nil }
        return String(decoding: slice, as: UTF8.self)
    }
}
