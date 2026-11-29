import Foundation
import GRDB

/// Keeps the full-text search entry for each photo up to date: who is in it, where it
/// was, what it shows, and the folder and file names it came from.
public enum SearchIndexer {
    public static func reindex(_ db: Database, assetId: Int64) throws {
        guard let asset = try Asset.fetchOne(db, key: assetId) else { return }

        // People
        let people = try Person.fetchAll(db, sql: """
            SELECT DISTINCT person.* FROM person JOIN face ON face.personId = person.id WHERE face.assetId = ?
            """, arguments: [assetId])
        let peopleText = people.flatMap(\.searchNames).joined(separator: " ")

        // Places
        var places = [asset.placeName, asset.city, asset.admin, asset.country].compactMap { $0 }
        if let lat = asset.latitude, let lon = asset.longitude {
            if let town = Gazetteer.shared.nearest(latitude: lat, longitude: lon) {
                places.append(town.county)
                places.append(town.metro)
            }
            if let json = try String.fetchOne(db, sql: "SELECT json FROM placeCache WHERE cell = ?", arguments: [AppleGeocoder.cell(lat, lon)]),
               let lookup = try? JSONDecoder().decode(AppleGeocoder.Lookup.self, from: Data(json.utf8)) {
                places.append(lookup.searchText)
            }
            for landmark in Landmarks.containing(latitude: lat, longitude: lon) {
                places.append(landmark.displayName)
                places.append(landmark.keywords)
            }
            for place in try UserPlace.fetchAll(db) where Geo.distanceKm(lat, lon, place.latitude, place.longitude) * 1000 <= place.radiusMeters {
                places.append(place.name)
            }
        }

        // What it shows
        let labels = try String.fetchAll(db, sql: "SELECT label FROM assetLabel WHERE assetId = ?", arguments: [assetId])
            .map { $0.replacingOccurrences(of: "_", with: " ") }

        // Where the file came from: folder names carry a lot of meaning ("Disney 2012", "Homecoming 2014").
        let rows = try Row.fetchAll(db, sql: """
            SELECT sourceFile.path AS path, source.path AS root, source.name AS name
            FROM sourceFile JOIN source ON source.id = sourceFile.sourceId WHERE sourceFile.assetId = ?
            """, arguments: [assetId])
        var pathParts = Set<String>()
        for row in rows {
            let path: String = row["path"], root: String = row["root"], name: String = row["name"]
            pathParts.insert(name)
            if ApplePhotos.isPhotosPath(path) { continue }
            let relative = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
            for component in relative.split(separator: "/") {
                pathParts.insert((String(component) as NSString).deletingPathExtension)
            }
        }
        pathParts.insert((asset.originalName as NSString).deletingPathExtension)

        var notes = [asset.note, asset.cameraMake, asset.cameraModel].compactMap { $0 }
        if asset.mediaType == .video { notes.append("video movie clip") }
        if asset.favorite { notes.append("favorite favourite") }

        try db.execute(sql: "DELETE FROM assetSearch WHERE rowid = ?", arguments: [assetId])
        try db.execute(sql: """
            INSERT INTO assetSearch(rowid, people, places, labels, paths, notes) VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [assetId, peopleText, places.joined(separator: " · "), labels.joined(separator: " · "),
                             pathParts.sorted().joined(separator: " · "), notes.joined(separator: " · ")])
    }

    public static func reindexAll(_ library: Library) throws {
        let ids = try library.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM asset") }
        for chunk in stride(from: 0, to: ids.count, by: 500).map({ Array(ids[$0..<min($0 + 500, ids.count)]) }) {
            try library.db.write { db in
                for id in chunk { try reindex(db, assetId: id) }
            }
        }
    }
}
