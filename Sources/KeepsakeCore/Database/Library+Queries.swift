import Foundation
import GRDB

public struct LibraryStats: Sendable {
    public var photos = 0
    public var videos = 0
    public var bytes: Int64 = 0
    public var people = 0
    public var namedFaces = 0
    public var unnamedFaces = 0
    /// Piles of three or more unnamed faces: the ones worth the user's attention.
    public var unnamedGroups = 0
    public var withPlace = 0
    /// Source files that turned out to be exact copies of something already in the library.
    public var exactDuplicates = 0
    public var exactDuplicateBytes: Int64 = 0
    public var hidden = 0
    /// Photos and videos whose date is unknown, not counting hidden look-alikes.
    public var undated = 0
    public var total: Int { photos + videos }

    public init() {}
}

/// A face together with the photo it is in.
public struct FaceInPhoto: Identifiable, Sendable, Hashable {
    public var face: Face
    public var takenAt: Double?
    public var id: Int64 { face.id ?? 0 }

    public static func == (a: FaceInPhoto, b: FaceInPhoto) -> Bool {
        a.id == b.id && a.face.personId == b.face.personId && a.face.suggestedPersonId == b.face.suggestedPersonId && a.face.ignored == b.face.ignored
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One file in a source folder that needs the user's attention.
public struct SourceProblem: Identifiable, Sendable {
    public var id: Int64
    public var path: String
    public var status: SourceFileStatus
    public var error: String?
}

extension Library {
    public func stats() throws -> LibraryStats {
        try db.read { db in
            var s = LibraryStats()
            s.photos = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE mediaType = 'photo'") ?? 0
            s.videos = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE mediaType = 'video'") ?? 0
            s.bytes = try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(fileSize), 0) FROM asset") ?? 0
            s.people = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM person") ?? 0
            s.namedFaces = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM face WHERE personId IS NOT NULL") ?? 0
            s.unnamedFaces = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM face WHERE personId IS NULL AND NOT ignored AND clusterId IS NOT NULL") ?? 0
            s.unnamedGroups = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (SELECT clusterId FROM face WHERE personId IS NULL AND NOT ignored AND clusterId IS NOT NULL
                                      GROUP BY clusterId HAVING COUNT(*) >= 3)
                """) ?? 0
            s.withPlace = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE latitude IS NOT NULL") ?? 0
            s.exactDuplicates = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sourceFile WHERE status = 'duplicate'") ?? 0
            s.exactDuplicateBytes = try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(size), 0) FROM sourceFile WHERE status = 'duplicate'") ?? 0
            s.hidden = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE hidden") ?? 0
            s.undated = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE takenAt IS NULL AND NOT hidden") ?? 0
            return s
        }
    }

    private func facesInPhotos(_ db: Database, where clause: String, arguments: StatementArguments, order: String, limit: Int) throws -> [FaceInPhoto] {
        try Row.fetchAll(db, sql: """
            SELECT face.*, asset.takenAt AS assetTakenAt FROM face JOIN asset ON asset.id = face.assetId
            WHERE \(clause) ORDER BY \(order) LIMIT \(limit)
            """, arguments: arguments).map { FaceInPhoto(face: try Face(row: $0), takenAt: $0["assetTakenAt"]) }
    }

    /// Faces that carry this person's name, oldest photo first.
    public func faces(ofPerson personId: Int64, limit: Int = 20_000) throws -> [FaceInPhoto] {
        try db.read { try facesInPhotos($0, where: "face.personId = ? AND face.w > 0", arguments: [personId], order: "asset.takenAt, face.id", limit: limit) }
    }

    /// Faces Keepsake thinks are this person, most confident first.
    public func suggestions(forPerson personId: Int64, limit: Int = 5_000) throws -> [FaceInPhoto] {
        try db.read {
            try facesInPhotos($0, where: "face.suggestedPersonId = ? AND face.personId IS NULL AND NOT face.ignored", arguments: [personId],
                              order: "face.suggestedScore DESC", limit: limit)
        }
    }

    public func faces(inCluster clusterId: Int64, limit: Int = 5_000) throws -> [FaceInPhoto] {
        try db.read {
            try facesInPhotos($0, where: "face.clusterId = ? AND face.personId IS NULL AND NOT face.ignored", arguments: [clusterId],
                              order: "face.quality DESC", limit: limit)
        }
    }

    /// These faces, with their photos, as far as they are still unnamed and not set aside.
    public func waitingFaces(ids: [Int64]) throws -> [FaceInPhoto] {
        guard !ids.isEmpty else { return [] }
        return try db.read {
            try facesInPhotos($0, where: "face.id IN (\(Self.idList(ids))) AND face.personId IS NULL AND NOT face.ignored", arguments: [],
                              order: "face.quality DESC", limit: ids.count)
        }
    }

    /// Corrects when a photo was taken. The file itself is not changed or moved.
    public func setDate(assetId: Int64, takenAt: Double) throws {
        try setDates(assetIds: [assetId], takenAt: takenAt)
    }

    /// Gives several photos the same date, as the user knows it (a roll of scans from one summer).
    public func setDates(assetIds: [Int64], takenAt: Double) throws {
        guard !assetIds.isEmpty else { return }
        try db.write { db in
            try db.execute(sql: "UPDATE asset SET takenAt = ?, takenAtSource = 'manual' WHERE id IN (\(Self.idList(assetIds)))", arguments: [takenAt])
        }
    }

    /// The user accepts what the file name, folder or file timestamp suggested as these photos'
    /// dates. The suggestion is kept, so the photo can say where its date came from. Returns how
    /// many photos got a date.
    @discardableResult
    public func acceptSuggestedDates(assetIds: [Int64]) throws -> Int {
        guard !assetIds.isEmpty else { return 0 }
        return try db.write { db in
            try db.execute(sql: """
                UPDATE asset SET takenAt = suggestedTakenAt, takenAtSource = 'manual'
                WHERE id IN (\(Self.idList(assetIds))) AND suggestedTakenAt IS NOT NULL
                """)
            return db.changesCount
        }
    }

    /// The suggested date is wrong. The photo's date stays unknown, with nothing suggested.
    public func dismissSuggestedDates(assetIds: [Int64]) throws {
        guard !assetIds.isEmpty else { return }
        try db.write { db in
            try db.execute(sql: "UPDATE asset SET suggestedTakenAt = NULL, suggestedDateSource = NULL WHERE id IN (\(Self.idList(assetIds)))")
        }
    }

    /// A date read from the picture (printed on it, or the file's "last saved" date) is wrong:
    /// the photo's date becomes unknown, and the picture is not read for one again.
    public func forgetReadDates(assetIds: [Int64]) throws {
        guard !assetIds.isEmpty else { return }
        try db.write { db in
            try db.execute(sql: """
                UPDATE asset SET takenAt = NULL, takenAtSource = NULL, dateTextChecked = 1
                WHERE id IN (\(Self.idList(assetIds))) AND takenAtSource IN ('imprint', 'saved')
                """)
        }
    }

    /// How many photos (not counting hidden look-alikes) have an unknown date, a date read from
    /// a date printed on the picture, and only a "last saved" date.
    public func datesToCheck() throws -> (unknown: Int, printed: Int, saved: Int) {
        try db.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT SUM(takenAt IS NULL) AS unknown, SUM(takenAtSource = 'imprint') AS printed, SUM(takenAtSource = 'saved') AS saved
                FROM asset WHERE NOT hidden
                """)
            return (row?["unknown"] ?? 0, row?["printed"] ?? 0, row?["saved"] ?? 0)
        }
    }

    /// What some photos' dates are now, so a change to them can be undone.
    public struct DateSnapshot: Sendable {
        struct Entry: Sendable {
            var id: Int64
            var takenAt: Double?
            var source: String?
            var suggested: Double?
            var suggestedSource: String?
            var checked: Bool
        }
        let entries: [Entry]
        public var count: Int { entries.count }
    }

    public func dateSnapshot(assetIds: [Int64]) throws -> DateSnapshot {
        guard !assetIds.isEmpty else { return DateSnapshot(entries: []) }
        return try db.read { db in
            DateSnapshot(entries: try Row.fetchAll(db, sql: """
                SELECT id, takenAt, takenAtSource, suggestedTakenAt, suggestedDateSource, dateTextChecked FROM asset
                WHERE id IN (\(Self.idList(assetIds)))
                """).map {
                DateSnapshot.Entry(id: $0["id"], takenAt: $0["takenAt"], source: $0["takenAtSource"], suggested: $0["suggestedTakenAt"],
                                   suggestedSource: $0["suggestedDateSource"], checked: $0["dateTextChecked"])
            })
        }
    }

    public func restoreDates(_ snapshot: DateSnapshot) throws {
        try db.write { db in
            for e in snapshot.entries {
                try db.execute(sql: """
                    UPDATE asset SET takenAt = ?, takenAtSource = ?, suggestedTakenAt = ?, suggestedDateSource = ?, dateTextChecked = ? WHERE id = ?
                    """, arguments: [e.takenAt, e.source, e.suggested, e.suggestedSource, e.checked, e.id])
            }
        }
    }

    static func idList(_ ids: [Int64]) -> String { ids.map(String.init).joined(separator: ",") }

    /// Copies originals out of the library into a folder, for sharing or printing. Returns how many were written.
    @discardableResult
    public func export(assetIds: [Int64], to folder: URL) throws -> Int {
        let assets = try db.read { db in try assetIds.compactMap { try Asset.fetchOne(db, key: $0) } }
        var written = 0
        for asset in assets {
            var destination = folder.appendingPathComponent(asset.originalName)
            if FileManager.default.fileExists(atPath: destination.path) {
                let stem = (asset.originalName as NSString).deletingPathExtension, ext = (asset.originalName as NSString).pathExtension
                destination = folder.appendingPathComponent("\(stem)-\(asset.sha256.prefix(6))" + (ext.isEmpty ? "" : ".\(ext)"))
            }
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try FileManager.default.copyItem(at: url(for: asset), to: destination)
            chmod(destination.path, 0o644)   // library originals are read-only; exported copies shouldn't be
            written += 1
        }
        return written
    }

    public func asset(id: Int64) throws -> Asset? {
        try db.read { try Asset.fetchOne($0, key: id) }
    }

    public func people() throws -> [Person] {
        try db.read { try Person.fetchAll($0, sql: "SELECT * FROM person ORDER BY name COLLATE NOCASE") }
    }

    // MARK: Sources

    public func problems(inSource sourceId: Int64, limit: Int = 2_000) throws -> [SourceProblem] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, path, status, error FROM sourceFile WHERE sourceId = ? AND status IN ('error', 'unavailable', 'pending')
                ORDER BY status, path LIMIT ?
                """, arguments: [sourceId, limit]).map {
                SourceProblem(id: $0["id"], path: $0["path"], status: SourceFileStatus(rawValue: $0["status"]) ?? .error, error: $0["error"])
            }
        }
    }

    /// Stops watching a folder. Photos already imported from it stay in the library.
    public func removeSource(id: Int64) throws {
        try db.write { db in
            let assets = try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM sourceFile WHERE sourceId = ? AND assetId IS NOT NULL", arguments: [id])
            try db.execute(sql: "DELETE FROM source WHERE id = ?", arguments: [id])
            for assetId in assets { try SearchIndexer.reindex(db, assetId: assetId) }
        }
    }

    public func retryErrors(inSource sourceId: Int64? = nil) throws {
        try db.write { db in
            if let sourceId {
                try db.execute(sql: "UPDATE sourceFile SET status = 'pending', error = NULL WHERE status = 'error' AND sourceId = ?", arguments: [sourceId])
            } else {
                try db.execute(sql: "UPDATE sourceFile SET status = 'pending', error = NULL WHERE status = 'error'")
            }
        }
    }

    /// A line-by-line record of what happened to every file in a folder: the proof that
    /// everything is accounted for before anything is ever removed from the original place.
    public func writeAccountingReport(sourceId: Int64, to url: URL) throws {
        func quote(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["Original file,Size (bytes),Status,In library as,SHA-256,Note"]
        try db.read { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT sourceFile.path, sourceFile.size, sourceFile.status, sourceFile.sha256, sourceFile.error, asset.relPath
                FROM sourceFile LEFT JOIN asset ON asset.id = sourceFile.assetId WHERE sourceFile.sourceId = ? ORDER BY sourceFile.path
                """, arguments: [sourceId])
            while let row = try rows.next() {
                let status: String
                switch SourceFileStatus(rawValue: row["status"]) ?? .pending {
                case .imported: status = "In library (copied and verified)"
                case .duplicate: status = "In library (identical copy already there)"
                case .pending: status = "Waiting to be imported"
                case .error: status = "PROBLEM"
                case .missing: status = "No longer in the folder"
                case .unavailable: status = "NOT ON THIS MAC (online-only placeholder)"
                }
                lines.append([quote(row["path"]), String(row["size"] as Int64), quote(status), quote((row["relPath"] as String?) ?? ""),
                              (row["sha256"] as String?) ?? "", quote((row["error"] as String?) ?? "")].joined(separator: ","))
            }
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Verification

    /// Re-reads library files and checks each still matches its fingerprint.
    /// Returns the assets that failed (missing or changed).
    public func verifyOriginals(limit: Int? = nil, progress: (Int, Int) -> Bool = { _, _ in true }) throws -> [Asset] {
        // Originals that are online-only are skipped: checking them would download the whole library.
        // The cloud drive vouched for its copy before the local one was released.
        let assets = try db.read { try Asset.fetchAll($0, sql: "SELECT * FROM asset WHERE released = 0 ORDER BY COALESCE(verifiedAt, 0) LIMIT \(limit ?? -1)") }
        var failed: [Asset] = []
        for (index, asset) in assets.enumerated() {
            guard progress(index, assets.count) else { break }
            let ok = (try? Ingestor.sha256(of: url(for: asset))) == asset.sha256
            if ok {
                try db.write { try $0.execute(sql: "UPDATE asset SET verifiedAt = ? WHERE id = ?", arguments: [Date().timeIntervalSince1970, asset.id]) }
            } else {
                failed.append(asset)
            }
        }
        return failed
    }
}

// MARK: - Places

/// Photos gathered by town, with where to put the pin.
public struct PlaceCluster: Identifiable, Sendable, Hashable {
    public var country: String
    public var admin: String?
    public var city: String?
    public var latitude: Double
    public var longitude: Double
    public var count: Int
    public var id: String { "\(country)|\(admin ?? "")|\(city ?? "")" }
    public var title: String { city ?? admin ?? country }
    public var subtitle: String { [admin, country].compactMap { $0 }.filter { $0 != title }.joined(separator: ", ") }
}

extension Library {
    public func placeClusters() throws -> [PlaceCluster] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT country, admin, city, AVG(latitude) AS lat, AVG(longitude) AS lon, COUNT(*) AS n FROM asset
                WHERE hidden = 0 AND latitude IS NOT NULL AND country IS NOT NULL
                GROUP BY country, admin, city ORDER BY n DESC
                """).map { PlaceCluster(country: $0["country"], admin: $0["admin"], city: $0["city"], latitude: $0["lat"], longitude: $0["lon"], count: $0["n"]) }
        }
    }

    public func userPlaces() throws -> [UserPlace] {
        try db.read { try UserPlace.fetchAll($0, sql: "SELECT * FROM userPlace ORDER BY name COLLATE NOCASE") }
    }

    /// Gives a spot a name of the user's own ("Grandma's house"); photos taken within the radius become findable by it.
    public func addUserPlace(name: String, latitude: Double, longitude: Double, radiusMeters: Double) throws {
        try db.write { db in
            var place = UserPlace(name: name, latitude: latitude, longitude: longitude, radiusMeters: radiusMeters)
            try place.insert(db)
        }
        try reindexNear(latitude: latitude, longitude: longitude, radiusMeters: radiusMeters)
    }

    public func deleteUserPlace(_ place: UserPlace) throws {
        try db.write { try $0.execute(sql: "DELETE FROM userPlace WHERE id = ?", arguments: [place.id]) }
        try reindexNear(latitude: place.latitude, longitude: place.longitude, radiusMeters: place.radiusMeters)
    }

    private func reindexNear(latitude: Double, longitude: Double, radiusMeters: Double) throws {
        let degrees = radiusMeters / 111_000 * 1.5 + 0.001
        try db.write { db in
            let ids = try Int64.fetchAll(db, sql: "SELECT id FROM asset WHERE latitude BETWEEN ? AND ? AND longitude BETWEEN ? AND ?",
                                         arguments: [latitude - degrees, latitude + degrees, longitude - degrees * 2, longitude + degrees * 2])
            for id in ids { try SearchIndexer.reindex(db, assetId: id) }
        }
    }

    /// Names of the user's own places that contain a coordinate.
    public func userPlaceNames(latitude: Double, longitude: Double) throws -> [String] {
        try userPlaces().filter { Geo.distanceKm(latitude, longitude, $0.latitude, $0.longitude) * 1000 <= $0.radiusMeters }.map(\.name)
    }
}
