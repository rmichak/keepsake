import Foundation
import GRDB

/// A pile of unnamed faces that look like the same person.
public struct FaceCluster: Identifiable, Sendable, Hashable {
    public var id: Int64
    public var count: Int
    /// A few of the clearest faces, to show as a preview.
    public var sampleFaceIds: [Int64]
    /// Every face in the pile when it was listed. Naming or setting the pile aside acts on these,
    /// not on whatever carries the pile's number later: regrouping in the background renumbers piles.
    public var faceIds: [Int64]
    /// Who Keepsake thinks this might be, if anyone.
    public var suggestedPersonId: Int64?
    public var suggestedName: String?
}

public struct PersonSummary: Identifiable, Sendable, Hashable {
    public var person: Person
    public var faceCount: Int
    public var photoCount: Int
    /// Faces Keepsake thinks are this person and wants confirmed.
    public var suggestionCount: Int
    public var coverFaceId: Int64?
    public var firstYear: Int?
    public var lastYear: Int?
    public var id: Int64 { person.id ?? 0 }
}

/// Everything the user can do to teach Keepsake who is who.
public struct PeopleStore: Sendable {
    let library: Library

    public init(library: Library) { self.library = library }

    // MARK: People

    @discardableResult
    public func person(named name: String, birthDate: String? = nil) throws -> Person {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KeepsakeError.message("A name is needed.") }
        return try library.db.write { db in
            if var existing = try Person.fetchOne(db, sql: "SELECT * FROM person WHERE name = ? COLLATE NOCASE", arguments: [trimmed]) {
                if let birthDate, existing.birthDate == nil {
                    existing.birthDate = birthDate
                    try existing.update(db)
                }
                return existing
            }
            var person = Person(name: trimmed, birthDate: birthDate)
            try person.insert(db)
            return person
        }
    }

    public func update(_ person: Person) throws {
        try library.db.write { db in
            try person.update(db)
            try reindexAssets(db, ofPerson: person.id!)
        }
    }

    /// Removes the person; their faces go back to being unnamed.
    public func delete(personId: Int64) throws {
        try library.db.write { db in
            let assets = try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM face WHERE personId = ?", arguments: [personId])
            try db.execute(sql: "UPDATE face SET personId = NULL, assignSource = NULL, assignScore = NULL WHERE personId = ?", arguments: [personId])
            try db.execute(sql: "DELETE FROM person WHERE id = ?", arguments: [personId])
            for id in assets { try SearchIndexer.reindex(db, assetId: id) }
        }
    }

    /// Folds one person into another (the same person was named twice).
    public func merge(personId source: Int64, into target: Int64) throws {
        guard source != target else { return }
        try library.db.write { db in
            let assets = try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM face WHERE personId = ?", arguments: [source])
            try db.execute(sql: "UPDATE face SET personId = ? WHERE personId = ?", arguments: [target, source])
            try db.execute(sql: "UPDATE face SET suggestedPersonId = ? WHERE suggestedPersonId = ?", arguments: [target, source])
            try db.execute(sql: "UPDATE OR IGNORE faceRejection SET personId = ? WHERE personId = ?", arguments: [target, source])
            try db.execute(sql: "DELETE FROM person WHERE id = ?", arguments: [source])
            for id in assets { try SearchIndexer.reindex(db, assetId: id) }
        }
    }

    public func summaries() throws -> [PersonSummary] {
        try library.db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT person.*,
                    (SELECT COUNT(*) FROM face WHERE face.personId = person.id) AS faceCount,
                    (SELECT COUNT(DISTINCT assetId) FROM face WHERE face.personId = person.id) AS photoCount,
                    (SELECT COUNT(*) FROM face WHERE face.suggestedPersonId = person.id AND face.personId IS NULL AND NOT face.ignored) AS suggestionCount,
                    (SELECT id FROM face WHERE face.personId = person.id AND face.w > 0 ORDER BY (assignSource != 'auto') DESC, quality DESC LIMIT 1) AS bestFace,
                    (SELECT MIN(asset.takenAt) FROM face JOIN asset ON asset.id = face.assetId WHERE face.personId = person.id) AS firstTaken,
                    (SELECT MAX(asset.takenAt) FROM face JOIN asset ON asset.id = face.assetId WHERE face.personId = person.id) AS lastTaken
                FROM person ORDER BY faceCount DESC, name COLLATE NOCASE
                """)
            return try rows.map { row in
                let person = try Person(row: row)
                return PersonSummary(
                    person: person, faceCount: row["faceCount"], photoCount: row["photoCount"], suggestionCount: row["suggestionCount"],
                    coverFaceId: person.coverFaceId ?? row["bestFace"],
                    firstYear: (row["firstTaken"] as Double?).map { WallClock.components($0).year },
                    lastYear: (row["lastTaken"] as Double?).map { WallClock.components($0).year })
            }
        }
    }

    // MARK: Naming faces

    /// The user says these faces are this person. They become examples for recognition.
    public func assign(faceIds: [Int64], to personId: Int64, source: FaceAssignSource = .manual) throws {
        guard !faceIds.isEmpty else { return }
        try library.db.write { db in try assign(db, faceIds: faceIds, to: personId, source: source) }
    }

    private func assign(_ db: Database, faceIds: [Int64], to personId: Int64, source: FaceAssignSource) throws {
        guard !faceIds.isEmpty else { return }
        let list = faceIds.map(String.init).joined(separator: ",")
        let previous = try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM face WHERE id IN (\(list))")
        try db.execute(sql: """
            UPDATE face SET personId = ?, assignSource = ?, assignScore = NULL, suggestedPersonId = NULL, suggestedScore = NULL,
                clusterId = NULL, ignored = 0 WHERE id IN (\(list))
            """, arguments: [personId, source.rawValue])
        try db.execute(sql: "DELETE FROM faceRejection WHERE personId = ? AND faceId IN (\(list))", arguments: [personId])
        for id in previous { try SearchIndexer.reindex(db, assetId: id) }
    }

    /// Says someone is in a photo even though no face was found for them (turned away, too small, hidden).
    /// The photo then turns up in searches for that person. It teaches recognition nothing.
    public func tag(assetId: Int64, personId: Int64) throws {
        try library.db.write { db in
            let already = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM face WHERE assetId = ? AND personId = ?", arguments: [assetId, personId]) ?? 0
            guard already == 0 else { return }
            var face = Face(id: nil, assetId: assetId, x: 0, y: 0, w: 0, h: 0, detScore: 0, quality: 0, embedding: Data(),
                            personId: personId, assignSource: .manual, assignScore: nil, suggestedPersonId: nil, suggestedScore: nil,
                            clusterId: nil, ignored: false)
            try face.insert(db)
            try SearchIndexer.reindex(db, assetId: assetId)
        }
    }

    /// Removes a tag made with `tag(assetId:personId:)`.
    public func removeTag(faceId: Int64) throws {
        try library.db.write { db in
            guard let assetId = try Int64.fetchOne(db, sql: "SELECT assetId FROM face WHERE id = ? AND w = 0", arguments: [faceId]) else { return }
            try db.execute(sql: "DELETE FROM face WHERE id = ?", arguments: [faceId])
            try SearchIndexer.reindex(db, assetId: assetId)
        }
    }

    /// The user says these faces are NOT this person. Remembered permanently, so recognition
    /// never puts that name on them again. A name added by hand with no face behind it is simply removed.
    public func reject(faceIds: [Int64], personId: Int64) throws {
        guard !faceIds.isEmpty else { return }
        try library.db.write { db in try reject(db, faceIds: faceIds, personId: personId) }
    }

    /// "These aren't this person, they're that one." The first name is remembered as wrong
    /// and the faces become examples of the right person.
    public func move(faceIds: [Int64], from personId: Int64, to otherId: Int64) throws {
        guard !faceIds.isEmpty, personId != otherId else { return }
        try library.db.write { db in
            let list = faceIds.map(String.init).joined(separator: ",")
            // Only the faces that really carry (or were suggested for) the first name.
            let ids = try Int64.fetchAll(db, sql: """
                SELECT id FROM face WHERE id IN (\(list)) AND w > 0 AND (personId = ? OR (personId IS NULL AND suggestedPersonId = ?))
                """, arguments: [personId, personId])
            try reject(db, faceIds: faceIds, personId: personId)
            try assign(db, faceIds: ids, to: otherId, source: .manual)
        }
    }

    /// How some faces were named, taken just before a change so the change can be undone.
    public struct NamingSnapshot: Sendable {
        let faces: [Face]
        let rejections: [FaceRejection]
        let covers: [Int64: Int64]   // person id → cover face id, for covers among these faces
        public var count: Int { faces.count }
    }

    public func snapshot(faceIds: [Int64]) throws -> NamingSnapshot {
        let list = faceIds.map(String.init).joined(separator: ",")
        guard !faceIds.isEmpty else { return NamingSnapshot(faces: [], rejections: [], covers: [:]) }
        return try library.db.read { db in
            let covers = try Row.fetchAll(db, sql: "SELECT id, coverFaceId FROM person WHERE coverFaceId IN (\(list))")
            return NamingSnapshot(
                faces: try Face.fetchAll(db, sql: "SELECT * FROM face WHERE id IN (\(list))"),
                rejections: try FaceRejection.fetchAll(db, sql: "SELECT * FROM faceRejection WHERE faceId IN (\(list))"),
                covers: Dictionary(covers.map { ($0["id"] as Int64, $0["coverFaceId"] as Int64) }, uniquingKeysWith: { a, _ in a }))
        }
    }

    /// Puts the faces back exactly as they were named when the snapshot was taken.
    public func restore(_ snapshot: NamingSnapshot) throws {
        guard !snapshot.faces.isEmpty else { return }
        try library.db.write { db in
            let list = snapshot.faces.compactMap(\.id).map(String.init).joined(separator: ",")
            let people = Set(try Int64.fetchAll(db, sql: "SELECT id FROM person"))
            let assetList = Set(snapshot.faces.map(\.assetId)).map(String.init).joined(separator: ",")
            let assets = Set(try Int64.fetchAll(db, sql: "SELECT id FROM asset WHERE id IN (\(assetList))"))
            var touched = Set(try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM face WHERE id IN (\(list))"))
            for var face in snapshot.faces where assets.contains(face.assetId) {
                // Someone removed since then can't be put back; their faces stay unnamed.
                if let p = face.personId, !people.contains(p) { face.personId = nil; face.assignSource = nil; face.assignScore = nil }
                if let p = face.suggestedPersonId, !people.contains(p) { face.suggestedPersonId = nil; face.suggestedScore = nil }
                if face.isTagOnly, face.personId == nil { continue }
                try face.save(db)   // a name added by hand that was removed is added back
                touched.insert(face.assetId)
            }
            try db.execute(sql: "DELETE FROM faceRejection WHERE faceId IN (\(list))")
            for rejection in snapshot.rejections where people.contains(rejection.personId) {
                try rejection.insert(db, onConflict: .ignore)
            }
            for (person, cover) in snapshot.covers where people.contains(person) {
                try db.execute(sql: "UPDATE person SET coverFaceId = ? WHERE id = ?", arguments: [cover, person])
            }
            for id in touched { try SearchIndexer.reindex(db, assetId: id) }
        }
    }

    private func reject(_ db: Database, faceIds: [Int64], personId: Int64) throws {
        let list = faceIds.map(String.init).joined(separator: ",")
        let assets = try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM face WHERE id IN (\(list)) AND personId = ?", arguments: [personId])
        try db.execute(sql: "DELETE FROM face WHERE id IN (\(list)) AND personId = ? AND w = 0 AND h = 0", arguments: [personId])
        let real = try Int64.fetchAll(db, sql: "SELECT id FROM face WHERE id IN (\(list))")
        for id in real {
            try db.execute(sql: "INSERT OR IGNORE INTO faceRejection(faceId, personId) VALUES (?, ?)", arguments: [id, personId])
        }
        try db.execute(sql: "UPDATE face SET personId = NULL, assignSource = NULL, assignScore = NULL WHERE id IN (\(list)) AND personId = ?", arguments: [personId])
        try db.execute(sql: "UPDATE face SET suggestedPersonId = NULL, suggestedScore = NULL WHERE id IN (\(list)) AND suggestedPersonId = ?", arguments: [personId])
        // A cover photo showing someone else would be the first thing seen on their page.
        try db.execute(sql: "UPDATE person SET coverFaceId = NULL WHERE id = ? AND coverFaceId IN (\(list))", arguments: [personId])
        for id in assets { try SearchIndexer.reindex(db, assetId: id) }
    }

    /// Takes the name off these faces without saying who they are.
    public func unassign(faceIds: [Int64]) throws {
        guard !faceIds.isEmpty else { return }
        try library.db.write { db in
            let list = faceIds.map(String.init).joined(separator: ",")
            let assets = try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM face WHERE id IN (\(list))")
            try db.execute(sql: "UPDATE face SET personId = NULL, assignSource = NULL, assignScore = NULL WHERE id IN (\(list))")
            for id in assets { try SearchIndexer.reindex(db, assetId: id) }
        }
    }

    /// "Not someone I want to keep track of" — strangers, statues, faces on posters.
    public func setIgnored(faceIds: [Int64], _ ignored: Bool) throws {
        guard !faceIds.isEmpty else { return }
        try library.db.write { db in
            try db.execute(sql: "UPDATE face SET ignored = ?, suggestedPersonId = NULL, suggestedScore = NULL WHERE personId IS NULL AND id IN (\(faceIds.map(String.init).joined(separator: ",")))", arguments: [ignored])
        }
    }

    /// "I've named everyone I care about": sets aside every face group that is still unnamed.
    /// Returns how many faces that was. Any of them can still be named from its photo.
    @discardableResult
    public func setAsideAllUnnamedGroups() throws -> Int {
        try library.db.write { db in
            try db.execute(sql: "UPDATE face SET ignored = 1, suggestedPersonId = NULL, suggestedScore = NULL WHERE personId IS NULL AND NOT ignored AND clusterId IS NOT NULL")
            return db.changesCount
        }
    }

    /// Brings back everything that was set aside.
    public func restoreAllSetAside() throws {
        try library.db.write { try $0.execute(sql: "UPDATE face SET ignored = 0 WHERE ignored AND personId IS NULL") }
    }

    /// Confirms every pending suggestion for a person at or above a score.
    @discardableResult
    public func confirmSuggestions(personId: Int64, minimumScore: Double = 0) throws -> Int {
        let ids = try library.db.read { db in
            try Int64.fetchAll(db, sql: "SELECT id FROM face WHERE suggestedPersonId = ? AND personId IS NULL AND NOT ignored AND suggestedScore >= ?", arguments: [personId, minimumScore])
        }
        try assign(faceIds: ids, to: personId, source: .confirmed)
        return ids.count
    }

    // MARK: Unnamed faces

    public func faceIds(inCluster clusterId: Int64) throws -> [Int64] {
        try library.db.read { db in
            try Int64.fetchAll(db, sql: "SELECT id FROM face WHERE clusterId = ? AND personId IS NULL AND NOT ignored ORDER BY quality DESC", arguments: [clusterId])
        }
    }

    /// Those of these faces still waiting to be named: not named or set aside since they were shown.
    public func stillWaiting(_ faceIds: [Int64]) throws -> [Int64] {
        guard !faceIds.isEmpty else { return [] }
        return try library.db.read { db in
            try Int64.fetchAll(db, sql: "SELECT id FROM face WHERE id IN (\(faceIds.map(String.init).joined(separator: ","))) AND personId IS NULL AND NOT ignored ORDER BY quality DESC")
        }
    }

    /// Piles of unnamed faces, biggest first.
    public func clusters(minimumSize: Int = 2, limit: Int = 300) throws -> [FaceCluster] {
        try library.db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT clusterId, COUNT(*) AS n FROM face
                WHERE clusterId IS NOT NULL AND personId IS NULL AND NOT ignored
                GROUP BY clusterId HAVING n >= ? ORDER BY n DESC, clusterId LIMIT ?
                """, arguments: [minimumSize, limit])
            return try rows.map { row in
                let id: Int64 = row["clusterId"]
                let faceIds = try Int64.fetchAll(db, sql: "SELECT id FROM face WHERE clusterId = ? AND personId IS NULL AND NOT ignored ORDER BY quality DESC", arguments: [id])
                let suggestion = try Row.fetchOne(db, sql: """
                    SELECT face.suggestedPersonId AS personId, person.name AS name, COUNT(*) AS votes
                    FROM face JOIN person ON person.id = face.suggestedPersonId
                    WHERE face.clusterId = ? AND face.personId IS NULL AND NOT face.ignored
                    GROUP BY face.suggestedPersonId ORDER BY votes DESC LIMIT 1
                    """, arguments: [id])
                let votes: Int = suggestion?["votes"] ?? 0
                let agreed = votes * 3 >= (row["n"] as Int)   // at least a third of the pile points at the same person
                return FaceCluster(id: id, count: row["n"], sampleFaceIds: Array(faceIds.prefix(6)), faceIds: faceIds,
                                   suggestedPersonId: agreed ? suggestion?["personId"] : nil,
                                   suggestedName: agreed ? suggestion?["name"] : nil)
            }
        }
    }

    private func reindexAssets(_ db: Database, ofPerson personId: Int64) throws {
        for id in try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM face WHERE personId = ?", arguments: [personId]) {
            try SearchIndexer.reindex(db, assetId: id)
        }
    }
}
