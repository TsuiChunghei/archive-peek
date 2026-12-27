import Foundation

/// Reads the contents of a trash folder into `TrashItem` values.
///
/// Metadata only: nothing is opened beyond the folder's own `.DS_Store`, and directory
/// sizes are left for `measure` so a first paint stays fast even with a huge trash.
public struct TrashScanner: Sendable {

    public struct Options: Sendable {
        /// Finder metadata files are never interesting to a user; they are always hidden.
        public var hidesFinderMetadata = true
        /// Read `ptbL`/`ptbN` put-back records from the folder's `.DS_Store`.
        public var readsPutBackMetadata = true
        /// Safety valve for pathological folders.
        public var maxItems = 50_000

        public init() {}
    }

    public var options: Options

    public init(options: Options = Options()) {
        self.options = options
    }

    public func scan(_ location: TrashLocation) throws -> [TrashItem] {
        let putBack = options.readsPutBackMetadata ? Self.putBackMap(in: location.url) : [:]
        let entries = try Self.entries(in: location.url)
        return Self.makeItems(
            entries: entries,
            locationID: location.id,
            putBack: putBack,
            inheritedDeletedAt: nil,
            maxItems: options.maxItems
        )
    }

    // MARK: - Inside a trashed folder

    /// The contents of a folder that sits inside the trash.
    ///
    /// The trash is not a flat pile: when macOS throws a folder away it keeps the
    /// folder and everything under it, so the structure the user sees when the Trash is
    /// opened is a tree. This reads one level of it, for the rows under an opened
    /// folder.
    ///
    /// The children carry no put-back record of their own — macOS records one per
    /// trashed item, not per file inside it — and they were thrown away with their
    /// parent, so they inherit the parent's deletion date.
    public static func contents(
        of url: URL,
        locationID: String,
        deletedAt: Date? = nil,
        maxItems: Int = 20_000
    ) throws -> [TrashItem] {
        let entries = try entries(in: url)
        return makeItems(
            entries: entries,
            locationID: locationID,
            putBack: [:],
            inheritedDeletedAt: deletedAt,
            maxItems: maxItems
        )
    }

    // MARK: - Reading

    /// The names in a folder, with the metadata keys the app needs.
    private static func entries(in url: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .isHiddenKey,
                    .fileSizeKey,
                    .addedToDirectoryDateKey,
                    .contentModificationDateKey,
                    .creationDateKey,
                    .contentTypeKey,
                ],
                options: []
            )
        } catch {
            throw TrashError.mapping(error, url: url)
        }
    }

    /// Turns a folder's contents into items.
    private static func makeItems(
        entries: [URL],
        locationID: String,
        putBack: [String: PutBackRecord],
        inheritedDeletedAt: Date?,
        maxItems: Int?
    ) -> [TrashItem] {
        var items: [TrashItem] = []
        items.reserveCapacity(entries.count)

        for url in entries {
            if let maxItems, items.count >= maxItems { break }

            let name = url.lastPathComponent
            if name == ".DS_Store" || name == ".localized" { continue }

            let values = try? url.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
                .addedToDirectoryDateKey,
                .contentModificationDateKey,
                .creationDateKey,
                .contentTypeKey,
            ])

            let isDirectory = values?.isDirectory ?? false
            let isSymbolicLink = values?.isSymbolicLink ?? false
            let classification = TrashItemClassifier.classify(url: url, isDirectory: isDirectory)

            items.append(
                TrashItem(
                    url: url,
                    locationID: locationID,
                    name: name,
                    isDirectory: isDirectory,
                    isSymbolicLink: isSymbolicLink,
                    size: isDirectory ? nil : values?.fileSize.map(UInt64.init),
                    fileCount: nil,
                    deletedAt: values?.addedToDirectoryDate ?? values?.contentModificationDate ?? inheritedDeletedAt,
                    modifiedAt: values?.contentModificationDate,
                    createdAt: values?.creationDate,
                    originalPath: putBack[name]?.originalPath,
                    typeIdentifier: classification.typeIdentifier,
                    kind: classification.kind
                )
            )
        }

        return items
    }

    // MARK: - Measurement

    /// Total logical size and file count underneath `url`, bounded so a folder with
    /// millions of files cannot stall the UI. `isPartial` reports that the cap was hit.
    public static func measure(
        _ url: URL,
        entryLimit: Int = 50_000
    ) -> (size: UInt64, files: Int, isPartial: Bool) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return (0, 0, false)
        }

        var size: UInt64 = 0
        var files = 0
        var seen = 0

        for case let child as URL in enumerator {
            seen += 1
            if seen > entryLimit { return (size, files, true) }
            guard let values = try? child.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let bytes = values.fileSize else { continue }
            size += UInt64(bytes)
            files += 1
        }

        return (size, files, false)
    }

    // MARK: - Put-back

    private static func putBackMap(in trashURL: URL) -> [String: PutBackRecord] {
        let store = trashURL.appendingPathComponent(".DS_Store")
        guard let data = try? Data(contentsOf: store) else { return [:] }
        var map: [String: PutBackRecord] = [:]
        for record in DSStoreReader.putBackRecords(from: data) {
            map[record.trashName] = record
        }
        return map
    }
}
