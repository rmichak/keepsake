import CoreGraphics
import Foundation
import GRDB
import Vision

/// Looks at one photo and records what it found: a thumbnail, a perceptual hash,
/// what the picture shows ("beach", "birthday cake"), and every face in it.
public final class Analyzer: @unchecked Sendable {
    /// Bump when the analysis gets better and photos should be looked at again.
    public static let version = 1
    public static let analysisPixels = 1920
    static let thumbnailPixels = 400

    let library: Library
    let faces: FaceEngine?

    public init(library: Library, faces: FaceEngine?) {
        self.library = library
        self.faces = faces
    }

    @discardableResult
    public func analyze(assetId: Int64) -> Bool {
        guard let asset = try? library.db.read({ try Asset.fetchOne($0, key: assetId) }) else { return false }
        let url = library.url(for: asset)
        let image: CGImage? = autoreleasepool {
            asset.mediaType == .photo
                ? ImageLoader.loadImage(url: url, maxPixel: Self.analysisPixels)
                : ImageLoader.videoPoster(url: url, maxPixel: Self.analysisPixels)
        }
        guard let image else {
            try? library.db.write { db in
                try db.execute(sql: "UPDATE asset SET analysisVersion = ?, analysisError = ? WHERE id = ?",
                               arguments: [Self.version, "This file couldn't be opened as a picture", assetId])
            }
            return false
        }

        if let thumbnail = ImageLoader.resized(image, maxPixel: Self.thumbnailPixels) {
            ImageLoader.writeJPEG(thumbnail, to: library.thumbnailURL(assetId: assetId), quality: 0.72)
        }
        let dhash = ImageLoader.dhash(image)
        let labels = Self.classify(image)
        let found = faces?.analyze(image: image) ?? []
        // A photo with no date of its own may have one printed on it.
        let lookForDate = !asset.dateTextChecked && (asset.takenAt == nil || asset.takenAtSource == .saved)
        let clutter = labels.contains { Library.clutterLabels.contains("'\($0.0)'") }
        let printed = lookForDate
            ? PrintedDates.find(in: image, latest: asset.importedAt + Double(TimeZone.current.secondsFromGMT()), readText: !clutter) : nil

        do {
            let faceIds: [Int64] = try library.db.write { db in
                try db.execute(sql: "DELETE FROM assetLabel WHERE assetId = ?", arguments: [assetId])
                for (label, confidence) in labels {
                    try AssetLabel(assetId: assetId, label: label, confidence: confidence).insert(db, onConflict: .replace)
                }
                // Faces someone has already named are kept as they are when a photo is re-analysed.
                let named = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM face WHERE assetId = ? AND (personId IS NOT NULL OR ignored)", arguments: [assetId]) ?? 0
                var ids: [Int64] = []
                if named == 0 && faces != nil {
                    try db.execute(sql: "DELETE FROM face WHERE assetId = ?", arguments: [assetId])
                    for result in found {
                        var face = Face(id: nil, assetId: assetId, x: result.box.minX, y: result.box.minY, w: result.box.width, h: result.box.height,
                                        detScore: Double(result.detScore), quality: Double(result.quality), embedding: Embedding.data(result.embedding),
                                        personId: nil, assignSource: nil, assignScore: nil, suggestedPersonId: nil, suggestedScore: nil,
                                        clusterId: nil, ignored: false)
                        try face.insert(db)
                        ids.append(face.id!)
                    }
                }
                let faceCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM face WHERE assetId = ?", arguments: [assetId]) ?? 0
                try db.execute(sql: """
                    UPDATE asset SET dhash = ?, faceCount = ?, analysisVersion = ?, analysisError = NULL,
                        width = COALESCE(width, ?), height = COALESCE(height, ?) WHERE id = ?
                    """, arguments: [dhash, faceCount, Self.version, image.width, image.height, assetId])
                if lookForDate {
                    try PrintedDates.record(printed.map { ($0, .imprint) }, assetId: assetId, in: db)
                }
                try SearchIndexer.reindex(db, assetId: assetId)
                return ids
            }
            for (id, result) in zip(faceIds, found) {
                if let chip = result.chip { ImageLoader.writeJPEG(chip, to: library.faceChipURL(faceId: id), quality: 0.8) }
            }
            return true
        } catch {
            return false
        }
    }

    /// What the picture shows, from Apple's on-device image classifier.
    static func classify(_ image: CGImage) -> [(String, Double)] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let results = request.results else { return [] }
        return results
            .filter { $0.confidence >= 0.25 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(20)
            .map { ($0.identifier, Double($0.confidence)) }
    }

    /// Every label the classifier can produce (useful for building search synonyms).
    public static func knownLabels() -> [String] {
        let request = VNClassifyImageRequest()
        return ((try? request.supportedIdentifiers()) ?? []).sorted()
    }
}
