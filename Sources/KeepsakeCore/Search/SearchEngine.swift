import Foundation
import GRDB

public struct SearchResult: Sendable {
    public var query: ParsedQuery
    public var assets: [Asset]
    public var total: Int
    /// Words that matched nothing on their own, to explain an empty result.
    public var unmatched: [String] = []
}

public struct SearchEngine: Sendable {
    let library: Library

    public init(library: Library) { self.library = library }

    public func parse(_ text: String) throws -> ParsedQuery {
        let people = try library.db.read { try Person.fetchAll($0) }
        return QueryParser.parse(text, people: people)
    }

    public func search(_ text: String, limit: Int = 5000) throws -> SearchResult {
        let query = try parse(text)
        guard !query.isEmpty else { return SearchResult(query: query, assets: [], total: 0) }
        var result = try run(query, limit: limit)
        if result.total == 0 {
            // Say which word was the problem.
            result.unmatched = try library.db.read { db in
                try query.terms.filter { term in
                    (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assetSearch WHERE assetSearch MATCH ?", arguments: [term.expression]) ?? 0) == 0
                }.map(\.phrase)
            }
        }
        return result
    }

    public func run(_ query: ParsedQuery, limit: Int = 5000) throws -> SearchResult {
        var conditions = ["asset.hidden = 0"]
        var arguments: [DatabaseValueConvertible?] = []
        for person in query.people {
            conditions.append("asset.id IN (SELECT assetId FROM face WHERE personId = ?)")
            arguments.append(person.id)
        }
        if !query.terms.isEmpty {
            conditions.append("asset.id IN (SELECT rowid FROM assetSearch WHERE assetSearch MATCH ?)")
            arguments.append(query.terms.map { "(\($0.expression))" }.joined(separator: " AND "))
        }
        if let from = query.from { conditions.append("asset.takenAt >= ?"); arguments.append(from) }
        if let until = query.until { conditions.append("asset.takenAt < ?"); arguments.append(until) }
        if !query.months.isEmpty {
            conditions.append("CAST(strftime('%m', asset.takenAt, 'unixepoch') AS INTEGER) IN (\(query.months.sorted().map(String.init).joined(separator: ",")))")
        }
        if let mediaType = query.mediaType { conditions.append("asset.mediaType = ?"); arguments.append(mediaType.rawValue) }
        if query.favoritesOnly { conditions.append("asset.favorite = 1") }
        if query.alone, !query.people.isEmpty {
            // Nobody else clearly in the picture (blurry background faces don't count).
            conditions.append("(SELECT COUNT(*) FROM face WHERE face.assetId = asset.id AND NOT face.ignored AND (face.personId IS NOT NULL OR face.quality >= 0.3)) = \(query.people.count)")
        }
        if query.groupOnly { conditions.append("asset.faceCount >= 4") }

        let whereClause = conditions.joined(separator: " AND ")
        return try library.db.read { db in
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE \(whereClause)", arguments: StatementArguments(arguments)) ?? 0
            let assets = try Asset.fetchAll(db, sql: "SELECT * FROM asset WHERE \(whereClause) ORDER BY asset.takenAt DESC, asset.id DESC LIMIT \(limit)",
                                            arguments: StatementArguments(arguments))
            return SearchResult(query: query, assets: assets, total: total)
        }
    }
}

// MARK: - Browsing

/// Ways of looking at the library that aren't a typed search.
public enum AssetScope: Hashable, Sendable {
    case all
    case favorites
    case videos
    case person(Int64)
    case year(Int)
    case place(country: String?, admin: String?, city: String?)
    case album(Int64)
    /// Photos whose date is unknown (whatever their name or folder suggests).
    case noDate
    /// Photos dated a particular way, such as from a date printed on the picture.
    case dated(DateSource)
    case hiddenDuplicates
    case unanalyzed
}

extension Library {
    /// Labels that mark a picture as a capture of a screen or a piece of paper rather than a photo of life.
    static let clutterLabels = "'screenshot', 'document', 'receipt', 'printed_page', 'handwriting', 'diagram', 'chart'"

    public func assets(in scope: AssetScope, hidingClutter: Bool = false, limit: Int = 100_000) throws -> [Asset] {
        var conditions: [String] = []
        if hidingClutter {
            conditions.append("asset.id NOT IN (SELECT assetId FROM assetLabel WHERE label IN (\(Library.clutterLabels)) AND confidence >= 0.5)")
        }
        var arguments: [DatabaseValueConvertible?] = []
        var hidden = "asset.hidden = 0"
        switch scope {
        case .all: break
        case .favorites: conditions.append("asset.favorite = 1")
        case .videos: conditions.append("asset.mediaType = 'video'")
        case .person(let id):
            conditions.append("asset.id IN (SELECT assetId FROM face WHERE personId = ?)")
            arguments.append(id)
        case .year(let year):
            conditions.append("asset.takenAt >= ? AND asset.takenAt < ?")
            arguments.append(WallClock.make(year: year, hour: 0))
            arguments.append(WallClock.make(year: year + 1, hour: 0))
        case .place(let country, let admin, let city):
            if let country { conditions.append("asset.country = ?"); arguments.append(country) }
            if let admin { conditions.append("asset.admin = ?"); arguments.append(admin) }
            if let city { conditions.append("asset.city = ?"); arguments.append(city) }
        case .album(let id):
            conditions.append("asset.id IN (SELECT assetId FROM albumAsset WHERE albumId = ?)")
            arguments.append(id)
        case .noDate: conditions.append("asset.takenAt IS NULL")
        case .dated(let source):
            conditions.append("asset.takenAtSource = ?")
            arguments.append(source.rawValue)
        case .hiddenDuplicates: hidden = "asset.hidden = 1"
        case .unanalyzed: conditions.append("asset.analysisVersion = 0")
        }
        conditions.insert(hidden, at: 0)
        return try db.read { db in
            try Asset.fetchAll(db, sql: "SELECT * FROM asset WHERE \(conditions.joined(separator: " AND ")) ORDER BY asset.takenAt DESC, asset.id DESC LIMIT \(limit)",
                               arguments: StatementArguments(arguments))
        }
    }

    public struct PlaceCount: Sendable, Hashable, Identifiable {
        public var country: String
        public var admin: String?
        public var city: String?
        public var count: Int
        public var id: String { "\(country)|\(admin ?? "")|\(city ?? "")" }
    }

    /// Photo counts by country, state and town, for browsing by place.
    public func placeCounts() throws -> [PlaceCount] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT country, admin, city, COUNT(*) AS n FROM asset
                WHERE hidden = 0 AND country IS NOT NULL GROUP BY country, admin, city ORDER BY country, admin, n DESC
                """).map { PlaceCount(country: $0["country"], admin: $0["admin"], city: $0["city"], count: $0["n"]) }
        }
    }

    public func yearCounts() throws -> [(year: Int, count: Int)] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT CAST(strftime('%Y', takenAt, 'unixepoch') AS INTEGER) AS y, COUNT(*) AS n FROM asset
                WHERE hidden = 0 AND takenAt IS NOT NULL GROUP BY y ORDER BY y DESC
                """).map { (year: $0["y"], count: $0["n"]) }
        }
    }

    public func faces(inAsset assetId: Int64) throws -> [(face: Face, person: Person?, suggestion: Person?)] {
        try db.read { db in
            let people = Dictionary(uniqueKeysWithValues: try Person.fetchAll(db).map { ($0.id!, $0) })
            return try Face.fetchAll(db, sql: "SELECT * FROM face WHERE assetId = ? ORDER BY x", arguments: [assetId]).map {
                ($0, $0.personId.flatMap { people[$0] }, $0.suggestedPersonId.flatMap { people[$0] })
            }
        }
    }

    public func labels(forAsset assetId: Int64) throws -> [String] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT label FROM assetLabel WHERE assetId = ? ORDER BY confidence DESC", arguments: [assetId])
        }
    }

    public func sourcePaths(forAsset assetId: Int64) throws -> [String] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT path FROM sourceFile WHERE assetId = ? ORDER BY status = 'imported' DESC, path", arguments: [assetId])
        }
    }

    public func setFavorite(assetId: Int64, _ favorite: Bool) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE asset SET favorite = ? WHERE id = ?", arguments: [favorite, assetId])
            try SearchIndexer.reindex(db, assetId: assetId)
        }
    }

    public func setNote(assetId: Int64, _ note: String?) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE asset SET note = ? WHERE id = ?", arguments: [note?.isEmpty == true ? nil : note, assetId])
            try SearchIndexer.reindex(db, assetId: assetId)
        }
    }
}
