import Accelerate
import Foundation
import GRDB

/// Groups faces nobody has named yet into "this looks like the same person" piles, so the
/// user can name a whole pile at once instead of one face at a time.
public enum FaceClustering {
    public struct Options: Sendable {
        /// A face joins a pile when it is at least this similar to the pile's average face.
        public var joinThreshold: Float = 0.48
        /// Two piles merge when their average faces are at least this similar.
        public var mergeThreshold: Float = 0.56
        /// Blurry or tiny faces don't start piles of their own.
        public var seedQuality: Double = 0.28
        /// Below this a "face" is too poor to group at all. Fingerprints of very poor crops all
        /// resemble each other, so letting them in creates one big pile of junk. They can still
        /// be named by clicking them in a photo, and still be recognised as someone already named.
        public var minQuality: Double = 0.22
        public init() {}
    }

    static let dim = FaceEngine.embeddingSize

    /// Re-groups every unnamed face. Returns the number of piles with at least two faces.
    @discardableResult
    public static func recluster(library: Library, options: Options = Options()) throws -> Int {
        let plan = try plan(library: library, options: options)
        try apply(plan, library: library)
        return plan.piles
    }

    /// The new grouping, worked out from the faces as they were when it started.
    struct Plan {
        var updates: [(faceId: Int64, cluster: Int64?, ignore: Bool)] = []
        var piles = 0
    }

    /// Working out the piles takes minutes on a big library, and the user goes on naming and
    /// setting faces aside meanwhile. So saving only ever adds "set aside" (for a pile that was
    /// mostly set aside already), never takes it away, and leaves faces named since alone.
    static func apply(_ plan: Plan, library: Library) throws {
        try library.db.write { db in
            let statement = try db.makeStatement(sql: "UPDATE face SET clusterId = ?, ignored = (ignored OR ?) WHERE id = ? AND personId IS NULL")
            for update in plan.updates {
                try statement.execute(arguments: [update.cluster, update.ignore, update.faceId])
            }
        }
    }

    static func plan(library: Library, options: Options = Options()) throws -> Plan {
        struct Item { var id: Int64; var quality: Double; var ignored: Bool; var embedding: [Float] }
        var items: [Item] = try library.db.read { db in
            try Row.fetchAll(db, sql: "SELECT id, quality, ignored, embedding FROM face WHERE personId IS NULL ORDER BY quality DESC").map {
                Item(id: $0["id"], quality: $0["quality"], ignored: $0["ignored"], embedding: Embedding.floats($0["embedding"]))
            }
        }
        items.removeAll { $0.embedding.count != dim }
        guard !items.isEmpty else { return Plan() }

        var sums: [Float] = []        // k × dim, running sums
        var centroids: [Float] = []   // k × dim, unit length
        var counts: [Int] = []
        var assignment = [Int](repeating: -1, count: items.count)

        func nearest(_ vector: [Float]) -> (index: Int, similarity: Float)? {
            let k = counts.count
            guard k > 0 else { return nil }
            var sims = [Float](repeating: 0, count: k)
            vDSP_mmul(centroids, 1, vector, 1, &sims, 1, vDSP_Length(k), 1, vDSP_Length(dim))
            var best: Float = 0
            var index: vDSP_Length = 0
            vDSP_maxvi(sims, 1, &best, &index, vDSP_Length(k))
            return (Int(index), best)
        }

        func add(_ vector: [Float], to cluster: Int) {
            let offset = cluster * dim
            var norm: Float = 0
            for i in 0..<dim {
                sums[offset + i] += vector[i]
                norm += sums[offset + i] * sums[offset + i]
            }
            norm = max(sqrt(norm), 1e-9)
            for i in 0..<dim { centroids[offset + i] = sums[offset + i] / norm }
            counts[cluster] += 1
        }

        // Pass 1: best faces first, each joins the closest pile or starts a new one.
        for (i, item) in items.enumerated() where item.quality >= options.minQuality {
            if let hit = nearest(item.embedding), hit.similarity >= options.joinThreshold {
                add(item.embedding, to: hit.index)
                assignment[i] = hit.index
            } else if item.quality >= options.seedQuality {
                sums.append(contentsOf: [Float](repeating: 0, count: dim))
                centroids.append(contentsOf: [Float](repeating: 0, count: dim))
                counts.append(0)
                add(item.embedding, to: counts.count - 1)
                assignment[i] = counts.count - 1
            }
        }

        // Pass 2: merge piles that turned out to be the same person, then settle every face
        // into its closest pile. Repeat while it keeps improving.
        for _ in 0..<3 {
            let k = counts.count
            guard k > 1 else { break }
            var parent = Array(0..<k)
            func find(_ x: Int) -> Int {
                var x = x
                while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
                return x
            }
            var merged = false
            var sims = [Float](repeating: 0, count: k)
            for c in 0..<k {
                let row = Array(centroids[(c * dim)..<((c + 1) * dim)])
                vDSP_mmul(centroids, 1, row, 1, &sims, 1, vDSP_Length(k), 1, vDSP_Length(dim))
                for other in (c + 1)..<max(c + 1, k) where sims[other] >= options.mergeThreshold {
                    let a = find(c), b = find(other)
                    if a != b { parent[max(a, b)] = min(a, b); merged = true }
                }
            }
            guard merged else { break }

            var remap: [Int: Int] = [:]
            var newSums: [Float] = [], newCounts: [Int] = []
            for c in 0..<k {
                let root = find(c)
                let target: Int
                if let existing = remap[root] { target = existing } else {
                    target = newCounts.count
                    remap[root] = target
                    newSums.append(contentsOf: [Float](repeating: 0, count: dim))
                    newCounts.append(0)
                }
                for i in 0..<dim { newSums[target * dim + i] += sums[c * dim + i] }
                newCounts[target] += counts[c]
            }
            sums = newSums
            counts = newCounts
            centroids = [Float](repeating: 0, count: sums.count)
            for c in 0..<counts.count {
                var norm: Float = 0
                for i in 0..<dim { norm += sums[c * dim + i] * sums[c * dim + i] }
                norm = max(sqrt(norm), 1e-9)
                for i in 0..<dim { centroids[c * dim + i] = sums[c * dim + i] / norm }
            }
            for i in items.indices where assignment[i] >= 0 {
                assignment[i] = remap[find(assignment[i])] ?? -1
            }
        }

        // Final settle: every face to its closest pile (centroids stay fixed).
        for (i, item) in items.enumerated() {
            if item.quality < options.minQuality {
                assignment[i] = -1
            } else if let hit = nearest(item.embedding), hit.similarity >= options.joinThreshold - 0.04 {
                assignment[i] = hit.index
            } else if item.quality < options.seedQuality {
                assignment[i] = -1
            }
        }

        // Number piles by size, biggest first. A pile the user mostly dismissed stays dismissed,
        // including faces that joined it later.
        var members: [Int: [Int]] = [:]
        for (i, cluster) in assignment.enumerated() where cluster >= 0 { members[cluster, default: []].append(i) }
        let ordered = members.values.sorted { $0.count > $1.count }
        var updates: [(faceId: Int64, cluster: Int64?, ignore: Bool)] = []
        var real = 0
        for (rank, indexes) in ordered.enumerated() {
            let dismissed = indexes.filter { items[$0].ignored }.count
            let ignoreAll = dismissed * 2 > indexes.count
            if indexes.count >= 2 && !ignoreAll { real += 1 }
            for i in indexes { updates.append((items[i].id, Int64(rank + 1), ignoreAll)) }
        }
        for (i, cluster) in assignment.enumerated() where cluster < 0 { updates.append((items[i].id, nil, false)) }
        return Plan(updates: updates, piles: real)
    }
}
