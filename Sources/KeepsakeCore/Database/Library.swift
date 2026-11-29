import Foundation
import GRDB

/// The single place all photos end up: a folder holding the originals, the catalog
/// database, thumbnails and face crops.
///
///     Keepsake Library/
///       Originals/2015/07/IMG_1234.jpg     the photos themselves, by year and month
///       Database/keepsake.sqlite           the catalog
///       Thumbnails/…                       small previews (can be rebuilt)
///       Faces/…                            face crops (can be rebuilt)
public final class Library: @unchecked Sendable {
    public let root: URL
    public let db: DatabasePool

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keepsake Library", isDirectory: true)
    }

    /// The library's own Originals folder. Originals live here unless they were given another home.
    public var legacyOriginalsURL: URL { root.appendingPathComponent("Originals", isDirectory: true) }

    private let originalsLock = NSLock()
    private var cachedOriginalsURL: URL?

    /// Where originals are kept. Usually inside the library; it can instead be a folder in a
    /// cloud drive or on another disk, so the photos themselves don't have to fit on this Mac.
    /// The catalog, thumbnails and face crops always stay with the library.
    public var originalsURL: URL {
        originalsLock.lock(); defer { originalsLock.unlock() }
        if let cached = cachedOriginalsURL { return cached }
        let url = setting("originalsPath").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? legacyOriginalsURL
        cachedOriginalsURL = url
        return url
    }

    /// Gives the originals a new home (nil puts them back inside the library). Files already
    /// in the old place are moved over gradually by the background worker.
    public func setOriginalsLocation(_ url: URL?) throws {
        if let url { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        setSetting("originalsPath", url?.standardizedFileURL.path)
        originalsLock.lock()
        cachedOriginalsURL = nil
        originalsLock.unlock()
    }

    public var originalsMoved: Bool { originalsURL.standardizedFileURL.path != legacyOriginalsURL.standardizedFileURL.path }

    /// True for folders managed by a cloud drive (OneDrive, Google Drive, Dropbox, iCloud Drive…),
    /// where files can be uploaded and then kept online-only.
    public static func isCloudFolder(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/Library/CloudStorage/") || path.hasPrefix(home + "/Library/Mobile Documents/")
    }

    public var originalsInCloud: Bool { Library.isCloudFolder(originalsURL) }

    /// Where a library path such as `Originals/2015/07/IMG_1234.jpg` belongs now.
    public func url(forRelPath relPath: String) -> URL {
        let prefix = "Originals/"
        return originalsURL.appendingPathComponent(relPath.hasPrefix(prefix) ? String(relPath.dropFirst(prefix.count)) : relPath)
    }
    public var thumbnailsURL: URL { root.appendingPathComponent("Thumbnails", isDirectory: true) }
    public var facesURL: URL { root.appendingPathComponent("Faces", isDirectory: true) }
    public var databaseURL: URL { root.appendingPathComponent("Database/keepsake.sqlite") }

    public init(root: URL) throws {
        self.root = root
        let fm = FileManager.default
        for dir in ["Originals", "Database", "Thumbnails", "Faces"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true)
        }
        var config = Configuration()
        config.busyMode = .timeout(30)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        db = try DatabasePool(path: root.appendingPathComponent("Database/keepsake.sqlite").path, configuration: config)
        try Library.migrator.migrate(db)
    }

    // MARK: Paths

    /// The original's file. While originals are being moved to a new home, one that hasn't
    /// gone over yet is still served from the old place: the old file is only removed after
    /// the new copy has been verified, so if it exists it is the one to trust.
    public func url(for asset: Asset) -> URL {
        let preferred = url(forRelPath: asset.relPath)
        guard originalsMoved else { return preferred }
        let legacy = root.appendingPathComponent(asset.relPath)
        return FileManager.default.fileExists(atPath: legacy.path) ? legacy : preferred
    }

    public func thumbnailURL(assetId: Int64) -> URL {
        thumbnailsURL.appendingPathComponent("\(assetId / 1000)/\(assetId).jpg")
    }

    public func faceChipURL(faceId: Int64) -> URL {
        facesURL.appendingPathComponent("\(faceId / 1000)/\(faceId).jpg")
    }

    // MARK: Settings

    public func setting(_ key: String) -> String? {
        try? db.read { try String.fetchOne($0, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key]) }
    }

    public func setSetting(_ key: String, _ value: String?) {
        try? db.write { db in
            if let value {
                try db.execute(sql: "INSERT INTO setting(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", arguments: [key, value])
            } else {
                try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [key])
            }
        }
    }

    public func boolSetting(_ key: String, default defaultValue: Bool) -> Bool {
        guard let value = setting(key) else { return defaultValue }
        return value == "1"
    }

    /// Free space on the volume holding the library, in bytes, counting what macOS says it can
    /// reclaim on demand (other apps' cached cloud files, local snapshots).
    public func freeSpace() -> Int64 {
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Space that is free on the library's volume this instant, with nothing reclaimed.
    public func freeSpaceNow() -> Int64 {
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return Int64(values?.volumeAvailableCapacity ?? 0)
    }

    // MARK: Schema

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "source") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("path", .text).notNull().unique()
                t.column("name", .text).notNull()
                t.column("addedAt", .double).notNull()
                t.column("lastScanAt", .double)
                t.column("enabled", .boolean).notNull().defaults(to: true)
                t.column("otherFileCount", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "asset") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("sha256", .text).notNull().unique()
                t.column("relPath", .text).notNull().unique()
                t.column("originalName", .text).notNull()
                t.column("fileSize", .integer).notNull()
                t.column("mediaType", .text).notNull()
                t.column("ext", .text).notNull()
                t.column("width", .integer)
                t.column("height", .integer)
                t.column("takenAt", .double).indexed()
                t.column("takenAtSource", .text)
                t.column("latitude", .double)
                t.column("longitude", .double)
                t.column("cameraMake", .text)
                t.column("cameraModel", .text)
                t.column("duration", .double)
                t.column("dhash", .integer).indexed()
                t.column("country", .text)
                t.column("admin", .text)
                t.column("city", .text)
                t.column("placeName", .text)
                t.column("geoSource", .text)
                t.column("geoEnriched", .boolean).notNull().defaults(to: false)
                t.column("importedAt", .double).notNull()
                t.column("verifiedAt", .double)
                t.column("analysisVersion", .integer).notNull().defaults(to: 0).indexed()
                t.column("analysisError", .text)
                t.column("faceCount", .integer).notNull().defaults(to: 0)
                t.column("hidden", .boolean).notNull().defaults(to: false)
                t.column("favorite", .boolean).notNull().defaults(to: false)
                t.column("note", .text)
                t.column("dupGroupId", .integer).indexed()
            }

            try db.create(table: "sourceFile") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("sourceId", .integer).notNull().references("source", onDelete: .cascade)
                t.column("path", .text).notNull().unique()
                t.column("size", .integer).notNull()
                t.column("mtime", .double).notNull()
                t.column("status", .text).notNull()
                t.column("sha256", .text).indexed()
                t.column("assetId", .integer).indexed().references("asset", onDelete: .setNull)
                t.column("error", .text)
                t.column("firstSeenAt", .double).notNull()
                t.column("processedAt", .double)
            }
            try db.create(index: "sourceFile_source_status", on: "sourceFile", columns: ["sourceId", "status"])
            try db.create(index: "sourceFile_status", on: "sourceFile", columns: ["status"])

            try db.create(table: "assetLabel") { t in
                t.column("assetId", .integer).notNull().references("asset", onDelete: .cascade)
                t.column("label", .text).notNull()
                t.column("confidence", .double).notNull()
                t.primaryKey(["assetId", "label"])
            }
            try db.create(index: "assetLabel_label", on: "assetLabel", columns: ["label"])

            try db.create(table: "person") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique().collate(.nocase)
                t.column("aliases", .text)
                t.column("birthDate", .text)
                t.column("coverFaceId", .integer)
                t.column("createdAt", .double).notNull()
            }

            try db.create(table: "face") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("assetId", .integer).notNull().indexed().references("asset", onDelete: .cascade)
                t.column("x", .double).notNull()
                t.column("y", .double).notNull()
                t.column("w", .double).notNull()
                t.column("h", .double).notNull()
                t.column("detScore", .double).notNull()
                t.column("quality", .double).notNull()
                t.column("embedding", .blob).notNull()
                t.column("personId", .integer).indexed().references("person", onDelete: .setNull)
                t.column("assignSource", .text)
                t.column("assignScore", .double)
                t.column("suggestedPersonId", .integer).indexed().references("person", onDelete: .setNull)
                t.column("suggestedScore", .double)
                t.column("clusterId", .integer).indexed()
                t.column("ignored", .boolean).notNull().defaults(to: false)
            }

            try db.create(table: "faceRejection") { t in
                t.column("faceId", .integer).notNull().references("face", onDelete: .cascade)
                t.column("personId", .integer).notNull().references("person", onDelete: .cascade)
                t.primaryKey(["faceId", "personId"])
            }

            try db.create(table: "userPlace") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("latitude", .double).notNull()
                t.column("longitude", .double).notNull()
                t.column("radiusMeters", .double).notNull()
            }

            try db.create(table: "placeCache") { t in
                t.primaryKey("cell", .text)
                t.column("json", .text).notNull()
                t.column("fetchedAt", .double).notNull()
            }

            try db.create(table: "album") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("query", .text)
                t.column("createdAt", .double).notNull()
            }
            try db.create(table: "albumAsset") { t in
                t.column("albumId", .integer).notNull().references("album", onDelete: .cascade)
                t.column("assetId", .integer).notNull().references("asset", onDelete: .cascade)
                t.primaryKey(["albumId", "assetId"])
            }

            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }

            try db.create(virtualTable: "assetSearch", using: FTS5()) { t in
                t.tokenizer = .porter(wrapping: .unicode61())
                t.column("people")
                t.column("places")
                t.column("labels")
                t.column("paths")
                t.column("notes")
            }
        }

        migrator.registerMigration("v2-scan-error") { db in
            try db.alter(table: "source") { t in
                t.add(column: "scanError", .text)
            }
        }

        migrator.registerMigration("v3-released-originals") { db in
            try db.alter(table: "asset") { t in
                t.add(column: "released", .boolean).notNull().defaults(to: false)
            }
        }

        // A face row is heavy (it carries the 2 KB fingerprint), so counting a person's faces by
        // reading the rows gets slow as the library grows: 4.5 s for the people list at 85,000
        // photos. These indexes hold everything those counts need, so the rows are never read
        // (0.1 s). They replace the plain person and suggestion indexes.
        migrator.registerMigration("v4-face-count-indexes") { db in
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS face_person_cover ON face(personId, assetId, assignSource, quality, w);
                CREATE INDEX IF NOT EXISTS face_suggestion_cover ON face(suggestedPersonId, personId, ignored);
                DROP INDEX IF EXISTS face_on_personId;
                DROP INDEX IF EXISTS face_on_suggestedPersonId;
                """)
        }

        // A date guessed from a file name, a folder name or the file's own timestamp is no longer
        // taken as the photo's date. It becomes a suggestion, and the date stays unknown until the
        // user accepts it (or a date printed on the picture is found).
        migrator.registerMigration("v5-suggested-dates") { db in
            try db.alter(table: "asset") { t in
                t.add(column: "suggestedTakenAt", .double)
                t.add(column: "suggestedDateSource", .text)
                t.add(column: "dateTextChecked", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: """
                UPDATE asset SET suggestedTakenAt = takenAt, suggestedDateSource = takenAtSource, takenAt = NULL, takenAtSource = NULL
                WHERE takenAtSource IN ('filename', 'folder', 'fileDate')
                """)
        }

        return migrator
    }
}
