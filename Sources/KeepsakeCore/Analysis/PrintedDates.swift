import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Vision

/// Reads a date printed on a picture: the orange "'98 7 15" a film camera stamps in a corner,
/// or the date some digital cameras and apps burn into the image.
///
/// Only photos without a date of their own are looked at. Only small text near an edge that
/// is almost entirely a date counts, so a calendar, a sign or a newspaper in the scene is not
/// taken for the date the photo was taken.
public enum PrintedDates {
    /// The date printed on the picture, if any, as wall-clock seconds (noon on that day).
    /// `latest` is the last moment the date could be (it can't be after the file existed).
    /// `readText` is false for screenshots and documents: dates written in them (an email, a
    /// calendar) are not when the picture was taken, so only a camera's stamp counts there.
    public static func find(in image: CGImage, latest: Double = WallClock.from(instant: Date()), readText: Bool = true) -> Double? {
        // Film cameras print seven-segment digits, which text recognition reads badly (a 7 as a 1,
        // or the whole stamp upside down), so those are read segment by segment.
        if let mask = StampMask(image) {
            for turned in mask.allTurns() {
                for text in turned.stampLines() {
                    if let time = parse(text, latest: latest) { return time }
                }
            }
        }
        // Dates burned in by digital cameras and apps are ordinary text. Only their unmistakable
        // forms count here (a four-digit year or a month name): a short "98 1 15" from text
        // recognition is too likely to be a misread stamp.
        guard readText else { return nil }
        for orientation in [CGImagePropertyOrientation.up, .right, .left] {
            if let time = recognizeText(in: image, orientation: orientation, latest: latest) { return time }
        }
        return nil
    }

    /// What the reader saw in a picture, line by line, for working out why it found a date.
    public static func explain(_ image: CGImage, latest: Double = WallClock.from(instant: Date())) -> [String] {
        var out: [String] = []
        if let mask = StampMask(image) {
            for (i, turned) in mask.allTurns().enumerated() {
                for text in turned.stampLines() {
                    out.append("stamp turn \(i): \"\(text)\" → \(parse(text, latest: latest).map { WallClock.formatter("yyyy-MM-dd").string(from: Date(timeIntervalSince1970: $0)) } ?? "-")")
                }
            }
        }
        for orientation in [CGImagePropertyOrientation.up, .right, .left] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            request.minimumTextHeight = 0.01
            let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
            guard (try? handler.perform([request])) != nil, let observations = request.results else { continue }
            let words = observations.compactMap { $0.topCandidates(1).first?.string }
            out.append("text \(orientation.rawValue): \(observations.count) lines: \(words.prefix(12).joined(separator: " | "))")
            for o in observations {
                guard let s = o.topCandidates(1).first?.string, let t = parse(s, latest: latest, shortForms: false) else { continue }
                out.append(String(format: "  date \"%@\" → %@  box x=%.2f y=%.2f w=%.2f h=%.2f stampPlace=%@", s,
                                  WallClock.formatter("yyyy-MM-dd").string(from: Date(timeIntervalSince1970: t)),
                                  o.boundingBox.minX, o.boundingBox.minY, o.boundingBox.width, o.boundingBox.height,
                                  isWhereStampsGo(o.boundingBox) ? "yes" : "no"))
            }
        }
        return out
    }

    private static func recognizeText(in image: CGImage, orientation: CGImagePropertyOrientation, latest: Double) -> Double? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.01   // stamps are small: about 2–4% of the picture's height
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        guard (try? handler.perform([request])) != nil, let observations = request.results else { return nil }
        // A camera's date is about the only writing on a photo. A picture with more text than a
        // word or two besides it is a graphic, poster or post, and any date in it is part of the
        // design (the day of an event), not when the picture was taken.
        guard observations.count <= Self.mostTextLines else { return nil }
        var best: (time: Double, confidence: Float)?
        for observation in observations where isWhereStampsGo(observation.boundingBox) {
            for candidate in observation.topCandidates(3) {
                guard let time = parse(candidate.string, latest: latest, shortForms: false) else { continue }
                if candidate.confidence > (best?.confidence ?? -1) { best = (time, candidate.confidence) }
                break
            }
        }
        return best?.time
    }

    /// The date and up to two other lines of text (a name on a shirt, a sign in the background).
    static let mostTextLines = 3

    /// Stamps are small and sit near an edge, usually the bottom-right corner; text in the
    /// middle of the scene is something photographed, not a stamp.
    static func isWhereStampsGo(_ box: CGRect) -> Bool {
        guard box.height <= 0.12, box.width <= 0.6 else { return false }
        return box.midX < 0.3 || box.midX > 0.7 || box.midY < 0.3 || box.midY > 0.7
    }

    // MARK: Reading the text

    private static let monthNames = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
    private static let time = #"(?:\s+\d{1,2}[:.]\d{2}(?:[:.]\d{2})?(?:\s*[AP]M)?)?"#
    private static let sep = #"\s*[./-]?\s*"#
    private static let hardSep = #"\s*[./-]\s*"#

    // '98 7 15  ·  '98.07.15
    private static let apostropheYearFirst = regex(#"^'(\d{2})"# + sep + #"(\d{1,2})"# + sep + #"(\d{1,2})"# + time + "$")
    // 7 15 '98  ·  15 7 '98
    private static let apostropheYearLast = regex(#"^(\d{1,2})"# + sep + #"(\d{1,2})"# + sep + #"'(\d{2})"# + time + "$")
    // 2004/07/15  ·  2004.07.15 14:32
    private static let fullYearFirst = regex(#"^(\d{4})"# + hardSep + #"(\d{1,2})"# + hardSep + #"(\d{1,2})"# + time + "$")
    // 07/15/2004  ·  15.07.2004
    private static let fullYearLast = regex(#"^(\d{1,2})"# + hardSep + #"(\d{1,2})"# + hardSep + #"(\d{4})"# + time + "$")
    // 98 7 15  ·  7 15 98  (the apostrophe is often lost when reading the stamp)
    private static let spacedYearFirst = regex(#"^(\d{2})\s+(\d{1,2})\s+(\d{1,2})"# + time + "$")
    private static let spacedYearLast = regex(#"^(\d{1,2})\s+(\d{1,2})\s+(\d{2})"# + time + "$")
    // JUL 15 1998  ·  JUL 15 '98
    private static let monthFirst = regex(#"^([A-Z]{3})[A-Z]*\.?\s*(\d{1,2}),?\s*('?\d{2}|\d{4})"# + time + "$")
    // 15 JUL 1998
    private static let dayFirst = regex(#"^(\d{1,2})\s*([A-Z]{3})[A-Z]*\.?,?\s*('?\d{2}|\d{4})"# + time + "$")

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    /// The date a piece of stamp text says, if it is a date and nothing much else. `shortForms`
    /// allows the film-camera forms ("'98 7 15", "7 15 98") that only a four-digit year or a
    /// month name would otherwise rule out.
    static func parse(_ raw: String, latest: Double = WallClock.from(instant: Date()), shortForms: Bool = true) -> Double? {
        let text = raw.uppercased()
            .replacingOccurrences(of: "[’‘`´]", with: "'", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard text.count >= 5, text.count <= 26 else { return nil }

        if let v = groups(monthFirst, text), let month = monthNumber(v[0]), let day = Int(v[1]), let year = year(v[2]),
           shortForms || v[2].count == 4 {
            return make(year, month, day, latest)
        }
        if let v = groups(dayFirst, text), let day = Int(v[0]), let month = monthNumber(v[1]), let year = year(v[2]),
           shortForms || v[2].count == 4 {
            return make(year, month, day, latest)
        }

        // Stamp digits are drawn in segments, and get read as look-alike letters now and then.
        let digits = String(text.map { c -> Character in
            switch c {
            case "O", "Q", "D": return "0"
            case "I", "L", "|", "!": return "1"
            case "Z": return "2"
            case "S": return "5"
            case "B": return "8"
            default: return c
            }
        })
        if let v = numbers(fullYearFirst, digits) { return make(v[0], v[1], v[2], latest) }
        if let v = numbers(fullYearLast, digits) { return monthDay(v[0], v[1], v[2], latest) }
        guard shortForms else { return nil }
        if let v = numbers(apostropheYearFirst, digits) { return make(shortYear(v[0]), v[1], v[2], latest) }
        if let v = numbers(apostropheYearLast, digits) { return monthDay(v[0], v[1], shortYear(v[2]), latest) }
        // Year first is what most camera backs print; year last when that can't be a date.
        if let v = numbers(spacedYearFirst, digits), let time = make(shortYear(v[0]), v[1], v[2], latest) { return time }
        if let v = numbers(spacedYearLast, digits) { return monthDay(v[0], v[1], shortYear(v[2]), latest) }
        return nil
    }

    private static func groups(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: text).map { String(text[$0]) } }
    }

    private static func numbers(_ regex: NSRegularExpression, _ text: String) -> [Int]? {
        guard let parts = groups(regex, text), parts.count == 3 else { return nil }
        let values = parts.compactMap(Int.init)
        return values.count == 3 ? values : nil
    }

    private static func monthNumber(_ name: String) -> Int? {
        monthNames.firstIndex(of: String(name.prefix(3))).map { $0 + 1 }
    }

    private static func year(_ text: String) -> Int? {
        if text.hasPrefix("'") { return Int(text.dropFirst()).map(shortYear) }
        guard let value = Int(text) else { return nil }
        return text.count == 2 ? shortYear(value) : value
    }

    /// '98 is 1998 and '05 is 2005: the century that puts it in the past.
    private static func shortYear(_ yy: Int) -> Int {
        let now = WallClock.components(WallClock.from(instant: Date())).year
        return 2000 + yy <= now ? 2000 + yy : 1900 + yy
    }

    /// Month and day in either order: the one over 12 is the day; when both could be either,
    /// month first, as American cameras print it.
    private static func monthDay(_ a: Int, _ b: Int, _ year: Int, _ latest: Double) -> Double? {
        if a > 12, b <= 12 { return make(year, b, a, latest) }
        return make(year, a, b, latest)
    }

    private static func make(_ year: Int, _ month: Int, _ day: Int, _ latest: Double) -> Double? {
        // Cameras that print the date go back to the 1970s; nothing printed can be after the file existed.
        guard year >= 1970, (1...12).contains(month), (1...31).contains(day),
              let time = WallClock.make(year: year, month: month, day: day), time <= latest + 86_400 else { return nil }
        return time
    }

    // MARK: Photos imported before this, or whose date is unknown

    /// How many photos are still to be looked at for a printed date.
    public static func waiting(library: Library) -> Int {
        ((try? library.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM asset \(candidates)") }) ?? nil) ?? 0
    }

    private static let candidates = """
        WHERE dateTextChecked = 0 AND analysisVersion > 0 AND mediaType = 'photo'
          AND (takenAt IS NULL OR takenAtSource = 'saved')
        """

    /// Looks over up to `limit` photos that have no date of their own and haven't been looked at
    /// yet: reads their details again (an older import ranked a date in the file name above the
    /// file's own "last saved" date) and looks for a printed date. Originals kept online-only are
    /// downloaded for this and handed straight back. Returns how many were looked at and how
    /// many got a date, or nil when an original couldn't be read (the cloud drive may be
    /// offline): try again later.
    public static func checkNext(library: Library, limit: Int) -> (looked: Int, dated: Int)? {
        let assets = (try? library.db.read { try Asset.fetchAll($0, sql: "SELECT * FROM asset \(candidates) ORDER BY id LIMIT \(limit)") }) ?? []
        var looked = 0, dated = 0
        for asset in assets {
            guard let id = asset.id else { continue }
            let url = library.url(for: asset)
            let wasOnlineOnly = OriginalsStore.state(of: url) == .onlineOnly
            let image: CGImage? = autoreleasepool { ImageLoader.loadImage(url: url, maxPixel: Analyzer.analysisPixels) }
            guard let image else {
                if FileManager.default.fileExists(atPath: url.path), wasOnlineOnly { return looked > 0 ? (looked, dated) : nil }
                // Not a readable picture at all: nothing to find, so don't keep trying.
                try? library.db.write { try $0.execute(sql: "UPDATE asset SET dateTextChecked = 1 WHERE id = ?", arguments: [id]) }
                looked += 1
                continue
            }
            var found: (time: Double, source: DateSource)?
            let clutter = ((try? library.db.read {
                try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM assetLabel WHERE assetId = ? AND label IN (\(Library.clutterLabels))", arguments: [id])
            }) ?? nil) ?? 0
            if let printed = find(in: image, latest: asset.importedAt + Double(TimeZone.current.secondsFromGMT()), readText: clutter == 0) {
                found = (printed, .imprint)
            } else if asset.takenAt == nil {
                let m = MetadataExtractor.extract(url: url, mediaType: .photo, fileDate: nil)
                if let time = m.takenAt, let source = m.takenAtSource { found = (time, source) }
            }
            if wasOnlineOnly { OriginalsStore.handBack(url) }
            if (try? library.db.write({ try record(found, assetId: id, in: $0) })) == true { dated += 1 }
            looked += 1
        }
        return (looked, dated)
    }

    /// Marks a photo as looked at, and gives it the date found, but only if it still has no date
    /// of its own: the user may have set one while the picture was being read. Returns whether
    /// the photo got the date.
    @discardableResult
    static func record(_ found: (time: Double, source: DateSource)?, assetId: Int64, in db: Database) throws -> Bool {
        try db.execute(sql: "UPDATE asset SET dateTextChecked = 1 WHERE id = ?", arguments: [assetId])
        guard let found else { return false }
        try db.execute(sql: "UPDATE asset SET takenAt = ?, takenAtSource = ? WHERE id = ? AND (takenAt IS NULL OR takenAtSource = 'saved')",
                       arguments: [found.time, found.source, assetId])
        return db.changesCount > 0
    }
}
