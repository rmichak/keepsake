import Foundation
import GRDB

// MARK: - Sources

/// A folder the user pointed Keepsake at. Keepsake only ever reads from it.
public struct Source: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Hashable, Sendable {
    public static let databaseTableName = "source"
    public var id: Int64?
    public var path: String
    public var name: String
    public var addedAt: Double
    public var lastScanAt: Double?
    public var enabled: Bool
    /// Files seen in the folder that are not photos or videos (documents, etc.).
    public var otherFileCount: Int
    /// Why the last look through the folder failed (not reachable, no permission), if it did.
    public var scanError: String?

    public init(path: String, name: String) {
        self.path = path
        self.name = name
        self.addedAt = Date().timeIntervalSince1970
        self.enabled = true
        self.otherFileCount = 0
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public enum SourceFileStatus: String, Codable, Sendable, DatabaseValueConvertible {
    /// Seen, not yet copied into the library.
    case pending
    /// First copy of this content; the library file was made from it and verified.
    case imported
    /// Same bytes as something already in the library.
    case duplicate
    /// Could not be read or copied; see `error`.
    case error
    /// Was seen before but is gone from the folder now.
    case missing
    /// An empty online-only placeholder: the name is in the folder but the picture itself
    /// is not on this Mac (older Dropbox "Smart Sync" leaves these). Nothing to import yet.
    case unavailable
}

/// One photo or video file found in a source folder.
public struct SourceFile: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    public static let databaseTableName = "sourceFile"
    public var id: Int64?
    public var sourceId: Int64
    public var path: String
    public var size: Int64
    public var mtime: Double
    public var status: SourceFileStatus
    public var sha256: String?
    public var assetId: Int64?
    public var error: String?
    public var firstSeenAt: Double
    public var processedAt: Double?

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

// MARK: - Assets

public enum MediaType: String, Codable, Sendable, DatabaseValueConvertible {
    case photo, video
}

/// Where a photo's date came from.
///
/// A photo's date is only ever one the photo itself carries (camera metadata, a video's own
/// record, the photo service's record, a date printed on the picture) or one the user set or
/// accepted. A file name, folder name or the file's own timestamp is only a clue: it is kept
/// as a suggestion (`Asset.suggestedTakenAt`) and the photo's date stays unknown until the user
/// accepts it.
public enum DateSource: String, Codable, Sendable, DatabaseValueConvertible {
    case exif, video, sidecar, filename, folder, fileDate, manual
    /// The file's "last saved" date (TIFF DateTime), with no date-taken beside it. Written by the
    /// camera, or by whatever app last saved the file: an editor or a scanner.
    case saved
    /// Read from a date printed on the picture, as film cameras and some digital ones stamp it.
    case imprint

    /// Dates that can be trusted to say roughly when the photo was taken.
    public var isReliable: Bool { self != .fileDate && self != .folder }

    /// Clues to a date that the user has to accept before they count.
    public var isClue: Bool { self == .filename || self == .folder || self == .fileDate }
}

/// One unique photo or video in the library (unique by content hash).
public struct Asset: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Hashable, Sendable {
    public static let databaseTableName = "asset"
    public var id: Int64?
    public var sha256: String
    /// Path relative to the library root, e.g. `Originals/2015/07/IMG_1234.jpg`.
    public var relPath: String
    public var originalName: String
    public var fileSize: Int64
    public var mediaType: MediaType
    public var ext: String
    public var width: Int?
    public var height: Int?
    /// Wall-clock time the photo was taken, stored as seconds since 1970 as if it were UTC,
    /// so a photo taken at 3pm on holiday still sorts and groups as 3pm.
    public var takenAt: Double?
    public var takenAtSource: DateSource?
    public var latitude: Double?
    public var longitude: Double?
    public var cameraMake: String?
    public var cameraModel: String?
    public var duration: Double?
    /// 64-bit perceptual hash used to find resized and re-saved copies.
    public var dhash: Int64?
    public var country: String?
    public var admin: String?
    public var city: String?
    /// Landmark or point of interest, when known ("Magic Kingdom, Walt Disney World").
    public var placeName: String?
    /// "gps" when read from the file, "inferred" when borrowed from photos taken alongside it, "manual" when set by hand.
    public var geoSource: String?
    public var geoEnriched: Bool
    public var importedAt: Double
    public var verifiedAt: Double?
    /// 0 = waiting for analysis; otherwise the analysis version that produced labels and faces.
    public var analysisVersion: Int
    public var analysisError: String?
    public var faceCount: Int
    public var hidden: Bool
    public var favorite: Bool
    public var note: String?
    public var dupGroupId: Int64?
    /// True once the original lives only in the cloud drive that holds the originals: uploaded
    /// there, and this Mac's copy handed back to save space. It downloads again when opened.
    public var released: Bool = false
    /// For a photo whose own date is unknown: the date its file name, folder or file timestamp
    /// suggests. Offered to the user to accept; never used as the photo's date until they do.
    public var suggestedTakenAt: Double? = nil
    public var suggestedDateSource: DateSource? = nil
    /// True once the picture has been looked at for a printed date. Only photos without a date
    /// of their own are looked at.
    public var dateTextChecked: Bool = false

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    public var takenDate: Date? { takenAt.map { Date(timeIntervalSince1970: $0) } }
    public var hasLocation: Bool { latitude != nil && longitude != nil }

    public var placeSummary: String? {
        let parts = [placeName, city, admin, country].compactMap { $0 }.filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = parts.filter { seen.insert($0).inserted }
        return unique.isEmpty ? nil : unique.prefix(3).joined(separator: ", ")
    }
}

public struct AssetLabel: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "assetLabel"
    public var assetId: Int64
    public var label: String
    public var confidence: Double
}

// MARK: - People and faces

public struct Person: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Hashable, Sendable {
    public static let databaseTableName = "person"
    public var id: Int64?
    public var name: String
    /// Other names to answer to in search, comma separated ("Rissa, Mars").
    public var aliases: String?
    /// ISO date (yyyy-MM-dd). Lets recognition reason about age.
    public var birthDate: String?
    public var coverFaceId: Int64?
    public var createdAt: Double

    public init(name: String, birthDate: String? = nil) {
        self.name = name
        self.birthDate = birthDate
        self.createdAt = Date().timeIntervalSince1970
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    public var birthTime: Double? {
        guard let birthDate else { return nil }
        return Person.dateFormatter.date(from: birthDate)?.timeIntervalSince1970
    }

    public var searchNames: [String] {
        var names = [name]
        if let first = name.split(separator: " ").first, first.count != name.count { names.append(String(first)) }
        if let aliases {
            names += aliases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return names
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

public enum FaceAssignSource: String, Codable, Sendable, DatabaseValueConvertible {
    /// The user named this face directly.
    case manual
    /// Keepsake suggested it and the user agreed.
    case confirmed
    /// Keepsake decided on its own (high confidence).
    case auto
}

public struct Face: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    public static let databaseTableName = "face"
    public var id: Int64?
    public var assetId: Int64
    /// Bounding box in the upright image, as fractions of width/height, origin top-left.
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var detScore: Double
    /// 0…1: how usable the face is for recognition (size, sharpness, pose).
    public var quality: Double
    /// 512 little-endian Float32, L2-normalised.
    public var embedding: Data
    public var personId: Int64?
    public var assignSource: FaceAssignSource?
    public var assignScore: Double?
    public var suggestedPersonId: Int64?
    public var suggestedScore: Double?
    public var clusterId: Int64?
    /// The user said this face is not someone they want to track.
    public var ignored: Bool

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    /// True for a name attached to a photo by hand with no face behind it.
    public var isTagOnly: Bool { w == 0 && h == 0 }
}

/// "This face is not that person" — remembered so the same wrong guess is never made twice.
public struct FaceRejection: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "faceRejection"
    public var faceId: Int64
    public var personId: Int64
}

// MARK: - Places

/// A place the user named themselves ("Grandma's house", "The lake cabin").
public struct UserPlace: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Hashable, Sendable {
    public static let databaseTableName = "userPlace"
    public var id: Int64?
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var radiusMeters: Double

    public init(name: String, latitude: Double, longitude: Double, radiusMeters: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

// MARK: - Albums

public struct Album: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Hashable, Sendable {
    public static let databaseTableName = "album"
    public var id: Int64?
    public var name: String
    /// When set, the album is a saved search and its contents are computed.
    public var query: String?
    public var createdAt: Double

    public init(name: String, query: String? = nil) {
        self.name = name
        self.query = query
        self.createdAt = Date().timeIntervalSince1970
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}
