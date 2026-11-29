import Foundation

public enum MediaKind {
    public static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "gif", "bmp", "webp",
        // camera raw
        "nef", "cr2", "cr3", "arw", "dng", "raf", "orf", "rw2", "srw", "pef",
    ]

    public static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "3gp", "mts", "m2ts", "mpg", "mpeg", "wmv", "mkv",
    ]

    public static func type(forExtension ext: String) -> MediaType? {
        let e = ext.lowercased()
        if photoExtensions.contains(e) { return .photo }
        if videoExtensions.contains(e) { return .video }
        return nil
    }

    /// Folders that never hold a family's photos and are skipped while scanning.
    static let skippedDirectoryNames: Set<String> = ["$RECYCLE.BIN", "node_modules", "System Volume Information"]
}

/// Photo times are "wall-clock": what the clock on the wall said where the photo was taken.
/// They are stored as seconds since 1970 as if that clock were UTC.
public enum WallClock {
    public static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Converts a real instant to this Mac's wall-clock at that moment.
    public static func from(instant: Date) -> Double {
        instant.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: instant))
    }

    public static func make(year: Int, month: Int = 1, day: Int = 1, hour: Int = 12, minute: Int = 0, second: Int = 0) -> Double? {
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day; c.hour = hour; c.minute = minute; c.second = second
        guard c.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: c)?.timeIntervalSince1970
    }

    public static func components(_ time: Double) -> (year: Int, month: Int, day: Int) {
        let c = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: time))
        return (c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Any year a family photo could plausibly be from.
    public static func isPlausible(year: Int) -> Bool {
        year >= 1900 && year <= calendar.component(.year, from: Date()) + 1
    }

    public static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = format
        return f
    }
}
