import AppKit
import ImageIO
import KeepsakeCore
import SwiftUI

/// Decodes small images off the main thread and remembers them.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 6000
        cache.totalCostLimit = 500 << 20   // about 500 MB of decoded pixels
    }

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url.path as NSString) }

    func image(at url: URL) async -> NSImage? {
        let key = url.path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image: NSImage? = await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
        if let image { cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height) * 4) }
        return image
    }

    func forget(_ url: URL) { cache.removeObject(forKey: url.path as NSString) }
}

/// A photo's small preview, filling whatever frame it is given.
struct Thumbnail: View {
    @Environment(AppModel.self) private var model
    let assetId: Int64
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        Image(systemName: "photo").foregroundStyle(.tertiary)
                    }
                }
            }
            .clipped()
            // Reload when the photo gets analysed (its thumbnail appears then).
            .task(id: "\(assetId)-\(image == nil ? model.contentVersion : -1)") {
                guard let library = model.library else { return }
                let url = library.thumbnailURL(assetId: assetId)
                if let hit = ImageCache.shared.cached(url) { image = hit; return }
                image = await ImageCache.shared.image(at: url)
            }
    }
}

/// A face crop, shown round.
struct FaceChip: View {
    @Environment(AppModel.self) private var model
    let faceId: Int64?
    var size: CGFloat = 64
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.42)).foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: faceId) {
            guard let library = model.library, let faceId else { image = nil; return }
            image = await ImageCache.shared.image(at: library.faceChipURL(faceId: faceId))
        }
    }
}

/// A face crop, shown square (for review grids, where detail matters more than polish).
struct FaceTile: View {
    @Environment(AppModel.self) private var model
    let faceId: Int64
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task(id: faceId) {
                guard let library = model.library else { return }
                image = await ImageCache.shared.image(at: library.faceChipURL(faceId: faceId))
            }
    }
}

enum Format {
    private static let long = WallClock.formatter("EEEE, MMMM d, yyyy 'at' h:mm a")
    private static let day = WallClock.formatter("MMM d, yyyy")
    private static let month = WallClock.formatter("MMMM yyyy")

    private static let dayLongFormat = WallClock.formatter("EEEE, MMMM d, yyyy")

    static func longDate(_ time: Double?) -> String {
        time.map { long.string(from: Date(timeIntervalSince1970: $0)) } ?? "Date unknown"
    }

    static func day(_ time: Double?) -> String {
        time.map { day.string(from: Date(timeIntervalSince1970: $0)) } ?? "Date unknown"
    }

    /// The day without a time, for dates known only to the day (printed on the photo, set by hand).
    static func dayLong(_ time: Double) -> String { dayLongFormat.string(from: Date(timeIntervalSince1970: time)) }

    /// A photo's date as precisely as it is known.
    static func when(_ asset: Asset) -> String {
        guard let time = asset.takenAt else { return "Date unknown" }
        switch asset.takenAtSource {
        case .imprint: return dayLong(time)
        case .manual where asset.suggestedTakenAt == time && asset.suggestedDateSource == .folder:
            return String(WallClock.components(time).year)   // a folder name only gives the year
        default: return longDate(time)
        }
    }

    /// "The file name suggests" …
    static func clueSentence(_ source: DateSource) -> String {
        switch source {
        case .folder: return "The folder name suggests"
        case .fileDate: return "The file's own date suggests"
        default: return "The file name suggests"
        }
    }

    /// … "Friday, April 7, 2023 at 9:46 AM", or just "2012" from a folder.
    static func clueDate(_ time: Double, _ source: DateSource) -> String {
        source == .folder ? String(WallClock.components(time).year) : longDate(time)
    }

    /// Where a group's suggested dates come from.
    static func clueOrigin(_ source: DateSource) -> String {
        switch source {
        case .folder: return "year suggested by the folder name"
        case .fileDate: return "suggested by the files' own dates"
        default: return "suggested by the file names"
        }
    }

    static func month(_ time: Double) -> String { month.string(from: Date(timeIntervalSince1970: time)) }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "1 photo" / "12 photos"
    static func count(_ n: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(n.formatted()) \(n == 1 ? singular : (plural ?? singular + "s"))"
    }

    /// Age in years at a photo's date, for someone with a birth date.
    static func age(birth: Double?, at time: Double?) -> Int? {
        guard let birth, let time, time >= birth else { return nil }
        return Int((time - birth) / (365.25 * 86400))
    }
}
