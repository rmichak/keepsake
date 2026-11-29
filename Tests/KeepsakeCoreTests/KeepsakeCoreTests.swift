import CoreImage
import CoreText
import GRDB
import ImageIO
import CoreGraphics
import XCTest
@testable import KeepsakeCore

final class DateInferenceTests: XCTestCase {
    private func ymd(_ time: Double?) -> String? {
        guard let time else { return nil }
        let c = WallClock.components(time)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    func testDatesInFileNames() {
        XCTAssertEqual(ymd(DateInference.fromFilename("2015-07-04 12.34.56.jpg")), "2015-07-04")
        XCTAssertEqual(ymd(DateInference.fromFilename("IMG_20150704_123456.jpg")), "2015-07-04")
        XCTAssertEqual(ymd(DateInference.fromFilename("PXL_20201231_235959123.jpg")), "2020-12-31")
        XCTAssertEqual(ymd(DateInference.fromFilename("IMG-20150704-WA0001.jpg")), "2015-07-04")
        XCTAssertEqual(ymd(DateInference.fromFilename("Photo_2022-09-23_132118.jpg")), "2022-09-23")
        XCTAssertEqual(ymd(DateInference.fromFilename("Screenshot 2022-09-23 at 1.25.36 PM.png")), "2022-09-23")
    }

    func testTimeOfDayIsKept() {
        let time = DateInference.fromFilename("2015-07-04 12.34.56.jpg")!
        let c = WallClock.calendar.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSince1970: time))
        XCTAssertEqual([c.hour, c.minute, c.second], [12, 34, 56])
    }

    func testNamesWithoutDates() {
        XCTAssertNil(DateInference.fromFilename("IMG_1234.jpg"))
        XCTAssertNil(DateInference.fromFilename("DSC00042.JPG"))
        XCTAssertNil(DateInference.fromFilename("12345678.jpg"))        // not a real date
        XCTAssertNil(DateInference.fromFilename("scan 20159999.jpg"))   // month 99
    }

    func testFolderNames() {
        XCTAssertEqual(WallClock.components(DateInference.fromFolders(path: "/pics/Disney 2012/IMG_1.jpg")!).year, 2012)
        XCTAssertEqual(ymd(DateInference.fromFolders(path: "/pics/2014-10 Homecoming/a.jpg")), "2014-10-01")
        XCTAssertNil(DateInference.fromFolders(path: "/pics/Vacation/a.jpg"))
    }
}

final class QueryParserTests: XCTestCase {
    private var people: [Person] {
        var emma = Person(name: "Emma", birthDate: "2004-06-10"); emma.id = 1
        var liam = Person(name: "Liam"); liam.id = 2
        var chloe = Person(name: "Chloe Smith"); chloe.id = 3
        return [emma, liam, chloe]
    }

    private func parse(_ text: String) -> ParsedQuery { QueryParser.parse(text, people: people) }
    private func year(_ time: Double?) -> Int? { time.map { WallClock.components($0).year } }

    func testPersonAtPlace() {
        let q = parse("Find me pictures of Emma at Disney World")
        XCTAssertEqual(q.people.map(\.name), ["Emma"])
        XCTAssertEqual(q.terms.map(\.phrase), ["disney world"])
    }

    func testSeveralPeopleTogether() {
        let q = parse("Give me a picture of Liam, Emma, and Chloe together at the beach")
        XCTAssertEqual(Set(q.people.map(\.name)), ["Liam", "Emma", "Chloe Smith"])
        XCTAssertEqual(q.terms.map(\.phrase), ["beach"])
        XCTAssertFalse(q.alone)
    }

    func testMonthAndYear() {
        let q = parse("emma's birthday in july 2010")
        XCTAssertEqual(q.people.map(\.name), ["Emma"])
        XCTAssertEqual(q.terms.map(\.phrase), ["birthday"])
        XCTAssertEqual(WallClock.components(q.from!).month, 7)
        XCTAssertEqual(WallClock.components(q.until!).month, 8)
        XCTAssertEqual(year(q.from), 2010)
    }

    func testYearRange() {
        let q = parse("christmas 2015 to 2018")
        XCTAssertEqual(year(q.from), 2015)
        XCTAssertEqual(year(q.until), 2019)
        XCTAssertEqual(q.terms.map(\.phrase), ["christmas"])
    }

    func testSeason() {
        let q = parse("summer 2019 beach")
        XCTAssertEqual(WallClock.components(q.from!).month, 6)
        XCTAssertEqual(WallClock.components(q.until!).month, 9)
        XCTAssertEqual(q.terms.map(\.phrase), ["beach"])
    }

    func testAgeUsesBirthDate() {
        let q = parse("emma when she was 5")
        XCTAssertEqual(year(q.from), 2009)
        XCTAssertEqual(year(q.until), 2010)
        XCTAssertTrue(q.terms.isEmpty)
    }

    func testFlags() {
        XCTAssertEqual(parse("videos of liam").mediaType, .video)
        XCTAssertTrue(parse("liam alone").alone)
        XCTAssertTrue(parse("favorite photos of chloe").favoritesOnly)
        XCTAssertEqual(parse("favorite photos of chloe").people.map(\.name), ["Chloe Smith"])
    }

    func testBeforeAndAfter() {
        XCTAssertEqual(year(parse("liam before 2010").until), 2010)
        XCTAssertNil(parse("liam before 2010").from)
        XCTAssertEqual(year(parse("liam after 2015").from), 2016)
    }

    func testUnknownWordsBecomeSearchTerms() {
        let q = parse("liam in ocean city")
        XCTAssertEqual(q.terms.map(\.phrase), ["ocean", "city"])
    }

    func testNothingButFillerIsEmpty() {
        XCTAssertTrue(parse("show me all the pictures").isEmpty)
    }
}

final class PlaceTests: XCTestCase {
    func testNearestTown() {
        let place = Gazetteer.shared.nearest(latitude: 28.3253, longitude: -81.5331)
        XCTAssertEqual(place?.city, "Celebration")
        XCTAssertEqual(place?.admin, "Florida")
        XCTAssertEqual(place?.metro, "Orlando")
    }

    func testOpenOceanHasNoTown() {
        XCTAssertNil(Gazetteer.shared.nearest(latitude: 30.0, longitude: -45.0))
    }

    func testLandmarks() {
        XCTAssertEqual(Landmarks.containing(latitude: 28.4177, longitude: -81.5812).first?.name, "Magic Kingdom")
        // Somewhere on Disney property that isn't a park still counts as Disney World.
        XCTAssertEqual(Landmarks.containing(latitude: 28.40, longitude: -81.57).first?.name, "Walt Disney World")
        XCTAssertTrue(Landmarks.containing(latitude: 38.75, longitude: -77.47).isEmpty)
    }

    func testVideoLocationString() {
        let parsed = MetadataExtractor.parseISO6709("+28.4177-081.5812+005.000/")
        XCTAssertEqual(parsed?.0 ?? 0, 28.4177, accuracy: 0.0001)
        XCTAssertEqual(parsed?.1 ?? 0, -81.5812, accuracy: 0.0001)
    }
}

final class FaceGeometryTests: XCTestCase {
    func testAlignmentRecoversRotationScaleAndShift() {
        // Take the canonical keypoints, rotate/scale/shift them, and check the solver maps them back.
        let moved = FaceEngine.template.map { p -> CGPoint in
            let angle = 0.4, scale = 3.2
            return CGPoint(x: scale * (cos(angle) * p.x - sin(angle) * p.y) + 500, y: scale * (sin(angle) * p.x + cos(angle) * p.y) + 300)
        }
        let transform = FaceEngine.similarityTransform(from: moved, to: FaceEngine.template)
        for (source, target) in zip(moved, FaceEngine.template) {
            let mapped = source.applying(transform)
            XCTAssertEqual(mapped.x, target.x, accuracy: 0.01)
            XCTAssertEqual(mapped.y, target.y, accuracy: 0.01)
        }
    }

    func testTimePenaltyIsSteepForChildren() {
        let year = 365.25 * 86400.0
        let birth = 0.0
        let child = PersonMatcher.timePenalty(faceTime: 6 * year, exampleTime: 10 * year, birth: birth)
        let adult = PersonMatcher.timePenalty(faceTime: 30 * year, exampleTime: 34 * year, birth: birth)
        XCTAssertGreaterThan(child, adult * 5)
        XCTAssertEqual(PersonMatcher.timePenalty(faceTime: nil, exampleTime: 10 * year, birth: birth), 0)
    }
}

final class ApplePhotosTests: XCTestCase {
    func testItemPathsRoundTrip() {
        // Photos identifiers contain slashes; the file name is always the last part.
        let path = ApplePhotos.itemPath(identifier: "9F983DBA-EC35-42B8-8773-B597CF782EDD/L0/001", filename: "IMG_1234.HEIC")
        XCTAssertTrue(ApplePhotos.isPhotosPath(path))
        let parsed = ApplePhotos.parse(path)
        XCTAssertEqual(parsed?.identifier, "9F983DBA-EC35-42B8-8773-B597CF782EDD/L0/001")
        XCTAssertEqual(parsed?.filename, "IMG_1234.HEIC")
        XCTAssertNil(ApplePhotos.parse("/Users/someone/Pictures/IMG_1234.HEIC"))
    }

    func testPhotosLibraryFolderBecomesThePhotosSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keepsake-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try Library(root: root.appendingPathComponent("Library"))
        // Adding the Photos library package must not scan its folder of previews.
        let source = try Scanner(library: library).addSource(path: "/Users/someone/Pictures/Photos Library.photoslibrary")
        XCTAssertTrue(source.isApplePhotos)
        XCTAssertEqual(source.path, ApplePhotos.sourcePath)
        XCTAssertEqual(try Scanner(library: library).addApplePhotos().id, source.id)   // adding twice gives the same source
    }

    func testCloudProviderNames() {
        XCTAssertEqual(Ingestor.cloudProviderName(for: "/Users/a/Library/CloudStorage/OneDrive-Personal/Pictures/x.jpg"), "OneDrive")
        XCTAssertEqual(Ingestor.cloudProviderName(for: "/Users/a/Library/CloudStorage/GoogleDrive-someone@example.com/My Drive/x.jpg"), "Google Drive")
        XCTAssertEqual(Ingestor.cloudProviderName(for: "/Users/a/Pictures/x.jpg"), "the cloud service")
    }
}

final class PipelineTests: XCTestCase {
    func testPermissionGroupsKeepServicesApart() {
        let home = NSHomeDirectory()
        XCTAssertNil(Pipeline.permissionGroup(home + "/Dropbox/pictures"))
        XCTAssertEqual(Pipeline.permissionGroup(ApplePhotos.sourcePath), "photos")
        let oneDriveA = Pipeline.permissionGroup(home + "/Library/CloudStorage/OneDrive-Personal/Pictures")
        let oneDriveB = Pipeline.permissionGroup(home + "/Library/CloudStorage/OneDrive-Personal/Videos")
        let google = Pipeline.permissionGroup(home + "/Library/CloudStorage/GoogleDrive-someone@example.com/My Drive")
        XCTAssertEqual(oneDriveA, oneDriveB)      // one question covers both folders
        XCTAssertNotEqual(oneDriveA, google)      // a different service is a different question
        XCTAssertNotNil(Pipeline.permissionGroup("/Volumes/Backup/Photos"))
    }

    func testSecondPipelineWaitsForTheFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keepsake-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try Library(root: root)

        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var phases: [Pipeline.Phase] = []
            func add(_ phase: Pipeline.Phase) { lock.lock(); phases.append(phase); lock.unlock() }
            var all: [Pipeline.Phase] { lock.lock(); defer { lock.unlock() }; return phases }
        }

        let first = Pipeline(library: library, faceEngine: nil)
        let firstSeen = Seen()
        first.onStatus = { firstSeen.add($0.phase) }
        first.start()
        let idle = expectation(description: "first pipeline reaches idle")
        DispatchQueue.global().async {
            while !firstSeen.all.contains(.idle) { usleep(50_000) }
            idle.fulfill()
        }
        wait(for: [idle], timeout: 20)

        // A second worker on the same library must hold off rather than run alongside.
        let second = Pipeline(library: try Library(root: root), faceEngine: nil)
        let secondSeen = Seen()
        second.onStatus = { secondSeen.add($0.phase) }
        second.start()
        let waiting = expectation(description: "second pipeline waits")
        DispatchQueue.global().async {
            while !secondSeen.all.contains(.waiting) { usleep(50_000) }
            waiting.fulfill()
        }
        wait(for: [waiting], timeout: 20)
        XCTAssertFalse(secondSeen.all.contains(.idle))
        first.stop()
        second.stop()
    }
}

final class ImportTests: XCTestCase {
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("keepsake-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Library originals are read-only; make them writable so the folder can be removed.
        if let files = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil) {
            for case let url as URL in files { chmod(url.path, 0o755) }
        }
        try? FileManager.default.removeItem(at: work)
    }

    /// Writes a small JPEG whose content depends on `seed`, so different seeds are different photos.
    private func makePhoto(_ url: URL, seed: Int, size: Int = 96) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<12 {
            let v = CGFloat((seed * 37 + i * 61) % 255) / 255
            ctx.setFillColor(CGColor(red: v, green: 1 - v, blue: CGFloat((seed + i) % 5) / 5, alpha: 1))
            ctx.fill(CGRect(x: (seed * 7 + i * 13) % size, y: (seed * 3 + i * 29) % size, width: 20 + (seed + i) % 30, height: 20 + (seed * i) % 30))
        }
        XCTAssertTrue(ImageLoader.writeJPEG(ctx.makeImage()!, to: url, quality: 0.9))
    }

    func testImportDeduplicatesVerifiesAndLeavesSourcesAlone() throws {
        let source = work.appendingPathComponent("Source")
        try makePhoto(source.appendingPathComponent("2015-07-04 10.00.00.jpg"), seed: 1)
        try makePhoto(source.appendingPathComponent("Trip/IMG_0001.jpg"), seed: 2)
        // The same picture again under another name, plus an online-only placeholder and a non-photo.
        try FileManager.default.copyItem(at: source.appendingPathComponent("Trip/IMG_0001.jpg"), to: source.appendingPathComponent("Trip/IMG_0001 copy.jpg"))
        FileManager.default.createFile(atPath: source.appendingPathComponent("Trip/cloud-only.jpg").path, contents: Data())
        try Data("notes".utf8).write(to: source.appendingPathComponent("Trip/notes.txt"))

        func snapshot() throws -> [String: Data] {
            var result: [String: Data] = [:]
            for case let url as URL in FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil)! where !url.hasDirectoryPath {
                result[url.path] = try Data(contentsOf: url)
            }
            return result
        }
        let before = try snapshot()

        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        let added = try scanner.addSource(path: source.path)
        let summary = try scanner.scan(added)
        XCTAssertEqual(summary.media, 4)
        XCTAssertEqual(summary.unavailable, 1)
        XCTAssertEqual(summary.other, 1)

        let ingestor = Ingestor(library: library)
        let pending = try library.db.read { try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile WHERE status = 'pending'") }
        XCTAssertEqual(pending.count, 3)
        for file in pending { _ = ingestor.ingest(file) }

        let account = try XCTUnwrap(try library.sourceAccounts().first)
        XCTAssertEqual(account.imported, 2)
        XCTAssertEqual(account.duplicates, 1)
        XCTAssertEqual(account.unavailable, 1)
        XCTAssertEqual(account.errors, 0)
        // A folder with a picture that was never downloaded must not be reported as safe.
        XCTAssertFalse(account.fullyAccountedFor)

        // Every library file matches its recorded fingerprint and sits under its year/month.
        let assets = try library.assets(in: .all)
        XCTAssertEqual(assets.count, 2)
        for asset in assets {
            XCTAssertEqual(try Ingestor.sha256(of: library.url(for: asset)), asset.sha256)
        }
        // A date in the file name is only a suggestion: the photo's date is unknown until the user accepts it.
        XCTAssertTrue(assets.contains {
            $0.relPath == "Originals/Undated/2015-07-04 10.00.00.jpg" && $0.takenAt == nil && $0.suggestedDateSource == .filename
                && $0.suggestedTakenAt == WallClock.make(year: 2015, month: 7, day: 4, hour: 10)
        })
        XCTAssertTrue(try library.verifyOriginals().isEmpty)

        // The source folder is byte-for-byte what it was.
        XCTAssertEqual(try snapshot(), before)

        // Once the placeholder is gone, the folder is fully accounted for.
        try FileManager.default.removeItem(at: source.appendingPathComponent("Trip/cloud-only.jpg"))
        _ = try scanner.scan(added)
        XCTAssertTrue(try XCTUnwrap(try library.sourceAccounts().first).fullyAccountedFor)

        // Scanning again finds nothing new.
        let again = try scanner.scan(added)
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.changed, 0)
    }

    func testOriginalsCanMoveToAnotherFolder() throws {
        let source = work.appendingPathComponent("Pics")
        try makePhoto(source.appendingPathComponent("2015-07-04 10.00.00.jpg"), seed: 11)
        try makePhoto(source.appendingPathComponent("2016-01-02 09.00.00.jpg"), seed: 12)
        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        let added = try scanner.addSource(path: source.path)
        _ = try scanner.scan(added)
        var ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        let before = try library.assets(in: .all)
        XCTAssertEqual(before.count, 2)
        XCTAssertTrue(before.allSatisfy { library.url(for: $0).path.hasPrefix(library.root.path) })

        // Give the originals a new home. Until they are moved, they are still found in the old one.
        let elsewhere = work.appendingPathComponent("Big Drive/Keepsake Originals")
        try library.setOriginalsLocation(elsewhere)
        XCTAssertTrue(library.originalsMoved)
        XCTAssertFalse(library.originalsInCloud)
        XCTAssertEqual(OriginalsStore.waitingToMove(library: library), 2)
        for asset in before { XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: asset).path)) }

        // Originals only move once they have been analysed (analysis must never wait on the other place).
        XCTAssertEqual(OriginalsStore.relocateNext(library: library, limit: 10).moved, 0)
        let analyzer = Analyzer(library: library, faces: nil)
        for asset in before { analyzer.analyze(assetId: asset.id!) }

        // Move them: copied, verified against the import fingerprint, old copy removed.
        let result = OriginalsStore.relocateNext(library: library, limit: 10)
        XCTAssertEqual(result.moved, 2)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(OriginalsStore.waitingToMove(library: library), 0)
        for asset in before {
            let url = library.url(for: asset)
            XCTAssertTrue(url.path.hasPrefix(elsewhere.path))
            XCTAssertEqual(try Ingestor.sha256(of: url), asset.sha256)
            XCTAssertFalse(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(asset.relPath).path))
        }
        XCTAssertTrue(try library.verifyOriginals().isEmpty)

        // A new photo lands in the library folder first, then moves over like the rest.
        try makePhoto(source.appendingPathComponent("2017-03-03 08.00.00.jpg"), seed: 13)
        _ = try scanner.scan(added)
        ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile WHERE status = 'pending'") }) { _ = ingestor.ingest(file) }
        let newest = try XCTUnwrap(try library.assets(in: .all).first { $0.originalName.hasPrefix("2017") })
        XCTAssertTrue(library.url(for: newest).path.hasPrefix(library.root.path))
        analyzer.analyze(assetId: newest.id!)
        XCTAssertEqual(OriginalsStore.relocateNext(library: library, limit: 10).moved, 1)
        // Its date is only suggested by its name, so it is kept with the other photos of unknown date.
        XCTAssertEqual(library.url(for: newest).path, elsewhere.appendingPathComponent("Undated/2017-03-03 08.00.00.jpg").path)

        // Nothing is "released" for an ordinary folder: that only applies to cloud drives.
        XCTAssertEqual(OriginalsStore.releaseUploaded(library: library).released, 0)
        XCTAssertEqual(OriginalsStore.state(of: library.url(for: newest)), .local)
    }

    /// A cloud app can change where it keeps its folder (Dropbox moving into ~/Library/CloudStorage).
    /// Telling Keepsake the folder moved must keep what was imported accounted for without reading
    /// it again, and pick up files that were empty placeholders before and have content now.
    func testMovingASourceKeepsImportedFilesAndPicksUpFormerPlaceholders() throws {
        // "e" + combining accent: file systems hand back names in this decomposed form.
        let old = work.appendingPathComponent("Old Cafe\u{301}/pictures")
        try makePhoto(old.appendingPathComponent("a.jpg"), seed: 11)
        try makePhoto(old.appendingPathComponent("Trip/b.jpg"), seed: 12)
        FileManager.default.createFile(atPath: old.appendingPathComponent("Trip/c.jpg").path, contents: Data())

        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        let source = try scanner.addSource(path: old.path)
        _ = try scanner.scan(source)
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile WHERE status = 'pending'") }) { _ = ingestor.ingest(file) }
        let before = try library.db.read { try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile ORDER BY id") }
        XCTAssertEqual(before.map(\.status.rawValue).sorted(), ["imported", "imported", "unavailable"])
        let sourceId = try XCTUnwrap(source.id)

        // The same folder at its new place: the two real files unchanged, the placeholder now a real photo.
        let new = work.appendingPathComponent("CloudStorage/Dropbox/pictures")
        try FileManager.default.createDirectory(at: new.appendingPathComponent("Trip"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: old.appendingPathComponent("a.jpg"), to: new.appendingPathComponent("a.jpg"))
        try FileManager.default.copyItem(at: old.appendingPathComponent("Trip/b.jpg"), to: new.appendingPathComponent("Trip/b.jpg"))
        try makePhoto(new.appendingPathComponent("Trip/c.jpg"), seed: 13)

        // A folder that holds none of the known photos is refused: it is not the same folder.
        let unrelated = work.appendingPathComponent("Unrelated")
        try makePhoto(unrelated.appendingPathComponent("z.jpg"), seed: 14)
        XCTAssertThrowsError(try scanner.moveSource(id: sourceId, to: unrelated.path))
        // So is a folder Keepsake already reads.
        let other = try scanner.addSource(path: unrelated.path)
        XCTAssertThrowsError(try scanner.moveSource(id: sourceId, to: unrelated.path, force: true))
        try library.removeSource(id: try XCTUnwrap(other.id))
        XCTAssertEqual(try library.db.read { try Source.fetchOne($0, key: sourceId)?.path }, source.path, "a refused move changes nothing")

        // Before moving, Keepsake can say how much of what it knows is at the new place.
        XCTAssertEqual(try scanner.checkMove(id: sourceId, to: unrelated.path).present, 0)
        let check = try scanner.checkMove(id: sourceId, to: new.path)
        XCTAssertEqual(check.known, 3)
        XCTAssertTrue(check.allPresent)

        let moved = try scanner.moveSource(id: sourceId, to: new.path)
        XCTAssertEqual(moved.id, sourceId)
        XCTAssertEqual(moved.path, new.standardizedFileURL.path)

        let after = try library.db.read { try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile ORDER BY id") }
        XCTAssertEqual(after.count, before.count)
        for (was, now) in zip(before, after) {
            XCTAssertEqual(now.id, was.id)
            let relative = try XCTUnwrap(was.path.components(separatedBy: "/pictures/").last)
            XCTAssertTrue(now.path.hasSuffix("/CloudStorage/Dropbox/pictures/" + relative), "every recorded file follows the folder: \(now.path)")
            XCTAssertFalse(now.path.contains("Old Caf"))
            XCTAssertEqual(now.status, was.status)
            XCTAssertEqual(now.assetId, was.assetId)
            XCTAssertEqual(now.sha256, was.sha256)
        }

        // A look through the old place that was already under way when the folder moved must not
        // write what it found: no file recorded twice, nothing marked as gone.
        _ = try scanner.scan(source)
        XCTAssertEqual(try library.db.read { try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile ORDER BY id") }.map(\.path), after.map(\.path))
        XCTAssertEqual(try library.db.read { try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile ORDER BY id") }.map(\.status), after.map(\.status))

        // Looking through the folder at its new place: nothing already imported is queued again.
        let summary = try scanner.scan(moved)
        XCTAssertEqual(summary.media, 3)
        XCTAssertEqual(summary.unavailable, 0)
        let rescanned = try library.db.read { try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile ORDER BY id") }
        XCTAssertEqual(rescanned.count, 3, "no file is recorded twice")
        XCTAssertEqual(rescanned.filter { $0.status == .imported }.map(\.id), before.filter { $0.status == .imported }.map(\.id))
        let pending = rescanned.filter { $0.status == .pending }
        XCTAssertEqual(pending.map { ($0.path as NSString).lastPathComponent }, ["c.jpg"], "only the former placeholder is new work")

        for file in pending { _ = ingestor.ingest(file) }
        let account = try XCTUnwrap(try library.sourceAccounts().first)
        XCTAssertEqual(account.imported, 3)
        XCTAssertEqual(account.unavailable, 0)
        XCTAssertTrue(account.fullyAccountedFor)
        XCTAssertEqual(try library.assets(in: .all).count, 3)

        // The old place was only ever read: its placeholder is still an empty file.
        XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent("Trip/c.jpg")).count, 0)
    }

    /// Regrouping every unnamed face takes minutes on a real library (3 on 83,000 faces), while
    /// the user keeps setting groups aside and naming them.
    func testSettingFacesAsideSticksWhileGroupsAreRebuilt() throws {
        let source = work.appendingPathComponent("Source")
        for seed in 1...3 { try makePhoto(source.appendingPathComponent("p\(seed).jpg"), seed: seed) }
        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        let assets = try library.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM asset ORDER BY id") }

        // Faces of three strangers; each one's fingerprints are alike and unlike the others'.
        func addFaces(_ count: Int, person axis: Int) throws -> [Int64] {
            try (0..<count).map { n in
                var v = [Float](repeating: 0, count: 512)
                v[axis] = 1
                v[100 + axis * 20 + n] = 0.2
                let length = sqrt(v.reduce(0) { $0 + $1 * $1 })
                return try library.db.write { db in
                    var face = Face(id: nil, assetId: assets[n % assets.count], x: 0.3, y: 0.3, w: 0.2, h: 0.2, detScore: 0.9, quality: 0.8,
                                    embedding: Embedding.data(v.map { $0 / length }), personId: nil, assignSource: nil, assignScore: nil,
                                    suggestedPersonId: nil, suggestedScore: nil, clusterId: nil, ignored: false)
                    try face.insert(db)
                    return face.id!
                }
            }
        }
        let a = try addFaces(3, person: 0), b = try addFaces(5, person: 1)
        try FaceClustering.recluster(library: library)
        let store = PeopleStore(library: library)
        let shown = try store.clusters(minimumSize: 2)
        XCTAssertEqual(shown.map { Set($0.faceIds) }, [Set(b), Set(a)])

        // A regroup starts; the user sets A's group aside meanwhile; the regroup finishes.
        let plan = try FaceClustering.plan(library: library)
        try store.setIgnored(faceIds: try store.stillWaiting(shown[1].faceIds), true)
        try FaceClustering.apply(plan, library: library)
        XCTAssertEqual(try store.clusters(minimumSize: 2).map { Set($0.faceIds) }, [Set(b)], "A stays set aside")

        // A list loaded before a regroup that renumbers the groups: C grows past B and takes its number.
        let list = try store.clusters(minimumSize: 2)
        let c = try addFaces(6, person: 2)
        try FaceClustering.recluster(library: library)
        XCTAssertEqual(Set(try store.faceIds(inCluster: list[0].id)), Set(c), "B's old number is C's now")
        // Setting aside the card for B, as it was shown, sets aside B and nobody else.
        try store.setIgnored(faceIds: try store.stillWaiting(list[0].faceIds), true)
        XCTAssertEqual(try store.clusters(minimumSize: 2).map { Set($0.faceIds) }, [Set(c)])
        // And faces named or set aside since a card was shown are left as they are.
        XCTAssertEqual(try store.stillWaiting(list[0].faceIds), [])

        // "I've named everyone I know — set the rest aside", pressed while a regroup is running.
        let running = try FaceClustering.plan(library: library)
        XCTAssertGreaterThan(try store.setAsideAllUnnamedGroups(), 0)
        try FaceClustering.apply(running, library: library)
        XCTAssertEqual(try store.clusters(minimumSize: 2).count, 0, "everything set aside stays set aside")
        try FaceClustering.recluster(library: library)
        XCTAssertEqual(try store.clusters(minimumSize: 2).count, 0, "and a later regroup doesn't bring it back")
    }

    /// Importing must stop for lack of room on either measure: the space macOS could reclaim,
    /// and the space that is actually free. A slow cloud upload shows up only in the second.
    func testWrongFacesCanBeRemovedOrMovedAndTheChangeUndone() throws {
        let source = work.appendingPathComponent("Source")
        for seed in 1...3 { try makePhoto(source.appendingPathComponent("2011-0\(seed)-01 10.00.00.jpg"), seed: seed) }
        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile WHERE status = 'pending'") }) { _ = ingestor.ingest(file) }
        let assets = try library.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM asset ORDER BY id") }
        XCTAssertEqual(assets.count, 3)

        let store = PeopleStore(library: library)
        let theo = try store.person(named: "Theo").id!
        let chloe = try store.person(named: "Chloe").id!
        func addFace(_ asset: Int64, person: Int64?, source: FaceAssignSource?, score: Double? = nil, suggested: Int64? = nil) throws -> Int64 {
            try library.db.write { db in
                var face = Face(id: nil, assetId: asset, x: 0.3, y: 0.3, w: 0.2, h: 0.2, detScore: 0.9, quality: 0.8,
                                embedding: Data(count: 2048), personId: person, assignSource: source, assignScore: score,
                                suggestedPersonId: suggested, suggestedScore: suggested == nil ? nil : 0.4, clusterId: nil, ignored: false)
                try face.insert(db)
                return face.id!
            }
        }
        let confirmed = try addFace(assets[0], person: theo, source: .confirmed)
        let auto = try addFace(assets[1], person: theo, source: .auto, score: 0.52)
        let suggested = try addFace(assets[2], person: nil, source: nil, suggested: theo)
        try store.tag(assetId: assets[2], personId: theo)
        let tagOnly = try library.db.read { try Int64.fetchOne($0, sql: "SELECT id FROM face WHERE w = 0 AND personId = ?", arguments: [theo])! }
        var person = try library.db.read { try Person.fetchOne($0, key: theo)! }
        person.coverFaceId = confirmed
        try store.update(person)
        XCTAssertEqual(try library.assets(in: .person(theo)).count, 3)

        func face(_ id: Int64) throws -> Face? { try library.db.read { try Face.fetchOne($0, key: id) } }
        func rejections(_ id: Int64) throws -> Set<Int64> {
            Set(try library.db.read { try Int64.fetchAll($0, sql: "SELECT personId FROM faceRejection WHERE faceId = ?", arguments: [id]) })
        }
        func cover(_ id: Int64) throws -> Int64? { try library.db.read { try Person.fetchOne($0, key: id)?.coverFaceId } }

        // "None of these are Theo."
        let everything = [confirmed, auto, suggested, tagOnly]
        let before = try store.snapshot(faceIds: everything)
        try store.reject(faceIds: everything, personId: theo)
        XCTAssertNil(try face(confirmed)?.personId)
        XCTAssertNil(try face(auto)?.personId)
        XCTAssertNil(try face(suggested)?.suggestedPersonId)
        XCTAssertNil(try face(tagOnly), "a name added by hand with no face is removed outright")
        XCTAssertEqual(try rejections(confirmed), [theo])
        XCTAssertEqual(try rejections(suggested), [theo])
        XCTAssertNil(try cover(theo), "the cover photo was one of the wrong faces")
        XCTAssertEqual(try library.assets(in: .person(theo)).count, 0)
        XCTAssertEqual(try SearchEngine(library: library).search("Theo").total, 0, "searches no longer find them")

        // Undo puts back exactly what was there.
        try store.restore(before)
        XCTAssertEqual(try face(confirmed)?.personId, theo)
        XCTAssertEqual(try face(confirmed)?.assignSource, .confirmed)
        XCTAssertEqual(try face(auto)?.assignSource, .auto)
        XCTAssertEqual(try face(auto)?.assignScore, 0.52)
        XCTAssertEqual(try face(suggested)?.suggestedPersonId, theo)
        XCTAssertEqual(try face(tagOnly)?.personId, theo)
        XCTAssertEqual(try rejections(confirmed), [])
        XCTAssertEqual(try cover(theo), confirmed)
        XCTAssertEqual(try library.assets(in: .person(theo)).count, 3)

        // "These aren't Theo, they're Chloe": works for named faces and for suggestions.
        try store.move(faceIds: [confirmed, suggested], from: theo, to: chloe)
        XCTAssertEqual(try face(confirmed)?.personId, chloe)
        XCTAssertEqual(try face(confirmed)?.assignSource, .manual)
        XCTAssertEqual(try face(suggested)?.personId, chloe)
        XCTAssertNil(try face(suggested)?.suggestedPersonId)
        XCTAssertEqual(try rejections(confirmed), [theo], "Theo is remembered as wrong for it")
        XCTAssertEqual(try face(auto)?.personId, theo, "faces not chosen are left alone")
        XCTAssertEqual(try library.assets(in: .person(chloe)).count, 2)
    }

    func testImportWaitsWhenEitherMeasureOfFreeSpaceIsShort() throws {
        let gb: Int64 = 1_073_741_824
        func room(_ needed: Int64, reclaimable: Int64, now: Int64) -> Bool {
            Ingestor.hasRoom(needed: needed, reclaimableFree: reclaimable, freeNow: now, reserve: 25 * gb, floor: 8 * gb)
        }
        XCTAssertTrue(room(1 * gb, reclaimable: 70 * gb, now: 17 * gb))
        XCTAssertFalse(room(1 * gb, reclaimable: 25 * gb, now: 17 * gb), "would dip into the reserve")
        XCTAssertFalse(room(1 * gb, reclaimable: 70 * gb, now: 8 * gb), "plenty reclaimable, but too little actually free")
        XCTAssertTrue(room(1 * gb, reclaimable: 26 * gb, now: 9 * gb), "exactly at both limits is still room")
        XCTAssertFalse(room(10 * gb, reclaimable: 70 * gb, now: 17 * gb), "one large file must not take the disk below the floor")

        // The floor comes from settings and never exceeds the reserve.
        let library = try Library(root: work.appendingPathComponent("Library"))
        XCTAssertEqual(Ingestor.spaceLimits(for: library).reserve, 10 * gb)
        XCTAssertEqual(Ingestor.spaceLimits(for: library).floor, 8 * gb)
        library.setSetting("reserveGB", "4")
        XCTAssertEqual(Ingestor.spaceLimits(for: library).floor, 4 * gb)
        library.setSetting("reserveGB", "25")
        library.setSetting("minFreeGB", "12")
        XCTAssertEqual(Ingestor.spaceLimits(for: library).reserve, 25 * gb)
        XCTAssertEqual(Ingestor.spaceLimits(for: library).floor, 12 * gb)
    }

    func testOriginalsFolderInsideASourceIsNotScanned() throws {
        // The originals may be kept in a cloud drive that is also being imported from.
        let drive = work.appendingPathComponent("Drive")
        try makePhoto(drive.appendingPathComponent("Family/2015-07-04 10.00.00.jpg"), seed: 41)
        let library = try Library(root: work.appendingPathComponent("Library"))
        try library.setOriginalsLocation(drive.appendingPathComponent("Keepsake Originals"))
        let scanner = Scanner(library: library)
        let added = try scanner.addSource(path: drive.path)
        _ = try scanner.scan(added)
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        let asset = try XCTUnwrap(try library.assets(in: .all).first)
        Analyzer(library: library, faces: nil).analyze(assetId: asset.id!)
        XCTAssertEqual(OriginalsStore.relocateNext(library: library, limit: 10).moved, 1)
        XCTAssertTrue(library.url(for: asset).path.hasPrefix(drive.appendingPathComponent("Keepsake Originals").path))

        // Looking through the drive again must not find Keepsake's own copy as a new photo.
        let again = try scanner.scan(added)
        XCTAssertEqual(again.media, 1)
        XCTAssertEqual(again.added, 0)
        XCTAssertThrowsError(try scanner.addSource(path: drive.appendingPathComponent("Keepsake Originals").path))
    }

    func testOriginalsStayPutBeyondTheAllowedSpace() throws {
        let source = work.appendingPathComponent("Pics")
        for seed in 31...34 { try makePhoto(source.appendingPathComponent("2018-0\(seed - 30)-01 10.00.00.jpg"), seed: seed, size: 300) }
        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        _ = try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        let analyzer = Analyzer(library: library, faces: nil)
        let assets = try library.assets(in: .all)
        for asset in assets { analyzer.analyze(assetId: asset.id!) }

        // Allow room for about two of the four photos in the other place.
        let sizes = assets.map(\.fileSize).sorted()
        let allowance = sizes[0] + sizes[1] + sizes[1] / 2
        try library.setOriginalsLocation(work.appendingPathComponent("Small Drive/Keepsake Originals"))
        library.setSetting("originalsLimitGB", String(Double(allowance) / 1_000_000_000))

        _ = OriginalsStore.relocateNext(library: library, limit: 10)
        _ = OriginalsStore.relocateNext(library: library, limit: 10)
        let moved = OriginalsStore.movedBytes(library: library)
        XCTAssertGreaterThan(moved, 0)
        XCTAssertLessThanOrEqual(moved, allowance)
        // The rest are still safely in the library folder, and still served from there.
        XCTAssertGreaterThan(OriginalsStore.waitingToMove(library: library), 0)
        for asset in assets { XCTAssertEqual(try Ingestor.sha256(of: library.url(for: asset)), asset.sha256) }
    }

    func testMoveNeverRemovesAnOriginalWhoseCopyIsNotVerified() throws {
        let source = work.appendingPathComponent("Pics")
        try makePhoto(source.appendingPathComponent("2015-07-04 10.00.00.jpg"), seed: 21)
        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        _ = try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        let asset = try XCTUnwrap(try library.assets(in: .all).first)
        let original = library.url(for: asset)
        Analyzer(library: library, faces: nil).analyze(assetId: asset.id!)

        // The new home already has a different file under the same name.
        let elsewhere = work.appendingPathComponent("Other Drive/Keepsake Originals")
        try library.setOriginalsLocation(elsewhere)
        let squatter = library.url(forRelPath: asset.relPath)
        try FileManager.default.createDirectory(at: squatter.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not the photo".utf8).write(to: squatter)

        let result = OriginalsStore.relocateNext(library: library, limit: 10)
        XCTAssertEqual(result.moved, 0)
        XCTAssertEqual(result.failed, 1)
        // Both files are untouched, and the photo is still intact where it was.
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertEqual(try Ingestor.sha256(of: original), asset.sha256)
        XCTAssertEqual(try Data(contentsOf: squatter), Data("not the photo".utf8))
        // And the library still serves the real photo, not the stranger with its name.
        XCTAssertEqual(library.url(for: asset).path, original.path)
    }

    func testCloudFoldersAreRecognised() {
        let home = NSHomeDirectory()
        XCTAssertTrue(Library.isCloudFolder(URL(fileURLWithPath: home + "/Library/CloudStorage/GoogleDrive-someone@example.com/My Drive/Keepsake Originals")))
        XCTAssertTrue(Library.isCloudFolder(URL(fileURLWithPath: home + "/Library/Mobile Documents/com~apple~CloudDocs/Keepsake Originals")))
        XCTAssertFalse(Library.isCloudFolder(URL(fileURLWithPath: home + "/Pictures/Keepsake Library/Originals")))
        XCTAssertFalse(Library.isCloudFolder(URL(fileURLWithPath: "/Volumes/Big Drive/Keepsake Originals")))
    }

    func testFolderNamesAreSearchable() throws {
        let source = work.appendingPathComponent("Pics")
        try makePhoto(source.appendingPathComponent("Disney 2012/IMG_0001.jpg"), seed: 5)
        try makePhoto(source.appendingPathComponent("Homecoming 2014/IMG_0002.jpg"), seed: 6)
        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        _ = try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }

        let engine = SearchEngine(library: library)
        XCTAssertEqual(try engine.search("disney world").total, 1)
        XCTAssertEqual(try engine.search("homecoming").total, 1)
        // The folder's year is only a suggestion: a search by date finds the photo once the user accepts it.
        XCTAssertEqual(try engine.search("pictures from 2012").total, 0)
        try library.acceptSuggestedDates(assetIds: try library.assets(in: .noDate).compactMap(\.id))
        XCTAssertEqual(try engine.search("pictures from 2012").total, 1)
        let none = try engine.search("graduation")
        XCTAssertEqual(none.total, 0)
        XCTAssertEqual(none.unmatched, ["graduation"])
    }

    func testResizedCopyIsFoundAsLookAlike() throws {
        let source = work.appendingPathComponent("Pics")
        let original = source.appendingPathComponent("big.jpg")
        try makePhoto(original, seed: 9, size: 400)
        let small = ImageLoader.resized(ImageLoader.loadImage(url: original, maxPixel: 400)!, maxPixel: 120)!
        ImageLoader.writeJPEG(small, to: source.appendingPathComponent("small.jpg"), quality: 0.6)
        try makePhoto(source.appendingPathComponent("other.jpg"), seed: 31, size: 400)

        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        _ = try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        let analyzer = Analyzer(library: library, faces: nil)
        for asset in try library.assets(in: .all) { analyzer.analyze(assetId: asset.id!) }

        XCTAssertEqual(try NearDuplicates.regroup(library: library), 1)
        let group = try XCTUnwrap(try NearDuplicates.groups(library: library).first)
        XCTAssertEqual(Set(group.assets.map(\.originalName)), ["big.jpg", "small.jpg"])
        XCTAssertEqual(group.assets.first { $0.id == group.bestId }?.originalName, "big.jpg")   // the larger one is kept

        try NearDuplicates.resolve(library: library, groupId: group.id, keepId: group.bestId)
        XCTAssertEqual(Set(try library.assets(in: .all).map(\.originalName)), ["big.jpg", "other.jpg"])
        // Hidden, not deleted: the file is still in the library.
        let hidden = try XCTUnwrap(try library.assets(in: .hiddenDuplicates).first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: hidden).path))
    }
}

final class PhotoDateTests: XCTestCase {
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("keepsake-dates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let files = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil) {
            for case let url as URL in files { chmod(url.path, 0o755) }
        }
        try? FileManager.default.removeItem(at: work)
    }

    private func ymd(_ time: Double?) -> String? {
        guard let time else { return nil }
        let c = WallClock.components(time)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    /// A busy, photo-like picture, optionally with text drawn on it.
    private func picture(width: Int = 1600, height: Int = 1067, seed: Int = 1, draw: ((CGContext) -> Void)? = nil) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.25, green: 0.3, blue: 0.35, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for i in 0..<40 {
            let v = CGFloat((seed * 37 + i * 61) % 255) / 255
            ctx.setFillColor(CGColor(red: v, green: 1 - v, blue: CGFloat((seed + i) % 5) / 5, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: (seed * 7 + i * 113) % width, y: (seed * 3 + i * 79) % height, width: 60 + (seed + i * 17) % 200, height: 60 + (seed * i * 13) % 200))
        }
        draw?(ctx)
        return ctx.makeImage()!
    }

    /// Draws digits the way a camera back does: seven lit segments each, in orange.
    private func drawStamp(_ text: String, in ctx: CGContext, x: CGFloat, y: CGFloat, height h: CGFloat) {
        let segments: [Character: [Int]] = [
            "0": [0, 1, 2, 4, 5, 6], "1": [2, 5], "2": [0, 2, 3, 4, 6], "3": [0, 2, 3, 5, 6], "4": [1, 2, 3, 5],
            "5": [0, 1, 3, 5, 6], "6": [0, 1, 3, 4, 5, 6], "7": [0, 2, 5], "8": [0, 1, 2, 3, 4, 5, 6], "9": [0, 1, 2, 3, 5, 6],
        ]
        let w = h * 0.5, t = h * 0.11
        ctx.setFillColor(CGColor(red: 1, green: 0.55, blue: 0.1, alpha: 1))
        var cursor = x
        for c in text {
            if c == " " { cursor += w * 0.8; continue }
            if c == "'" {
                ctx.fill(CGRect(x: cursor, y: y + h * 0.75, width: t, height: h * 0.25))
                cursor += w * 0.45
                continue
            }
            let top = y + h, mid = y + h / 2
            let rects = [
                CGRect(x: cursor + t, y: top - t, width: w - 2 * t, height: t),        // 0 top
                CGRect(x: cursor, y: mid, width: t, height: h / 2 - t),                // 1 upper left
                CGRect(x: cursor + w - t, y: mid, width: t, height: h / 2 - t),        // 2 upper right
                CGRect(x: cursor + t, y: mid - t / 2, width: w - 2 * t, height: t),    // 3 middle
                CGRect(x: cursor, y: y + t, width: t, height: h / 2 - t),              // 4 lower left
                CGRect(x: cursor + w - t, y: y + t, width: t, height: h / 2 - t),      // 5 lower right
                CGRect(x: cursor + t, y: y, width: w - 2 * t, height: t),              // 6 bottom
            ]
            for i in segments[c] ?? [] { ctx.fill(rects[i]) }
            cursor += w * 1.35
        }
    }

    private func drawText(_ text: String, in ctx: CGContext, x: CGFloat, y: CGFloat, size: CGFloat) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font,
                                                         .init(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 0.6, blue: 0.1, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
    }

    private func rotatedQuarterTurn(_ image: CGImage) -> CGImage {
        let ctx = CGContext(data: nil, width: image.height, height: image.width, bitsPerComponent: 8, bytesPerRow: image.height * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.translateBy(x: CGFloat(image.height), y: 0)
        ctx.rotate(by: .pi / 2)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()!
    }

    /// Writes a JPEG, with the given EXIF and TIFF dates if any ("yyyy:MM:dd HH:mm:ss").
    private func write(_ image: CGImage, to url: URL, taken: String? = nil, saved: String? = nil, modified: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        if let taken { properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: taken] }
        // ImageIO only writes a TIFF "DateTime" alongside other TIFF details.
        if let saved { properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFDateTime: saved, kCGImagePropertyTIFFMake: "Scanner"] }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    func testOnlyTheFileItselfGivesAPhotoItsDate() throws {
        let small = picture(width: 120, height: 90)
        let later = Date(timeIntervalSince1970: 1_600_000_000)   // 2020: when the file was copied
        let cases: [(path: String, taken: String?, saved: String?)] = [
            ("pics/2015-07-04 10.00.00.jpg", nil, nil),
            ("pics/Disney 2012/IMG_1.jpg", nil, nil),
            ("pics/IMG_2.jpg", "2010:05:06 12:00:00", nil),
            ("pics/2018-01-01 08.00.00.jpg", nil, "2017:03:04 09:00:00"),
            ("pics/IMG_3.jpg", nil, nil),
        ]
        var meta: [String: ExtractedMetadata] = [:]
        for c in cases {
            let url = work.appendingPathComponent(c.path)
            try write(small, to: url, taken: c.taken, saved: c.saved, modified: later)
            meta[c.path] = MetadataExtractor.extract(url: url, mediaType: .photo, fileDate: later)
        }

        // Nothing inside the file: the date is unknown, and the name, folder or file date is only suggested.
        let named = try XCTUnwrap(meta["pics/2015-07-04 10.00.00.jpg"])
        XCTAssertNil(named.takenAt)
        XCTAssertEqual(named.suggestedDateSource, .filename)
        XCTAssertEqual(ymd(named.suggestedTakenAt), "2015-07-04")

        let inFolder = try XCTUnwrap(meta["pics/Disney 2012/IMG_1.jpg"])
        XCTAssertNil(inFolder.takenAt)
        XCTAssertEqual(inFolder.suggestedDateSource, .folder)
        XCTAssertEqual(WallClock.components(inFolder.suggestedTakenAt!).year, 2012)

        let plain = try XCTUnwrap(meta["pics/IMG_3.jpg"])
        XCTAssertNil(plain.takenAt)
        XCTAssertEqual(plain.suggestedDateSource, .fileDate)
        XCTAssertEqual(WallClock.components(plain.suggestedTakenAt!).year, 2020)

        // The camera's date is the date.
        let camera = try XCTUnwrap(meta["pics/IMG_2.jpg"])
        XCTAssertEqual(camera.takenAtSource, .exif)
        XCTAssertEqual(ymd(camera.takenAt), "2010-05-06")
        XCTAssertNil(camera.suggestedTakenAt)

        // Only a "last saved" date inside: that counts, marked as such, and the name is still offered.
        let saved = try XCTUnwrap(meta["pics/2018-01-01 08.00.00.jpg"])
        XCTAssertEqual(saved.takenAtSource, .saved)
        XCTAssertEqual(ymd(saved.takenAt), "2017-03-04")
        XCTAssertEqual(saved.suggestedDateSource, .filename)

        // A camcorder's compact name is a suggestion too.
        XCTAssertEqual(ymd(DateInference.fromFilename("20140315150603.MTS")), "2014-03-15")
    }

    func testOlderCatalogsTurnGuessedDatesIntoSuggestions() throws {
        let root = work.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Database"), withIntermediateDirectories: true)
        do {
            let pool = try DatabasePool(path: root.appendingPathComponent("Database/keepsake.sqlite").path)
            try Library.migrator.migrate(pool, upTo: "v4-face-count-indexes")
            try pool.write { db in
                for (i, source) in ["filename", "fileDate", "folder", "exif", "manual"].enumerated() {
                    try db.execute(sql: """
                        INSERT INTO asset (sha256, relPath, originalName, fileSize, mediaType, ext, takenAt, takenAtSource, importedAt)
                        VALUES (?, ?, ?, 1, 'photo', 'jpg', ?, ?, 0)
                        """, arguments: ["h\(i)", "Originals/x/\(i).jpg", "\(i).jpg", 1_000_000.0 + Double(i), source])
                }
            }
        }
        let library = try Library(root: root)
        let assets = try library.db.read { try Asset.fetchAll($0, sql: "SELECT * FROM asset ORDER BY id") }
        for asset in assets.prefix(3) {
            XCTAssertNil(asset.takenAt, asset.originalName)
            XCTAssertNil(asset.takenAtSource)
            XCTAssertNotNil(asset.suggestedTakenAt)
        }
        XCTAssertEqual(assets.prefix(3).map(\.suggestedDateSource), [.filename, .fileDate, .folder])
        XCTAssertEqual(assets[3].takenAtSource, .exif)
        XCTAssertEqual(assets[4].takenAtSource, .manual)
        XCTAssertNil(assets[3].suggestedTakenAt)
        XCTAssertEqual(try library.stats().undated, 3)
        XCTAssertEqual(try library.assets(in: .noDate).count, 3)
    }

    func testStampTextIsRead() {
        let cases: [(String, String)] = [
            ("'98 7 15", "1998-07-15"), ("'05 12 25", "2005-12-25"), ("’98 07 15", "1998-07-15"),
            ("7 15 '98", "1998-07-15"), ("25 12 '98", "1998-12-25"),
            ("2004/07/15 14:32", "2004-07-15"), ("2004.07.15", "2004-07-15"), ("15.07.2004", "2004-07-15"), ("07/15/2004", "2004-07-15"),
            ("JUL 15 1998", "1998-07-15"), ("15 JUL '98", "1998-07-15"), ("Jul 15, 1998", "1998-07-15"),
            ("'98 7 I5", "1998-07-15"), ("'9B 7 15", "1998-07-15"), ("98 7 15", "1998-07-15"), ("7 15 98", "1998-07-15"),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(ymd(PrintedDates.parse(text)), expected, text)
        }
        for text in ["Happy Birthday", "1 2 3", "SALE ENDS 7/15/98", "'98 13 40", "2040/01/01", "12:30", "'35 1 1", "Route 66 Diner 1998"] {
            XCTAssertNil(PrintedDates.parse(text), text)
        }
    }

    private func blurred(_ image: CGImage, radius: Double) -> CGImage {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        return CIContext().createCGImage(output, from: input.extent)!
    }

    func testStampOnThePictureIsFound() {
        // Seven-segment digits in the bottom-right corner, as film cameras print them.
        let corner = picture { self.drawStamp("'98 7 15", in: $0, x: 1150, y: 60, height: 44) }
        XCTAssertEqual(ymd(PrintedDates.find(in: corner)), "1998-07-15")

        // Every digit, in the orders cameras use, sharp and softened as a scan of a print is.
        let stamps: [(String, String)] = [
            ("'97 12 25", "1997-12-25"), ("'03 6 28", "2003-06-28"), ("'89 4 30", "1989-04-30"), ("'95 8 19", "1995-08-19"),
            ("'01 11 3", "2001-11-03"), ("7 15 '98", "1998-07-15"), ("'86 10 26", "1986-10-26"), ("'92 9 7", "1992-09-07"),
        ]
        for (i, (text, expected)) in stamps.enumerated() {
            let sharp = picture(seed: i + 10) { self.drawStamp(text, in: $0, x: 1120, y: 70, height: 40) }
            XCTAssertEqual(ymd(PrintedDates.find(in: sharp)), expected, text)
            XCTAssertEqual(ymd(PrintedDates.find(in: blurred(sharp, radius: 1.5))), expected, "\(text), soft")
            // A smaller print, scanned at lower resolution.
            let small = picture(width: 900, height: 600, seed: i + 20) { self.drawStamp(text, in: $0, x: 620, y: 35, height: 22) }
            XCTAssertEqual(ymd(PrintedDates.find(in: small)), expected, "\(text), small")
        }
        // Scanned upside down.
        XCTAssertEqual(ymd(PrintedDates.find(in: rotatedQuarterTurn(rotatedQuarterTurn(corner)))), "1998-07-15")

        // A digital camera's burned-in date, in an ordinary typeface.
        let digital = picture(seed: 4) { self.drawText("2004/07/15 14:32", in: $0, x: 1100, y: 50, size: 42) }
        XCTAssertEqual(ymd(PrintedDates.find(in: digital)), "2004-07-15")
        // In a screenshot or a document, written dates are not when it was taken; only a camera's stamp counts.
        XCTAssertNil(PrintedDates.find(in: digital, readText: false))
        XCTAssertEqual(ymd(PrintedDates.find(in: corner, readText: false)), "1998-07-15")

        // The camera was held sideways, so the stamp runs up the side of the upright picture.
        XCTAssertEqual(ymd(PrintedDates.find(in: rotatedQuarterTurn(corner))), "1998-07-15")

        // A date in the middle of the scene (a sign, a cake) is not a stamp; nor is a picture with no text.
        let scene = picture(seed: 2) { self.drawText("7/15/1998", in: $0, x: 640, y: 500, size: 70) }
        XCTAssertNil(PrintedDates.find(in: scene))
        XCTAssertNil(PrintedDates.find(in: picture(seed: 3)))
    }

    func testStreaksAndGraphicsAreNotTakenForDates() {
        // Thin red or orange streaks (stripes, strings, hangers) look like rows of 1s. Seen in real
        // photos: "'1111" became Jan 1, 2011, and "191'11" Jan 19, 2011.
        for (i, streaks) in ["'11 1 1", "11 '11", "1 19 '11", "'1 111"].enumerated() {
            let photo = picture(seed: 40 + i) { self.drawStamp(streaks, in: $0, x: 1150, y: 60, height: 44) }
            XCTAssertNil(PrintedDates.find(in: photo), streaks)
        }
        // A stamp with only two digits that aren't 1 is still read.
        let november = picture(seed: 45) { self.drawStamp("'01 11 3", in: $0, x: 1150, y: 60, height: 44) }
        XCTAssertEqual(ymd(PrintedDates.find(in: november)), "2001-11-03")

        // A graphic or post with a date in its design (the day of an event) is not dated by it.
        let graphic = picture(seed: 46) {
            self.drawText("PRINCESS HALF MARATHON", in: $0, x: 200, y: 760, size: 46)
            self.drawText("19 MORE DAYS", in: $0, x: 200, y: 640, size: 46)
            self.drawText("Before the most magical race", in: $0, x: 200, y: 520, size: 40)
            self.drawText("JANUARY 25, 2022", in: $0, x: 900, y: 60, size: 40)
        }
        XCTAssertNil(PrintedDates.find(in: graphic))
        // A burned-in date beside a word or two in the scene still counts.
        let shirt = picture(seed: 47) {
            self.drawText("FLYERS", in: $0, x: 300, y: 300, size: 50)
            self.drawText("11/22/2004", in: $0, x: 1050, y: 50, size: 40)
        }
        XCTAssertEqual(ymd(PrintedDates.find(in: shirt)), "2004-11-22")
    }

    func testAReadDateNeverReplacesOneTheUserSet() throws {
        let library = try Library(root: work.appendingPathComponent("Library"))
        let source = work.appendingPathComponent("Scans")
        try write(picture(seed: 5), to: source.appendingPathComponent("scan1.jpg"))
        try write(picture(seed: 6), to: source.appendingPathComponent("scan2.jpg"))
        let scanner = Scanner(library: library)
        _ = try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        let ids = try library.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM asset ORDER BY originalName") }
        let wedding = try XCTUnwrap(WallClock.make(year: 2022, month: 9, day: 30, hour: 15))
        let stamp = try XCTUnwrap(WallClock.make(year: 2011, month: 1, day: 1))

        // The user dates one photo while the reader is still looking at it.
        try library.setDates(assetIds: [ids[0]], takenAt: wedding)
        XCTAssertFalse(try library.db.write { try PrintedDates.record((stamp, .imprint), assetId: ids[0], in: $0) })
        XCTAssertTrue(try library.db.write { try PrintedDates.record((stamp, .imprint), assetId: ids[1], in: $0) })
        let after = try library.db.read { try Asset.fetchAll($0, sql: "SELECT * FROM asset ORDER BY originalName") }
        XCTAssertEqual(after[0].takenAt, wedding)
        XCTAssertEqual(after[0].takenAtSource, .manual)
        XCTAssertEqual(after[1].takenAtSource, .imprint)
        XCTAssertTrue(after.allSatisfy(\.dateTextChecked))
    }

    func testDatesAreReadFromPicturesOnceAndTheUserDecidesTheRest() throws {
        let source = work.appendingPathComponent("Scans")
        let stamped = picture { self.drawStamp("'98 7 15", in: $0, x: 1150, y: 60, height: 44) }
        try write(stamped, to: source.appendingPathComponent("2014-05-31 12.30.11.jpg"))         // scanned in 2014, printed 1998
        try write(picture(seed: 5), to: source.appendingPathComponent("2015-07-04 10.00.00.jpg"))
        try write(picture(seed: 6), to: source.appendingPathComponent("2015-07-09 18.00.00.jpg"))
        try write(picture(seed: 7), to: source.appendingPathComponent("camera.jpg"), taken: "2011:02:03 10:00:00")
        try write(picture(seed: 8), to: source.appendingPathComponent("2016-01-01 09.00.00.jpg"), saved: "2016:02:02 09:00:00")

        let library = try Library(root: work.appendingPathComponent("Library"))
        let scanner = Scanner(library: library)
        _ = try scanner.scan(try scanner.addSource(path: source.path))
        let ingestor = Ingestor(library: library)
        for file in try library.db.read({ try SourceFile.fetchAll($0) }) { _ = ingestor.ingest(file) }
        func asset(_ name: String) throws -> Asset {
            try XCTUnwrap(try library.db.read { try Asset.fetchOne($0, sql: "SELECT * FROM asset WHERE originalName = ?", arguments: [name]) })
        }
        XCTAssertEqual(try library.stats().undated, 3)

        // Analysing a new photo with no date of its own reads the date printed on it.
        let analyzer = Analyzer(library: library, faces: nil)
        for a in try library.assets(in: .all) { analyzer.analyze(assetId: a.id!) }
        var scan = try asset("2014-05-31 12.30.11.jpg")
        XCTAssertEqual(scan.takenAtSource, .imprint)
        XCTAssertEqual(ymd(scan.takenAt), "1998-07-15")
        XCTAssertFalse(try asset("camera.jpg").dateTextChecked)   // a camera date needs no second look
        XCTAssertTrue(try asset("2015-07-04 10.00.00.jpg").dateTextChecked)
        XCTAssertNil(try asset("2015-07-04 10.00.00.jpg").takenAt)
        XCTAssertEqual(try library.assets(in: .dated(.imprint)).map(\.originalName), ["2014-05-31 12.30.11.jpg"])
        XCTAssertEqual(PrintedDates.waiting(library: library), 0)

        // Photos from before this was added are looked over once by the background lane.
        try library.db.write { db in
            try db.execute(sql: "UPDATE asset SET takenAt = NULL, takenAtSource = NULL, dateTextChecked = 0 WHERE originalName = '2014-05-31 12.30.11.jpg'")
            // As an older import left it: the file name's date had beaten the "last saved" date, and then became a suggestion.
            try db.execute(sql: "UPDATE asset SET takenAt = NULL, takenAtSource = NULL, dateTextChecked = 0 WHERE originalName = '2016-01-01 09.00.00.jpg'")
        }
        XCTAssertEqual(PrintedDates.waiting(library: library), 2)
        let result = try XCTUnwrap(PrintedDates.checkNext(library: library, limit: 10))
        XCTAssertEqual(result.looked, 2)
        XCTAssertEqual(result.dated, 2)
        scan = try asset("2014-05-31 12.30.11.jpg")
        XCTAssertEqual(scan.takenAtSource, .imprint)
        XCTAssertEqual(ymd(scan.takenAt), "1998-07-15")
        XCTAssertEqual(try asset("2016-01-01 09.00.00.jpg").takenAtSource, .saved)
        XCTAssertEqual(PrintedDates.waiting(library: library), 0)
        XCTAssertEqual(PrintedDates.checkNext(library: library, limit: 10)?.looked, 0)

        // The user accepts two suggested dates; Undo puts things back exactly.
        let july = try [asset("2015-07-04 10.00.00.jpg"), asset("2015-07-09 18.00.00.jpg")].map { $0.id! }
        let before = try library.dateSnapshot(assetIds: july)
        XCTAssertEqual(try library.acceptSuggestedDates(assetIds: july), 2)
        let accepted = try asset("2015-07-09 18.00.00.jpg")
        XCTAssertEqual(accepted.takenAtSource, .manual)
        XCTAssertEqual(accepted.takenAt, WallClock.make(year: 2015, month: 7, day: 9, hour: 18))
        XCTAssertEqual(accepted.suggestedDateSource, .filename)   // kept, to say where the date came from
        XCTAssertEqual(try library.stats().undated, 0)
        try library.restoreDates(before)
        XCTAssertNil(try asset("2015-07-09 18.00.00.jpg").takenAt)
        XCTAssertEqual(try library.stats().undated, 2)

        // A wrong suggestion can be dismissed; the date stays unknown.
        try library.dismissSuggestedDates(assetIds: [july[0]])
        XCTAssertNil(try asset("2015-07-04 10.00.00.jpg").suggestedTakenAt)
        XCTAssertEqual(try library.acceptSuggestedDates(assetIds: [july[0]]), 0)
        XCTAssertNil(try asset("2015-07-04 10.00.00.jpg").takenAt)

        // A wrong printed date can be forgotten, and the picture isn't read again.
        try library.forgetReadDates(assetIds: [scan.id!])
        XCTAssertNil(try asset("2014-05-31 12.30.11.jpg").takenAt)
        XCTAssertEqual(PrintedDates.waiting(library: library), 0)
        // Camera dates are never forgotten that way.
        try library.forgetReadDates(assetIds: [try asset("camera.jpg").id!])
        XCTAssertEqual(try asset("camera.jpg").takenAtSource, .exif)

        // Several photos can be given one date the user knows.
        let summer = WallClock.make(year: 1998, month: 8, day: 1)!
        try library.setDates(assetIds: july, takenAt: summer)
        XCTAssertEqual(try library.assets(in: .noDate).map(\.originalName), ["2014-05-31 12.30.11.jpg"])
        XCTAssertEqual(try asset("2015-07-04 10.00.00.jpg").takenAt, summer)
    }
}
