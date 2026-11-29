import AVFoundation
import Foundation
import ImageIO

public struct ExtractedMetadata: Sendable {
    public var width: Int?
    public var height: Int?
    /// Only a date the file itself records (see `DateSource`); nil when it records none.
    public var takenAt: Double?
    public var takenAtSource: DateSource?
    /// When the file records no date: what its name, folder or timestamp suggests, for the user to accept.
    public var suggestedTakenAt: Double?
    public var suggestedDateSource: DateSource?
    public var latitude: Double?
    public var longitude: Double?
    public var cameraMake: String?
    public var cameraModel: String?
    public var duration: Double?
}

/// Reads what a file says about itself: when, where, and with what it was taken.
public enum MetadataExtractor {
    /// `fileDate` is the file's own timestamp. It is only ever offered as a suggestion: it is
    /// often when the file was copied or downloaded, not when the photo was taken.
    public static func extract(url: URL, mediaType: MediaType, fileDate: Date?) -> ExtractedMetadata {
        var meta = ExtractedMetadata()
        var savedDate: Double?   // TIFF "DateTime": when the file was last saved, so it ranks below every date-taken

        switch mediaType {
        case .photo: readImage(url, into: &meta, savedDate: &savedDate)
        case .video: readVideo(url, into: &meta)
        }

        if meta.takenAt == nil || !meta.hasLocation, let sidecar = readTakeoutSidecar(for: url) {
            if meta.takenAt == nil, let t = sidecar.takenAt {
                meta.takenAt = t
                meta.takenAtSource = .sidecar
            }
            if !meta.hasLocation, let lat = sidecar.latitude, let lon = sidecar.longitude {
                meta.latitude = lat
                meta.longitude = lon
            }
        }
        if meta.takenAt == nil, let t = savedDate {
            meta.takenAt = t
            meta.takenAtSource = .saved
        }
        if meta.takenAt == nil || meta.takenAtSource == .saved,
           let clue = clue(name: url.lastPathComponent, path: url.path, fileDate: fileDate) {
            meta.suggestedTakenAt = clue.time
            meta.suggestedDateSource = clue.source
        }
        return meta
    }

    /// The best guess at a date from outside the file's contents: its name, then its folder,
    /// then its timestamp. Only ever a suggestion.
    static func clue(name: String, path: String, fileDate: Date?) -> (time: Double, source: DateSource)? {
        if let t = DateInference.fromFilename(name) { return (t, .filename) }
        let fileTime = fileDate.map { WallClock.from(instant: $0) }
        if let folder = DateInference.fromFolders(path: path) {
            // A folder called "Disney 2012" beats a file date from some later year,
            // but if both agree on the year the file date is more precise.
            if let fileTime, WallClock.components(fileTime).year == WallClock.components(folder).year {
                return (fileTime, .fileDate)
            }
            return (folder, .folder)
        }
        return fileTime.map { ($0, .fileDate) }
    }

    // MARK: Photos

    private static let exifFormatter = WallClock.formatter("yyyy:MM:dd HH:mm:ss")

    private static func parseExifDate(_ value: Any?) -> Double? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), text.count >= 19 else { return nil }
        guard let date = exifFormatter.date(from: String(text.prefix(19))) else { return nil }
        let time = date.timeIntervalSince1970
        return WallClock.isPlausible(year: WallClock.components(time).year) ? time : nil
    }

    private static func readImage(_ url: URL, into meta: inout ExtractedMetadata, savedDate: inout Double?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }

        var width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        var height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        if let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation >= 5 {
            swap(&width, &height)   // stored sideways
        }
        meta.width = width
        meta.height = height

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        if let t = parseExifDate(exif?[kCGImagePropertyExifDateTimeOriginal]) ?? parseExifDate(exif?[kCGImagePropertyExifDateTimeDigitized]) {
            meta.takenAt = t
            meta.takenAtSource = .exif
        }
        savedDate = parseExifDate(tiff?[kCGImagePropertyTIFFDateTime])
        meta.cameraMake = clean(tiff?[kCGImagePropertyTIFFMake])
        meta.cameraModel = clean(tiff?[kCGImagePropertyTIFFModel])

        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           var lat = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
           var lon = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue {
            if (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() == "S" { lat = -abs(lat) }
            if (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() == "W" { lon = -abs(lon) }
            meta.setLocation(lat, lon)
        }
    }

    private static func clean(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)), !text.isEmpty else { return nil }
        return text
    }

    // MARK: Videos

    private static func readVideo(_ url: URL, into meta: inout ExtractedMetadata) {
        let asset = AVURLAsset(url: url)
        let loaded: VideoInfo? = try? blockingAwait {
            var info = VideoInfo()
            info.duration = try? await asset.load(.duration).seconds
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let upright = size.applying(transform)
                info.width = Int(abs(upright.width).rounded())
                info.height = Int(abs(upright.height).rounded())
            }
            if let item = try? await asset.load(.creationDate) {
                info.creation = try? await item.load(.dateValue)
            }
            if let items = try? await asset.load(.metadata) {
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .quickTimeMetadataLocationISO6709)
                    + AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierLocation) {
                    if let text = try? await item.load(.stringValue) { info.location = text; break }
                }
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierModel) {
                    info.model = try? await item.load(.stringValue)
                }
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierMake) {
                    info.make = try? await item.load(.stringValue)
                }
            }
            return info
        }
        guard let info = loaded else { return }
        if let d = info.duration, d.isFinite { meta.duration = d }
        meta.width = info.width
        meta.height = info.height
        meta.cameraMake = info.make
        meta.cameraModel = info.model
        if let creation = info.creation {
            let time = WallClock.from(instant: creation)
            // Cameras that never had their clock set report 1904 or 1970.
            if WallClock.components(time).year >= 1990, WallClock.isPlausible(year: WallClock.components(time).year) {
                meta.takenAt = time
                meta.takenAtSource = .video
            }
        }
        if let location = info.location, let (lat, lon) = parseISO6709(location) {
            meta.setLocation(lat, lon)
        }
    }

    private struct VideoInfo: Sendable {
        var duration: Double?
        var width: Int?
        var height: Int?
        var creation: Date?
        var location: String?
        var make: String?
        var model: String?
    }

    /// "+28.4177-081.5812+005.000/" → (28.4177, -81.5812)
    static func parseISO6709(_ text: String) -> (Double, Double)? {
        let regex = try! NSRegularExpression(pattern: #"^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)"#)
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let latRange = Range(m.range(at: 1), in: text), let lonRange = Range(m.range(at: 2), in: text),
              let lat = Double(text[latRange]), let lon = Double(text[lonRange]) else { return nil }
        return (lat, lon)
    }

    // MARK: Google Takeout sidecars

    private struct Sidecar { var takenAt: Double?; var latitude: Double?; var longitude: Double? }

    /// Google Photos exports put the real date and place in a JSON file next to each photo.
    private static func readTakeoutSidecar(for url: URL) -> Sidecar? {
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let candidates = ["\(name).json", "\(name).supplemental-metadata.json", "\(name).suppl.json"]
        let fm = FileManager.default
        for candidate in candidates {
            let sidecarURL = dir.appendingPathComponent(candidate)
            guard fm.fileExists(atPath: sidecarURL.path),
                  let data = try? Data(contentsOf: sidecarURL),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            var sidecar = Sidecar()
            if let taken = json["photoTakenTime"] as? [String: Any],
               let stamp = (taken["timestamp"] as? String).flatMap(Double.init) ?? (taken["timestamp"] as? NSNumber)?.doubleValue,
               stamp > 0 {
                sidecar.takenAt = WallClock.from(instant: Date(timeIntervalSince1970: stamp))
            }
            for key in ["geoDataExif", "geoData"] {
                if let geo = json[key] as? [String: Any],
                   let lat = (geo["latitude"] as? NSNumber)?.doubleValue,
                   let lon = (geo["longitude"] as? NSNumber)?.doubleValue,
                   abs(lat) > 0.0001 || abs(lon) > 0.0001 {
                    sidecar.latitude = lat
                    sidecar.longitude = lon
                    break
                }
            }
            return sidecar
        }
        return nil
    }
}

extension ExtractedMetadata {
    var hasLocation: Bool { latitude != nil && longitude != nil }

    mutating func setLocation(_ lat: Double, _ lon: Double) {
        // (0, 0) is what devices write when they had no fix.
        guard lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180, abs(lat) > 0.0001 || abs(lon) > 0.0001 else { return }
        latitude = lat
        longitude = lon
    }
}

/// Runs async work from a plain background thread and waits for it.
/// Only call from threads outside Swift's cooperative pool (the pipeline's worker threads).
private final class ResultBox<T>: @unchecked Sendable { var result: Result<T, Error>? }

func blockingAwait<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await operation()) } catch { box.result = .failure(error) }
        semaphore.signal()
    }
    semaphore.wait()
    return try box.result!.get()
}
