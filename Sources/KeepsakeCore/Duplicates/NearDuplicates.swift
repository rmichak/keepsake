import Foundation
import GRDB

/// Exact copies are caught at import by fingerprint. This finds the rest: the same photo
/// saved at another size, re-compressed, lightly edited, or shot twice in a burst.
///
/// Nothing here deletes anything. "Hiding" a look-alike only takes it out of the browsing
/// views; the file stays in the library and can be shown again.
public enum NearDuplicates {
    public struct Group: Identifiable, Sendable {
        public var id: Int64
        public var assets: [Asset]
        /// The one worth keeping: most pixels, then biggest file.
        public var bestId: Int64

        /// Members that are visible and aren't the best one.
        public var extras: [Asset] { assets.filter { $0.id != bestId && !$0.hidden } }
    }

    /// Finds groups and stores them. `maxDistance` is how many of the 64 hash bits may differ.
    @discardableResult
    public static func regroup(library: Library, maxDistance: Int = 4) throws -> Int {
        struct Item { var id: Int64; var hash: UInt64; var aspect: Double }
        let items: [Item] = try library.db.read { db in
            try Row.fetchAll(db, sql: "SELECT id, dhash, width, height FROM asset WHERE dhash IS NOT NULL AND mediaType = 'photo'").compactMap { row in
                let hash = UInt64(bitPattern: row["dhash"] as Int64)
                // Flat images (blank scans, solid screenshots) hash to nearly all-0 or all-1 and match everything.
                guard hash.nonzeroBitCount >= 6, hash.nonzeroBitCount <= 58 else { return nil }
                let w: Double = (row["width"] as Double?) ?? 0, h: Double = (row["height"] as Double?) ?? 0
                return Item(id: row["id"], hash: hash, aspect: h > 0 ? w / h : 0)
            }
        }

        var parent = Array(0..<items.count)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }

        // If two hashes differ in at most 7 bits, at least one of their 8 bytes is identical.
        // So only photos sharing a byte in the same position need comparing.
        for band in 0..<8 {
            var buckets: [UInt8: [Int]] = [:]
            for (i, item) in items.enumerated() {
                buckets[UInt8((item.hash >> UInt64(band * 8)) & 0xFF), default: []].append(i)
            }
            for bucket in buckets.values where bucket.count > 1 {
                for a in 0..<(bucket.count - 1) {
                    let ia = bucket[a]
                    for b in (a + 1)..<bucket.count {
                        let ib = bucket[b]
                        guard (items[ia].hash ^ items[ib].hash).nonzeroBitCount <= maxDistance else { continue }
                        let ra = items[ia].aspect, rb = items[ib].aspect
                        guard ra > 0, rb > 0, abs(ra - rb) / max(ra, rb) < 0.03 else { continue }
                        let pa = find(ia), pb = find(ib)
                        if pa != pb { parent[max(pa, pb)] = min(pa, pb) }
                    }
                }
            }
        }

        var groups: [Int: [Int64]] = [:]
        for i in items.indices { groups[find(i), default: []].append(items[i].id) }
        let real = groups.values.filter { $0.count > 1 }
        try library.db.write { db in
            try db.execute(sql: "UPDATE asset SET dupGroupId = NULL WHERE dupGroupId IS NOT NULL")
            for members in real {
                let groupId = members.min()!
                try db.execute(sql: "UPDATE asset SET dupGroupId = ? WHERE id IN (\(members.map(String.init).joined(separator: ",")))", arguments: [groupId])
            }
            // A hidden photo whose group dissolved has no reason to stay hidden.
            try db.execute(sql: "UPDATE asset SET hidden = 0 WHERE hidden = 1 AND dupGroupId IS NULL")
        }
        return real.count
    }

    public static func groups(library: Library, onlyUnresolved: Bool = true, limit: Int = 500) throws -> [Group] {
        try library.db.read { db in
            let having = onlyUnresolved ? "HAVING SUM(hidden = 0) > 1" : ""
            let ids = try Int64.fetchAll(db, sql: "SELECT dupGroupId FROM asset WHERE dupGroupId IS NOT NULL GROUP BY dupGroupId \(having) ORDER BY MAX(takenAt) DESC LIMIT ?", arguments: [limit])
            return try ids.map { groupId in
                let assets = try Asset.fetchAll(db, sql: "SELECT * FROM asset WHERE dupGroupId = ? ORDER BY (COALESCE(width, 0) * COALESCE(height, 0)) DESC, fileSize DESC, id", arguments: [groupId])
                return Group(id: groupId, assets: assets, bestId: assets.first?.id ?? 0)
            }
        }
    }

    public static func counts(library: Library) throws -> (groups: Int, extras: Int, bytes: Int64) {
        try library.db.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS groups, COALESCE(SUM(n - 1), 0) AS extras FROM
                (SELECT COUNT(*) AS n FROM asset WHERE dupGroupId IS NOT NULL AND hidden = 0 GROUP BY dupGroupId HAVING n > 1)
                """)
            return (row?["groups"] ?? 0, row?["extras"] ?? 0, 0)
        }
    }

    /// Keeps `keepId` showing and hides the rest of its group.
    public static func resolve(library: Library, groupId: Int64, keepId: Int64) throws {
        try library.db.write { db in
            try db.execute(sql: "UPDATE asset SET hidden = (id != ?) WHERE dupGroupId = ?", arguments: [keepId, groupId])
        }
    }

    /// "These are different photos" — breaks the group up and shows everything in it.
    public static func dismiss(library: Library, groupId: Int64) throws {
        try library.db.write { db in
            try db.execute(sql: "UPDATE asset SET hidden = 0, dupGroupId = NULL WHERE dupGroupId = ?", arguments: [groupId])
        }
    }

    /// Resolves every open group by keeping its best member.
    @discardableResult
    public static func resolveAll(library: Library) throws -> Int {
        let open = try groups(library: library, onlyUnresolved: true, limit: 1_000_000)
        try library.db.write { db in
            for group in open {
                try db.execute(sql: "UPDATE asset SET hidden = (id != ?) WHERE dupGroupId = ?", arguments: [group.bestId, group.id])
            }
        }
        return open.count
    }

    public static func setHidden(library: Library, assetId: Int64, _ hidden: Bool) throws {
        try library.db.write { try $0.execute(sql: "UPDATE asset SET hidden = ? WHERE id = ?", arguments: [hidden, assetId]) }
    }
}
