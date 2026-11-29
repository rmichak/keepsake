import Foundation

/// Works out when a photo was taken from its name or folder, for files whose
/// metadata was stripped (scans, messaging-app saves, old edits).
public enum DateInference {
    // 2015-07-04 12.34.56 · 20150704_123456 · IMG_20150704_123456 · PXL_20201231_235959123 · 20140315150603 (camcorders)
    private static let dateTime = try! NSRegularExpression(
        pattern: #"(?<!\d)((?:19|20)\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])[ _T-]*([01]\d|2[0-3])[-_.:]?([0-5]\d)[-_.:]?([0-5]\d)"#)
    // IMG-20150704-WA0001 · 2015-07-04 · Screenshot 2022-09-23 at …
    private static let dateOnly = try! NSRegularExpression(
        pattern: #"(?<!\d)((?:19|20)\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?!\d)"#)
    // "2014-10 Homecoming"
    private static let yearMonth = try! NSRegularExpression(
        pattern: #"(?<!\d)((?:19|20)\d{2})[-_. ](0[1-9]|1[0-2])(?!\d)"#)
    // "Disney 2012"
    private static let yearOnly = try! NSRegularExpression(pattern: #"(?<!\d)((?:19|20)\d{2})(?!\d)"#)

    private static func ints(_ regex: NSRegularExpression, in text: String) -> [Int]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (1..<match.numberOfRanges).compactMap { i in
            Range(match.range(at: i), in: text).flatMap { Int(text[$0]) }
        }
    }

    /// A date (and time, when present) embedded in a file name.
    public static func fromFilename(_ name: String) -> Double? {
        let stem = (name as NSString).deletingPathExtension
        if let v = ints(dateTime, in: stem), v.count == 6, WallClock.isPlausible(year: v[0]) {
            return WallClock.make(year: v[0], month: v[1], day: v[2], hour: v[3], minute: v[4], second: v[5])
        }
        if let v = ints(dateOnly, in: stem), v.count == 3, WallClock.isPlausible(year: v[0]) {
            return WallClock.make(year: v[0], month: v[1], day: v[2])
        }
        return nil
    }

    /// A year (and maybe month) named by an enclosing folder, nearest folder first.
    public static func fromFolders(path: String) -> Double? {
        let folders = (path as NSString).deletingLastPathComponent.split(separator: "/").reversed().prefix(4)
        for folder in folders {
            let text = String(folder)
            if let v = ints(dateOnly, in: text), v.count == 3, WallClock.isPlausible(year: v[0]) {
                return WallClock.make(year: v[0], month: v[1], day: v[2])
            }
            if let v = ints(yearMonth, in: text), v.count == 2, WallClock.isPlausible(year: v[0]) {
                return WallClock.make(year: v[0], month: v[1])
            }
            if let v = ints(yearOnly, in: text), v.count == 1, WallClock.isPlausible(year: v[0]), v[0] >= 1950 {
                return WallClock.make(year: v[0], month: 7)
            }
        }
        return nil
    }
}
