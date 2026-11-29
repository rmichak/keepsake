import CoreGraphics
import CoreText
import Foundation
import ImageIO
import KeepsakeCore

// Headless driver for the Keepsake engine. Same code the app runs; handy for testing.
//
//   keepsake-cli [--library <folder>] <command> [args]

var args = Array(CommandLine.arguments.dropFirst())
var libraryRoot = Library.defaultRoot
if let i = args.firstIndex(of: "--library"), i + 1 < args.count {
    libraryRoot = URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath)
    args.removeSubrange(i...i + 1)
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...i + 1)
    return value
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func die(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

guard let command = args.first else {
    die("usage: keepsake-cli [--library <folder>] <add|scan|ingest|status> …")
}
args.removeFirst()

let library: Library
do { library = try Library(root: libraryRoot) } catch { die("Can't open library at \(libraryRoot.path): \(error)") }

func runCommand() {
do {
    switch command {
    case "add":
        guard let path = args.first else { die("usage: add <folder>") }
        let source = try Scanner(library: library).addSource(path: path)
        print("Added “\(source.name)” (\(source.path))")

    case "move-source":
        // A folder Keepsake reads is now somewhere else (a cloud app moved it): point Keepsake at the new place.
        // Nothing on disk is touched; what was already imported stays accounted for.
        // With --check it only reports how many of the known files are at the new place, and changes nothing.
        guard args.count >= 2 else { die("usage: move-source <current folder> <new folder> [--check] [--allow-missing]") }
        let current = URL(fileURLWithPath: (args[0] as NSString).expandingTildeInPath).standardizedFileURL.path
        guard let source = try library.db.read({ try Source.fetchAll($0) }).first(where: { $0.path == current || $0.name == args[0] }), let id = source.id else {
            die("Keepsake doesn't read a folder at \(current)")
        }
        let scanner = Scanner(library: library)
        let check = try scanner.checkMove(id: id, to: args[1])
        print("\(check.present) of the \(check.known) files Keepsake knows from “\(source.name)” are at the new place.")
        if args.contains("--check") { break }
        if !check.allPresent && !args.contains("--allow-missing") {
            die("Not moved. If a cloud app is still filling that folder in, wait until it finishes; or pass --allow-missing to move anyway (the rest will be listed as no longer there).")
        }
        let moved = try scanner.moveSource(id: id, to: args[1])
        print("“\(moved.name)” now points at \(moved.path)")

    case "add-apple-photos":
        // Registers the Photos app library; the app itself does the reading, since macOS grants Photos access per app.
        let source = try Scanner(library: library).addApplePhotos()
        print("Added “\(source.name)”")

    case "originals":
        // originals            show where originals are kept
        // originals <folder>   keep them in that folder from now on (a cloud drive, another disk)
        let releaseNow = flag("--release")
        if let limit = option("--limit-gb") {   // how much of the other place Keepsake may use (0 = no limit)
            library.setSetting("originalsLimitGB", limit)
        }
        if let path = args.first {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            try library.setOriginalsLocation(url)
            print("Originals will be kept in \(url.path). Run the pipeline to move the existing ones over.")
        }
        let summary = OriginalsStore.summary(library: library)
        print("Originals: \(summary.location.path)\(summary.inCloud ? " (cloud drive)" : "")")
        print("  \(summary.onThisMac) on this Mac, \(summary.onlineOnly) online-only, \(summary.waitingToMove) still to move")
        let movedGB = Double(OriginalsStore.movedBytes(library: library)) / 1e9
        if let budget = OriginalsStore.budget(library: library) {
            print(String(format: "  using %.1f GB of the %.0f GB allowed there", movedGB, Double(budget) / 1e9))
        } else if library.originalsMoved {
            print(String(format: "  using %.1f GB there (no limit set)", movedGB))
        }
        if releaseNow {
            let result = OriginalsStore.releaseUploaded(library: library)
            print("  released \(result.released) local copies; \(result.uploading) still uploading")
        }

    case "scan":
        let scanner = Scanner(library: library)
        for source in try library.db.read({ try Source.fetchAll($0) }) where !source.isApplePhotos {
            let summary = try scanner.scan(source)
            print("\(source.name): \(summary.media) photos/videos (\(summary.added) new, \(summary.changed) changed, \(summary.missing) gone, \(summary.unavailable) online-only placeholders), \(summary.other) other files")
        }

    case "ingest":
        let limit = option("--limit").flatMap(Int.init) ?? Int.max
        let match = option("--match")   // only files whose path contains this text
        let ingestor = Ingestor(library: library)
        let files = try library.db.read {
            try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile WHERE status = 'pending' AND path LIKE ? ORDER BY size LIMIT ?",
                                    arguments: ["%" + (match ?? "") + "%", limit == Int.max ? -1 : limit])
        }
        var imported = 0, duplicates = 0, failed = 0, deferred = 0
        let started = Date()
        for file in files {
            switch ingestor.ingest(file) {
            case .imported: imported += 1
            case .duplicate: duplicates += 1
            case .failed(let why): failed += 1; print("  failed: \((file.path as NSString).lastPathComponent): \(why)")
            case .deferred(let why): deferred += 1; if deferred == 1 { print("  deferred: \(why)") }
            }
        }
        print(String(format: "Imported %d, duplicates %d, failed %d, deferred %d in %.1fs", imported, duplicates, failed, deferred, Date().timeIntervalSince(started)))

    case "status":
        for account in try library.sourceAccounts() {
            let mark = account.fullyAccountedFor ? "✓ fully in library" : "…"
            print("\(account.source.name): \(account.total) files — \(account.imported) imported, \(account.duplicates) duplicates, \(account.pending) pending, \(account.unavailable) not on this Mac, \(account.errors) errors, \(account.missing) gone  \(mark)")
        }
        let (assets, bytes) = try library.db.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset") ?? 0, try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(fileSize), 0) FROM asset") ?? 0)
        }
        print("Library: \(assets) unique photos/videos, \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) at \(library.root.path)")

    case "analyze":
        let limit = option("--limit").flatMap(Int.init) ?? -1
        guard let models = FaceEngine.locateModels() else { die("Face models not found. Run scripts/setup-models.sh") }
        let engine = try FaceEngine(modelsDirectory: models)
        let analyzer = Analyzer(library: library, faces: engine)
        let ids = try library.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM asset WHERE analysisVersion < ? ORDER BY id LIMIT ?", arguments: [Analyzer.version, limit]) }
        let started = Date()
        let workers = option("--workers").flatMap(Int.init) ?? 4
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = workers
        for id in ids { queue.addOperation { analyzer.analyze(assetId: id) } }
        queue.waitUntilAllOperationsAreFinished()
        let elapsed = Date().timeIntervalSince(started)
        let (faces, labelled) = try library.db.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM face") ?? 0, try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT assetId) FROM assetLabel") ?? 0)
        }
        print(String(format: "Analyzed %d in %.1fs (%.2fs each). %d faces, %d photos labelled.", ids.count, elapsed, ids.isEmpty ? 0 : elapsed / Double(ids.count), faces, labelled))

    case "cluster":
        let started = Date()
        let piles = try FaceClustering.recluster(library: library)
        let clusters = try PeopleStore(library: library).clusters(minimumSize: 2, limit: 15)
        print(String(format: "%d piles of 2+ faces (%.1fs). Largest: ", piles, Date().timeIntervalSince(started))
              + clusters.map { "#\($0.id)=\($0.count)" + ($0.suggestedName.map { " (\($0)?)" } ?? "") }.joined(separator: ", "))

    case "name-cluster":
        guard args.count >= 2, let clusterId = Int64(args[0]) else { die("usage: name-cluster <cluster id> <name> [birth yyyy-MM-dd]") }
        let store = PeopleStore(library: library)
        let person = try store.person(named: args[1], birthDate: args.count > 2 ? args[2] : nil)
        let ids = try store.faceIds(inCluster: clusterId)
        try store.assign(faceIds: ids, to: person.id!, source: .confirmed)
        print("Named \(ids.count) faces “\(person.name)”")

    case "match":
        let started = Date()
        let outcome = try PersonMatcher.run(library: library)
        print(String(format: "Named %d faces automatically, %d suggestions waiting (%.1fs)", outcome.assigned, outcome.suggested, Date().timeIntervalSince(started)))

    case "people":
        for summary in try PeopleStore(library: library).summaries() {
            let years = summary.firstYear.map { "\($0)–\(summary.lastYear ?? $0)" } ?? "-"
            print("\(summary.person.name): \(summary.faceCount) faces in \(summary.photoCount) photos (\(years)), \(summary.suggestionCount) suggestions")
        }

    case "group-sheet":
        // A picture of the biggest unnamed face groups, one lettered row each, plus a list of exactly
        // which faces each row stands for:  group-sheet <out.jpg> <manifest.json> [--groups 8] [--skip 0]
        guard args.count >= 2 else { die("usage: group-sheet <out.jpg> <manifest.json> [--groups N] [--skip N]") }
        let wanted = option("--groups").flatMap(Int.init) ?? 8
        let skip = option("--skip").flatMap(Int.init) ?? 0
        let clusters = Array(try PeopleStore(library: library).clusters(minimumSize: 3, limit: wanted + skip).dropFirst(skip))
        let perRow = 10, cell = 120, labelWidth = 230, rowHeight = 150
        let width = labelWidth + perRow * cell, height = max(1, clusters.count) * rowHeight
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func drawText(_ text: String, size: CGFloat, bold: Bool, at point: CGPoint, gray: CGFloat = 0.1) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
            let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: gray, alpha: 1)]
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)!)
            ctx.textPosition = point
            CTLineDraw(line, ctx)
        }
        var manifest: [String: Any] = [:]
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        for (row, cluster) in clusters.enumerated() {
            let letter = String(letters[row % letters.count])
            let faces = try library.faces(inCluster: cluster.id, limit: 20_000)
            // One clear face per year, oldest first, so a child growing up reads left to right.
            var bestPerYear: [Int: FaceInPhoto] = [:]
            for face in faces {
                guard let time = face.takenAt else { continue }
                let year = WallClock.components(time).year
                if bestPerYear[year] == nil || face.face.quality > bestPerYear[year]!.face.quality { bestPerYear[year] = face }
            }
            var picks = bestPerYear.keys.sorted().compactMap { bestPerYear[$0] }
            if picks.count > perRow {   // too many years: keep an even spread
                picks = (0..<perRow).map { picks[$0 * (picks.count - 1) / (perRow - 1)] }
            }
            for face in faces where picks.count < perRow && !picks.contains(where: { $0.id == face.id }) { picks.append(face) }
            let years = bestPerYear.keys.sorted()
            let span = years.isEmpty ? "no dates" : (years.first == years.last ? "\(years[0])" : "\(years.first!)–\(years.last!)")
            let top = height - (row + 1) * rowHeight
            drawText(letter, size: 64, bold: true, at: CGPoint(x: 24, y: top + 62))
            drawText("\(faces.count) faces", size: 18, bold: false, at: CGPoint(x: 92, y: top + 92), gray: 0.25)
            drawText(span, size: 18, bold: false, at: CGPoint(x: 92, y: top + 66), gray: 0.25)
            for (i, face) in picks.prefix(perRow).enumerated() {
                let x = labelWidth + i * cell
                if let source = CGImageSourceCreateWithURL(library.faceChipURL(faceId: face.id) as CFURL, nil),
                   let chip = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    ctx.draw(chip, in: CGRect(x: x + 4, y: top + 30, width: cell - 8, height: cell - 8))
                }
                if let time = face.takenAt {
                    drawText(String(WallClock.components(time).year), size: 14, bold: false, at: CGPoint(x: x + 40, y: top + 10), gray: 0.35)
                }
            }
            ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
            ctx.fill(CGRect(x: 0, y: top, width: width, height: 1))
            manifest[letter] = ["cluster": cluster.id, "faces": faces.map(\.id), "count": faces.count, "years": span]
        }
        if let image = ctx.makeImage() { ImageLoader.writeJPEG(image, to: URL(fileURLWithPath: args[0]), quality: 0.9) }
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: URL(fileURLWithPath: args[1]))
        for letter in manifest.keys.sorted() {
            let entry = manifest[letter] as? [String: Any] ?? [:]
            print("\(letter): \(entry["count"] ?? 0) faces, \(entry["years"] ?? "")")
        }

    case "name-group":
        // Names exactly the faces recorded for a row of a group sheet (not "whatever that group is now"):
        //   name-group <manifest.json> <letter> <name>
        guard args.count >= 3 else { die("usage: name-group <manifest.json> <letter> <name>") }
        let data = try Data(contentsOf: URL(fileURLWithPath: args[0]))
        guard let manifest = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
              let entry = manifest[args[1].uppercased()], let listed = entry["faces"] as? [NSNumber] else { die("No row \(args[1]) in that sheet") }
        let ids = listed.map(\.int64Value)
        // Only faces that are still unnamed are touched.
        let unnamed: [Int64] = try library.db.read { db in
            try Int64.fetchAll(db, sql: "SELECT id FROM face WHERE personId IS NULL AND id IN (\(ids.map(String.init).joined(separator: ",")))")
        }
        let store = PeopleStore(library: library)
        let person = try store.person(named: args[2...].joined(separator: " "))
        try store.assign(faceIds: unnamed, to: person.id!, source: .confirmed)
        print("Named \(unnamed.count) faces “\(person.name)”")

    case "sheet":
        // Contact sheet of face crops, for eyeballing a pile or a person:  sheet cluster:3 out.jpg | sheet person:Name out.jpg | sheet suggest:Name out.jpg
        guard args.count >= 2 else { die("usage: sheet <cluster:N|person:Name|suggest:Name> <out.jpg>") }
        let parts = args[0].split(separator: ":", maxSplits: 1).map(String.init)
        let ids: [Int64] = try library.db.read { db in
            switch parts[0] {
            case "cluster": return try Int64.fetchAll(db, sql: "SELECT id FROM face WHERE clusterId = ? AND personId IS NULL ORDER BY quality DESC LIMIT 60", arguments: [Int64(parts[1])])
            case "person": return try Int64.fetchAll(db, sql: "SELECT face.id FROM face JOIN person ON person.id = face.personId JOIN asset ON asset.id = face.assetId WHERE person.name = ? COLLATE NOCASE ORDER BY asset.takenAt LIMIT 80", arguments: [parts[1]])
            case "suggest": return try Int64.fetchAll(db, sql: "SELECT face.id FROM face JOIN person ON person.id = face.suggestedPersonId WHERE person.name = ? COLLATE NOCASE AND face.personId IS NULL ORDER BY face.suggestedScore DESC LIMIT 80", arguments: [parts[1]])
            default: return []
            }
        }
        let columns = 10, cell = 96
        let rows = max(1, (ids.count + columns - 1) / columns)
        let ctx = CGContext(data: nil, width: columns * cell, height: rows * cell, bitsPerComponent: 8, bytesPerRow: columns * cell * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for (i, id) in ids.enumerated() {
            guard let source = CGImageSourceCreateWithURL(library.faceChipURL(faceId: id) as CFURL, nil),
                  let chip = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            ctx.draw(chip, in: CGRect(x: (i % columns) * cell, y: (rows - 1 - i / columns) * cell, width: cell, height: cell))
        }
        if let image = ctx.makeImage() { ImageLoader.writeJPEG(image, to: URL(fileURLWithPath: args[1]), quality: 0.8) }
        print("\(ids.count) faces → \(args[1])")

    case "read-date":
        // Shows what the printed-date reader sees in each picture, and the date it settles on.
        for path in args {
            guard let image = ImageLoader.loadImage(url: URL(fileURLWithPath: path), maxPixel: Analyzer.analysisPixels) else { print("\(path): can't load"); continue }
            let found = PrintedDates.find(in: image)
            print("\((path as NSString).lastPathComponent): \(found.map { WallClock.formatter("yyyy-MM-dd").string(from: Date(timeIntervalSince1970: $0)) } ?? "no date")")
            for line in PrintedDates.explain(image) { print("   " + line) }
        }

    case "debug-chips":
        guard args.count >= 2, let models = FaceEngine.locateModels() else { die("usage: debug-chips <image> <out.jpg>") }
        let engine = try FaceEngine(modelsDirectory: models)
        guard let image = ImageLoader.loadImage(url: URL(fileURLWithPath: args[0]), maxPixel: 1920) else { die("can't load image") }
        let chips = engine.debugChips(image: image)
        for face in engine.detect(in: image) {
            print(String(format: "box x=%.0f y=%.0f w=%.0f h=%.0f score=%.2f", face.box.minX, face.box.minY, face.box.width, face.box.height, face.score),
                  face.keypoints.map { String(format: "(%.0f,%.0f)", $0.x, $0.y) }.joined(separator: " "))
        }
        let ctx = CGContext(data: nil, width: max(1, chips.count) * 112, height: 112, bitsPerComponent: 8, bytesPerRow: max(1, chips.count) * 112 * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for (i, chip) in chips.enumerated() { ctx.draw(chip, in: CGRect(x: i * 112, y: 0, width: 112, height: 112)) }
        if let sheet = ctx.makeImage() { ImageLoader.writeJPEG(sheet, to: URL(fileURLWithPath: args[1]), quality: 0.9) }
        print("\(chips.count) chips")

    case "search":
        let show = option("--show").flatMap(Int.init) ?? 0
        let text = args.joined(separator: " ")
        let started = Date()
        let result = try SearchEngine(library: library).search(text)
        print("“\(text)” → [\(result.query.chips.joined(separator: "] ["))]  \(result.total) photos" + String(format: " (%.0f ms)", Date().timeIntervalSince(started) * 1000))
        if !result.unmatched.isEmpty { print("  nothing matches: \(result.unmatched.joined(separator: ", "))") }
        for asset in result.assets.prefix(show) {
            print("  \(asset.takenDate.map { WallClock.formatter("yyyy-MM-dd").string(from: $0) } ?? "undated")  \(asset.placeSummary ?? "-")  \(asset.originalName)")
        }

    case "dupes":
        let groups = try NearDuplicates.regroup(library: library)
        let counts = try NearDuplicates.counts(library: library)
        print("\(groups) look-alike groups, \(counts.extras) extra copies could be hidden")

    case "infer-places":
        print("Borrowed a location for \(try PlaceEnrichment.inferFromNeighbours(library: library)) photos")

    case "geocode":
        // Apple Maps lookup for a single coordinate (prints what it knows about a spot).
        guard args.count >= 2, let lat = Double(args[0]), let lon = Double(args[1]) else { die("usage: geocode <lat> <lon>") }
        let place = ResolvedPlace.resolve(latitude: lat, longitude: lon)
        print("offline: \(place.placeName ?? "-") | \(place.city ?? "-"), \(place.admin ?? "-"), \(place.country ?? "-")")
        if flag("--apple") {
            let lookup = try AppleGeocoder.debugLookup(latitude: lat, longitude: lon)
            print("apple: \(lookup.searchText)")
        }

    case "run":
        // The whole background pipeline, until there is nothing left to do.
        let engine = try FaceEngine.locateModels().map { try FaceEngine(modelsDirectory: $0) }
        if engine == nil { print("warning: face models not found; running without face recognition") }
        let pipeline = Pipeline(library: library, faceEngine: engine)
        let done = DispatchSemaphore(value: 0)
        var last = ""
        pipeline.onStatus = { status in
            if status.headline != last { last = status.headline; print("  " + status.headline) }
            if status.phase == .idle || status.phase == .waiting || status.phase == .paused { done.signal() }
        }
        pipeline.requestScan()
        pipeline.start()
        done.wait()
        pipeline.stop()

    case "labels":
        for label in Analyzer.knownLabels() { print(label) }

    default:
        die("Unknown command: \(command)")
    }
} catch {
    die("Error: \(error.localizedDescription)")
}
exit(0)
}

// Work happens off the main thread; the main thread keeps its run loop for system callbacks.
let worker = Thread { runCommand() }
worker.stackSize = 8 << 20
worker.start()
dispatchMain()
