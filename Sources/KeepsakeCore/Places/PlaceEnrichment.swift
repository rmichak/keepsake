import CoreLocation
import Foundation
import GRDB

/// Fills in "where" for photos that don't carry it themselves.
public enum PlaceEnrichment {
    /// A camera without GPS, used alongside a phone that has it: photos taken within the hour
    /// borrow the phone's location. Marked "inferred" so it can be told apart from the real thing.
    @discardableResult
    public static func inferFromNeighbours(library: Library, windowSeconds: Double = 3600) throws -> Int {
        let candidates: [(id: Int64, takenAt: Double)] = try library.db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, takenAt FROM asset
                WHERE latitude IS NULL AND takenAt IS NOT NULL AND takenAtSource IN ('exif', 'video', 'sidecar') AND geoSource IS NULL
                """).map { ($0["id"], $0["takenAt"]) }
        }
        var updated = 0
        for chunk in stride(from: 0, to: candidates.count, by: 400).map({ Array(candidates[$0..<min($0 + 400, candidates.count)]) }) {
            try library.db.write { db in
                for candidate in chunk {
                    guard let near = try Row.fetchOne(db, sql: """
                        SELECT latitude, longitude, country, admin, city, placeName FROM asset
                        WHERE latitude IS NOT NULL AND geoSource = 'gps' AND takenAt BETWEEN ? AND ?
                        ORDER BY ABS(takenAt - ?) LIMIT 1
                        """, arguments: [candidate.takenAt - windowSeconds, candidate.takenAt + windowSeconds, candidate.takenAt]) else { continue }
                    try db.execute(sql: """
                        UPDATE asset SET latitude = ?, longitude = ?, country = ?, admin = ?, city = ?, placeName = ?, geoSource = 'inferred' WHERE id = ?
                        """, arguments: [near["latitude"] as Double, near["longitude"] as Double, near["country"] as String?, near["admin"] as String?,
                                         near["city"] as String?, near["placeName"] as String?, candidate.id])
                    try SearchIndexer.reindex(db, assetId: candidate.id)
                    updated += 1
                }
            }
        }
        return updated
    }

    /// Sets a photo's place by hand (or clears it with nil coordinates).
    public static func setLocation(library: Library, assetIds: [Int64], latitude: Double?, longitude: Double?) throws {
        try library.db.write { db in
            for id in assetIds {
                if let latitude, let longitude {
                    let place = ResolvedPlace.resolve(latitude: latitude, longitude: longitude)
                    try db.execute(sql: "UPDATE asset SET latitude = ?, longitude = ?, country = ?, admin = ?, city = ?, placeName = ?, geoSource = 'manual', geoEnriched = 0 WHERE id = ?",
                                   arguments: [latitude, longitude, place.country, place.admin, place.city, place.placeName, id])
                } else {
                    try db.execute(sql: "UPDATE asset SET latitude = NULL, longitude = NULL, country = NULL, admin = NULL, city = NULL, placeName = NULL, geoSource = NULL WHERE id = ?", arguments: [id])
                }
                try SearchIndexer.reindex(db, assetId: id)
            }
        }
    }

    /// Re-applies place names after the user adds or changes a named place.
    public static func reindexPlaces(library: Library) throws {
        let ids = try library.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM asset WHERE latitude IS NOT NULL") }
        for chunk in stride(from: 0, to: ids.count, by: 500).map({ Array(ids[$0..<min($0 + 500, ids.count)]) }) {
            try library.db.write { db in
                for id in chunk { try SearchIndexer.reindex(db, assetId: id) }
            }
        }
    }
}

/// Optional, off unless the user turns it on: asks Apple Maps for the names of places
/// ("Ko Olina Beach Park", "Smithsonian National Zoo"). Sends only coordinates, never
/// photos, and remembers every answer so each spot is asked about once.
public final class AppleGeocoder: @unchecked Sendable {
    public struct Lookup: Codable, Sendable {
        public var name: String?
        public var areasOfInterest: [String] = []
        public var locality: String?
        public var subLocality: String?
        public var admin: String?
        public var country: String?
        public var water: String?

        /// The most specific name worth showing.
        public var placeName: String? { areasOfInterest.first ?? water }
        public var searchText: String {
            (areasOfInterest + [name, subLocality, locality, admin, country, water].compactMap { $0 }).joined(separator: " · ")
        }
    }

    let library: Library
    public init(library: Library) { self.library = library }

    /// Photos within about 150 m of each other share one lookup.
    public static func cell(_ latitude: Double, _ longitude: Double) -> String {
        String(format: "%.3f,%.3f", (latitude / 0.0015).rounded() * 0.0015, (longitude / 0.0015).rounded() * 0.0015)
    }

    public func cached(latitude: Double, longitude: Double) -> Lookup? {
        let json = try? library.db.read { try String.fetchOne($0, sql: "SELECT json FROM placeCache WHERE cell = ?", arguments: [Self.cell(latitude, longitude)]) }
        return json.flatMap { try? JSONDecoder().decode(Lookup.self, from: Data($0.utf8)) }
    }

    /// Looks up one un-enriched location. Returns false when there is nothing left to do,
    /// and throws when Apple's service says to slow down.
    public func enrichNext() throws -> Bool {
        guard let row = try library.db.read({ try Row.fetchOne($0, sql: "SELECT id, latitude, longitude FROM asset WHERE latitude IS NOT NULL AND geoEnriched = 0 AND geoSource = 'gps' LIMIT 1") }) else { return false }
        let latitude: Double = row["latitude"], longitude: Double = row["longitude"]
        let cell = Self.cell(latitude, longitude)
        var lookup = cached(latitude: latitude, longitude: longitude)
        if lookup == nil {
            let fetched = try Self.reverseGeocode(latitude: latitude, longitude: longitude)
            let json = String(data: try JSONEncoder().encode(fetched), encoding: .utf8) ?? "{}"
            try library.db.write { try $0.execute(sql: "INSERT OR REPLACE INTO placeCache(cell, json, fetchedAt) VALUES (?, ?, ?)", arguments: [cell, json, Date().timeIntervalSince1970]) }
            lookup = fetched
        }
        guard let lookup else { return true }
        // Apply to every photo in the same cell.
        try library.db.write { db in
            let ids = try Row.fetchAll(db, sql: "SELECT id, latitude, longitude, placeName FROM asset WHERE latitude IS NOT NULL AND geoEnriched = 0 AND ABS(latitude - ?) < 0.002 AND ABS(longitude - ?) < 0.002",
                                       arguments: [latitude, longitude])
            for item in ids where Self.cell(item["latitude"], item["longitude"]) == cell {
                let id: Int64 = item["id"]
                let existing: String? = item["placeName"]
                try db.execute(sql: """
                    UPDATE asset SET geoEnriched = 1, placeName = COALESCE(?, placeName),
                        city = COALESCE(?, city), admin = COALESCE(?, admin), country = COALESCE(?, country) WHERE id = ?
                    """, arguments: [existing == nil ? lookup.placeName : nil, lookup.locality, lookup.admin, lookup.country, id])
                try SearchIndexer.reindex(db, assetId: id)
            }
        }
        return true
    }

    public static func debugLookup(latitude: Double, longitude: Double) throws -> Lookup {
        try reverseGeocode(latitude: latitude, longitude: longitude)
    }

    static func reverseGeocode(latitude: Double, longitude: Double) throws -> Lookup {
        try blockingAwait {
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: latitude, longitude: longitude))
            var lookup = Lookup()
            if let p = placemarks.first {
                lookup.name = p.name
                lookup.areasOfInterest = p.areasOfInterest ?? []
                lookup.locality = p.locality
                lookup.subLocality = p.subLocality
                lookup.admin = p.administrativeArea.flatMap { Self.stateNames[$0] ?? $0 }
                lookup.country = p.country
                lookup.water = p.inlandWater ?? p.ocean
            }
            return lookup
        }
    }

    /// Apple returns US states as abbreviations; the rest of the app uses full names.
    static let stateNames: [String: String] = [
        "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California", "CO": "Colorado", "CT": "Connecticut",
        "DE": "Delaware", "DC": "District of Columbia", "FL": "Florida", "GA": "Georgia", "HI": "Hawaii", "ID": "Idaho", "IL": "Illinois",
        "IN": "Indiana", "IA": "Iowa", "KS": "Kansas", "KY": "Kentucky", "LA": "Louisiana", "ME": "Maine", "MD": "Maryland",
        "MA": "Massachusetts", "MI": "Michigan", "MN": "Minnesota", "MS": "Mississippi", "MO": "Missouri", "MT": "Montana", "NE": "Nebraska",
        "NV": "Nevada", "NH": "New Hampshire", "NJ": "New Jersey", "NM": "New Mexico", "NY": "New York", "NC": "North Carolina",
        "ND": "North Dakota", "OH": "Ohio", "OK": "Oklahoma", "OR": "Oregon", "PA": "Pennsylvania", "RI": "Rhode Island",
        "SC": "South Carolina", "SD": "South Dakota", "TN": "Tennessee", "TX": "Texas", "UT": "Utah", "VT": "Vermont", "VA": "Virginia",
        "WA": "Washington", "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming",
    ]
}
