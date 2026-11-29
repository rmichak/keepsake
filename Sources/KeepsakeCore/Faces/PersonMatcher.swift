import Accelerate
import Foundation
import GRDB

/// Recognises people the user has already named.
///
/// Every face the user names (or confirms) becomes an example of that person, kept together
/// with the date of its photo. An unnamed face is compared against every example and scored
/// per person by its three closest examples.
///
/// Growing up is handled by time: an example counts for less the further its photo is from
/// the photo being judged, and far more steeply while the person was a child. So a
/// six-year-old is recognised from examples near age six, not from the adult — and as
/// confirmed faces accumulate year by year, recognition follows the person from toddler to
/// adult. The same rule keeps a younger sibling from being mistaken for an older one at the
/// same age, since those photos are years apart. A birth date makes this sharper and rules
/// out photos taken before someone was born.
public enum PersonMatcher {
    public struct Options: Sendable {
        /// At or above this, with a clear lead over the runner-up, a face is named automatically.
        ///
        /// Set from measurement, not taste (scripts/eval_matcher.py): hiding each of 3,532 confirmed
        /// faces in a real family library and scoring it against the rest, the right person scored
        /// 0.51 or more 99% of the time, and the highest score any wrong person ever reached was
        /// 0.45 — parents, children and siblings included.
        public var autoThreshold: Float = 0.46
        /// A small or blurry face is still named automatically when the match is this strong and
        /// the lead this clear. A poor crop that nonetheless scores so high against clear examples
        /// is not a coincidence.
        public var poorFaceThreshold: Float = 0.52
        public var poorFaceMargin: Float = 0.10
        public var poorFaceMinQuality: Double = 0.12
        /// At or above this, the person is offered as a suggestion for the user to confirm.
        public var suggestThreshold: Float = 0.34
        /// How far ahead of the second-best person the best must be to act alone.
        public var margin: Float = 0.07
        /// Automatic matches this strong become examples themselves.
        public var promoteThreshold: Float = 0.60
        /// Faces below this quality are never named automatically.
        public var autoMinQuality: Double = 0.3
        /// Faces below this quality are not used as examples.
        public var exampleMinQuality: Double = 0.22
        public init() {}
    }

    public struct Outcome: Sendable {
        public var assigned = 0
        public var suggested = 0
    }

    static let dim = FaceEngine.embeddingSize
    static let year = 365.25 * 86400.0

    /// Similarity lost per year between two photos of the same person.
    static func timePenalty(faceTime: Double?, exampleTime: Double?, birth: Double?) -> Float {
        penalty(faceTime ?? .nan, exampleTime ?? .nan, birth ?? .nan)
    }

    /// The same, with "not known" passed as NaN, for the inner loop of matching.
    @inline(__always)
    private static func penalty(_ faceTime: Double, _ exampleTime: Double, _ birth: Double) -> Float {
        if faceTime.isNaN || exampleTime.isNaN { return 0 }
        let gap = abs(faceTime - exampleTime) / year
        if !birth.isNaN {
            let youngest = (min(faceTime, exampleTime) - birth) / year
            if youngest < 16 { return Float(min(gap * 0.022, 0.22)) }
            if youngest < 22 { return Float(min(gap * 0.009, 0.10)) }
            return Float(min(gap * 0.002, 0.04))
        }
        return Float(min(gap * 0.006, 0.08))
    }

    @discardableResult
    public static func run(library: Library, options: Options = Options()) throws -> Outcome {
        var outcome = Outcome()
        // Strong automatic matches become examples, which can unlock more matches: repeat a few times.
        for _ in 0..<4 {
            let round = try runOnce(library: library, options: options)
            outcome.assigned += round.assigned
            outcome.suggested = round.suggested
            if round.assigned == 0 { break }
        }
        return outcome
    }

    private static func runOnce(library: Library, options: Options) throws -> Outcome {
        struct Candidate { var id: Int64; var assetId: Int64; var quality: Double; var time: Double; var embedding: [Float] }
        /// One person's examples: a run of neighbouring rows in the example matrix.
        struct Run { var person: Int64; var start: Int; var end: Int; var birth: Double }

        // "Not known" dates are NaN here, so the inner loop below works on plain numbers.
        var (runs, exampleTimes, matrix, candidates, rejections) = try library.db.read { db -> ([Run], [Double], [Float], [Candidate], [Int64: Set<Int64>]) in
            let people = Dictionary(uniqueKeysWithValues: try Person.fetchAll(db).map { ($0.id!, $0) })
            var runs: [Run] = []
            var times: [Double] = []
            var matrix: [Float] = []
            // Ordered by person, so each person's examples sit together.
            let exampleRows = try Row.fetchCursor(db, sql: """
                SELECT face.personId AS person, face.embedding AS embedding, asset.takenAt AS takenAt, asset.takenAtSource AS source,
                       asset.suggestedTakenAt AS hint, asset.suggestedDateSource AS hintSource
                FROM face JOIN asset ON asset.id = face.assetId
                WHERE face.personId IS NOT NULL AND face.quality >= ?
                  AND (face.assignSource IN ('manual', 'confirmed') OR (face.assignSource = 'auto' AND face.assignScore >= ?))
                ORDER BY face.personId, face.id
                """, arguments: [options.exampleMinQuality, Double(options.promoteThreshold)])
            while let row = try exampleRows.next() {
                let embedding = Embedding.floats(row["embedding"])
                guard embedding.count == dim else { continue }
                let person: Int64 = row["person"]
                if runs.last?.person == person {
                    runs[runs.count - 1].end += 1
                } else {
                    runs.append(Run(person: person, start: times.count, end: times.count + 1, birth: people[person]?.birthTime ?? .nan))
                }
                times.append(reliableTime(row) ?? .nan)
                matrix.append(contentsOf: embedding)
            }
            let candidates = try Row.fetchAll(db, sql: """
                SELECT face.id AS id, face.assetId AS assetId, face.quality AS quality, face.embedding AS embedding,
                       asset.takenAt AS takenAt, asset.takenAtSource AS source,
                       asset.suggestedTakenAt AS hint, asset.suggestedDateSource AS hintSource
                FROM face JOIN asset ON asset.id = face.assetId
                WHERE face.personId IS NULL AND NOT face.ignored
                """).map {
                Candidate(id: $0["id"], assetId: $0["assetId"], quality: $0["quality"],
                          time: reliableTime($0) ?? .nan, embedding: Embedding.floats($0["embedding"]))
            }.filter { $0.embedding.count == dim }
            var rejections: [Int64: Set<Int64>] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT faceId, personId FROM faceRejection") {
                rejections[row["faceId"], default: []].insert(row["personId"])
            }
            return (runs, times, matrix, candidates, rejections)
        }

        var outcome = Outcome()
        let exampleCount = exampleTimes.count
        guard exampleCount > 0, !candidates.isEmpty else {
            if exampleCount == 0 {
                try library.db.write { try $0.execute(sql: "UPDATE face SET suggestedPersonId = NULL, suggestedScore = NULL WHERE suggestedPersonId IS NOT NULL") }
            }
            return outcome
        }

        struct Decision { var faceId: Int64; var assetId: Int64; var person: Int64?; var score: Float; var auto: Bool }
        var decisions = [Decision](repeating: Decision(faceId: 0, assetId: 0, person: nil, score: 0, auto: false), count: candidates.count)

        // Every unnamed face is compared with every example. Done one pair at a time that grows
        // with the square of the library (minutes at 80,000 photos), so it is done in blocks:
        // one matrix product gives a block of faces its similarity to all examples at once, and
        // the blocks run side by side on all cores.
        var transposed = [Float](repeating: 0, count: matrix.count)   // dim × examples, the shape the product needs
        vDSP_mtrans(matrix, 1, &transposed, 1, vDSP_Length(dim), vDSP_Length(exampleCount))
        matrix = []   // only the transposed copy is used from here on
        let block = 64
        let blocks = (candidates.count + block - 1) / block
        decisions.withUnsafeMutableBufferPointer { out in
            exampleTimes.withUnsafeBufferPointer { times in
                DispatchQueue.concurrentPerform(iterations: blocks) { blockIndex in
                    let first = blockIndex * block
                    let count = min(block, candidates.count - first)
                    var faces = [Float](repeating: 0, count: count * dim)
                    for r in 0..<count { faces.replaceSubrange(r * dim..<(r + 1) * dim, with: candidates[first + r].embedding) }
                    var sims = [Float](repeating: 0, count: count * exampleCount)
                    vDSP_mmul(faces, 1, transposed, 1, &sims, 1, vDSP_Length(count), vDSP_Length(exampleCount), vDSP_Length(dim))

                    sims.withUnsafeBufferPointer { sims in
                        for r in 0..<count {
                            let candidate = candidates[first + r]
                            let row = r * exampleCount
                            let rejected = rejections[candidate.id]
                            var best: Float = -.infinity, runnerUp: Float = -.infinity
                            var bestPerson: Int64?
                            for run in runs {
                                if let rejected, rejected.contains(run.person) { continue }
                                // Nobody appears in a photo taken before they were born.
                                if !run.birth.isNaN, !candidate.time.isNaN, candidate.time < run.birth - 30 * 86400 { continue }
                                // The person's three closest examples, after the penalty for the years between the photos.
                                var a: Float = -.infinity, b: Float = -.infinity, c: Float = -.infinity
                                var found = 0
                                for i in run.start..<run.end {
                                    let similarity = sims[row + i]
                                    guard similarity > 0.15 else { continue }
                                    let adjusted = similarity - penalty(candidate.time, times[i], run.birth)
                                    found += 1
                                    if adjusted > a { c = b; b = a; a = adjusted } else if adjusted > b { c = b; b = adjusted } else if adjusted > c { c = adjusted }
                                }
                                guard found > 0 else { continue }
                                let score = found >= 3 ? (a + b + c) / 3 : (found == 2 ? (a + b) / 2 : a)
                                if score > best { runnerUp = best; best = score; bestPerson = run.person } else if score > runnerUp { runnerUp = score }
                            }
                            guard let person = bestPerson, best >= options.suggestThreshold else {
                                out[first + r] = Decision(faceId: candidate.id, assetId: candidate.assetId, person: nil, score: 0, auto: false)
                                continue
                            }
                            let lead = best - (runnerUp == -.infinity ? 0 : runnerUp)
                            let auto = (best >= options.autoThreshold && lead >= options.margin && candidate.quality >= options.autoMinQuality)
                                || (best >= options.poorFaceThreshold && lead >= options.poorFaceMargin && candidate.quality >= options.poorFaceMinQuality)
                            out[first + r] = Decision(faceId: candidate.id, assetId: candidate.assetId, person: person, score: best, auto: auto)
                        }
                    }
                }
            }
        }

        // One person can't be two faces in the same photo: keep the stronger automatic match.
        var bestPerAssetPerson: [String: Float] = [:]
        for d in decisions where d.auto {
            let key = "\(d.assetId)-\(d.person!)"
            bestPerAssetPerson[key] = max(bestPerAssetPerson[key] ?? 0, d.score)
        }
        let alreadyThere: Set<String> = try library.db.read { db in
            Set(try Row.fetchAll(db, sql: "SELECT DISTINCT assetId, personId FROM face WHERE personId IS NOT NULL").map { "\($0["assetId"] as Int64)-\($0["personId"] as Int64)" })
        }

        var touchedAssets = Set<Int64>()
        try library.db.write { db in
            let assign = try db.makeStatement(sql: """
                UPDATE face SET personId = ?, assignSource = 'auto', assignScore = ?, suggestedPersonId = NULL, suggestedScore = NULL, clusterId = NULL
                WHERE id = ? AND personId IS NULL
                """)
            let suggest = try db.makeStatement(sql: "UPDATE face SET suggestedPersonId = ?, suggestedScore = ? WHERE id = ? AND personId IS NULL")
            for d in decisions {
                guard let person = d.person else {
                    try suggest.execute(arguments: [nil, nil, d.faceId])
                    continue
                }
                let key = "\(d.assetId)-\(person)"
                if d.auto, !alreadyThere.contains(key), bestPerAssetPerson[key] == d.score {
                    try assign.execute(arguments: [person, Double(d.score), d.faceId])
                    touchedAssets.insert(d.assetId)
                    outcome.assigned += 1
                } else {
                    try suggest.execute(arguments: [person, Double(d.score), d.faceId])
                    outcome.suggested += 1
                }
            }
            for assetId in touchedAssets { try SearchIndexer.reindex(db, assetId: assetId) }
        }
        return outcome
    }

    /// When the photo was taken, as far as it matters for telling people apart by age. Dates
    /// guessed from a file's timestamp or folder say little. A date in the file name still helps
    /// here even before the user has accepted it as the photo's date: it only weighs examples,
    /// it is never shown or used as the date.
    private static func reliableTime(_ row: Row) -> Double? {
        func reliable(_ time: Double?, _ source: String?) -> Double? {
            guard let time, let source = source.flatMap(DateSource.init(rawValue:)), source.isReliable else { return nil }
            return time
        }
        return reliable(row["takenAt"], row["source"]) ?? reliable(row["hint"], row["hintSource"])
    }
}
