import Foundation
import Photos

/// The Mac's Photos app library as a source, read through PhotoKit.
///
/// With iCloud Photos and "Optimize Mac Storage" on, the Photos library folder holds only
/// small previews; the real photos are in iCloud. Going through PhotoKit is the only way to
/// get the originals, and it downloads each one on request. Photos is only read: nothing in
/// the Photos library is changed.
public enum ApplePhotos {
    /// The path stored for the source itself.
    public static let sourcePath = "photos://library"
    static let scheme = "photos://"

    public static func isPhotosPath(_ path: String) -> Bool { path.hasPrefix(scheme) }

    /// `photos://<local identifier>/<file name>`
    static func itemPath(identifier: String, filename: String) -> String {
        scheme + identifier + "/" + filename.replacingOccurrences(of: "/", with: "-")
    }

    static func parse(_ path: String) -> (identifier: String, filename: String)? {
        guard isPhotosPath(path) else { return nil }
        let rest = path.dropFirst(scheme.count)
        guard let slash = rest.lastIndex(of: "/") else { return nil }
        return (String(rest[..<slash]), String(rest[rest.index(after: slash)...]))
    }

    public enum Access: Sendable { case granted, denied, undetermined }

    public static var access: Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: return .granted
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    /// Shows the system's permission question if it hasn't been answered, and waits for the answer.
    /// macOS only offers "read and write" for looking at photos; Keepsake never writes.
    static func requestAccess() -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var granted = false
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            granted = status == .authorized || status == .limited
            semaphore.signal()
        }
        semaphore.wait()
        return granted
    }

    struct Item {
        var path: String
        var size: Int64
        var modified: Double
    }

    /// The original file behind a photo or video (not an edited rendering, not a Live Photo's clip).
    static func originalResource(for asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        let wanted: [PHAssetResourceType] = asset.mediaType == .video ? [.video, .fullSizeVideo] : [.photo, .alternatePhoto, .fullSizePhoto]
        for type in wanted {
            if let match = resources.first(where: { $0.type == type }) { return match }
        }
        return resources.first
    }

    static func listItems(isCancelled: () -> Bool, progress: (Int) -> Void) -> [Item] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(with: options)
        var items: [Item] = []
        items.reserveCapacity(assets.count)
        for index in 0..<assets.count {
            if isCancelled() { break }
            let asset = assets.object(at: index)
            guard asset.mediaType == .image || asset.mediaType == .video, let resource = originalResource(for: asset) else { continue }
            // Not a documented property, but the only way to know a size without downloading.
            let size = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
            let modified = (asset.modificationDate ?? asset.creationDate ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970
            items.append(Item(path: itemPath(identifier: asset.localIdentifier, filename: resource.originalFilename), size: max(size, 1), modified: modified))
            if items.count % 500 == 0 { progress(items.count) }
        }
        return items
    }

    /// What Photos knows about an item beyond what is inside the file.
    struct Details {
        var created: Date?
        var latitude: Double?
        var longitude: Double?
        var favorite = false
        var isVideo = false
    }

    enum ExportError: LocalizedError {
        case gone, timedOut, failed(String)
        var errorDescription: String? {
            switch self {
            case .gone: return "This item is no longer in the Photos library"
            case .timedOut: return "iCloud Photos took too long to send the original"
            case .failed(let why): return why
            }
        }
    }

    /// Writes the original to `url`, downloading it from iCloud if it isn't on this Mac.
    static func export(identifier: String, to url: URL) throws -> Details {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject,
              let resource = originalResource(for: asset) else { throw ExportError.gone }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let semaphore = DispatchSemaphore(value: 0)
        var failure: Error?
        try? FileManager.default.removeItem(at: url)
        PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
            failure = error
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 900) == .timedOut { throw ExportError.timedOut }
        if let failure { throw ExportError.failed(failure.localizedDescription) }
        var details = Details()
        details.created = asset.creationDate
        details.latitude = asset.location?.coordinate.latitude
        details.longitude = asset.location?.coordinate.longitude
        details.favorite = asset.isFavorite
        details.isVideo = asset.mediaType == .video
        return details
    }
}

extension Source {
    public var isApplePhotos: Bool { ApplePhotos.isPhotosPath(path) }
}
