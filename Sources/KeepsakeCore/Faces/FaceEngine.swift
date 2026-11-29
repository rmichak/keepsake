import CoreGraphics
import CoreML
import CoreVideo
import Foundation

public struct DetectedFace: Sendable {
    /// Bounding box in pixels of the analysed image, origin top-left.
    public var box: CGRect
    public var score: Float
    /// Left eye, right eye, nose tip, left mouth corner, right mouth corner (as seen in the image).
    public var keypoints: [CGPoint]
}

public struct FaceResult: @unchecked Sendable {
    /// Bounding box as fractions of the image, origin top-left.
    public var box: CGRect
    public var detScore: Float
    public var quality: Float
    /// 512 values, unit length. Two faces of the same person point the same way.
    public var embedding: [Float]
    public var chip: CGImage?
}

/// Finds faces and turns each into a 512-number "fingerprint".
///
/// Detection is SCRFD (boxes plus five facial keypoints); the fingerprint is ArcFace R50.
/// Both run on-device through Core ML. Nothing leaves the Mac.
public final class FaceEngine: @unchecked Sendable {
    public static let embeddingSize = 512
    static let detectorSize = 640
    static let chipSize = 112
    /// ArcFace's canonical keypoint positions in a 112×112 face chip.
    static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    private let detector: MLModel
    private let embedder: MLModel
    private let detectorLock = NSLock()
    private let embedderLock = NSLock()

    public var scoreThreshold: Float = 0.5
    /// Faces narrower than this (in pixels of the analysed image) are too small to recognise.
    public var minFacePixels: CGFloat = 36

    public init(modelsDirectory: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        detector = try MLModel(contentsOf: modelsDirectory.appendingPathComponent("FaceDetector.mlmodelc"), configuration: config)
        embedder = try MLModel(contentsOf: modelsDirectory.appendingPathComponent("FaceEmbedder.mlmodelc"), configuration: config)
    }

    /// Looks for the models next to the app, in the environment, or in the project folder.
    public static func locateModels() -> URL? {
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["KEEPSAKE_MODELS"] { candidates.append(URL(fileURLWithPath: env)) }
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent("Models")) }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Models"))
        var dir = Bundle.main.bundleURL
        for _ in 0..<6 {
            dir = dir.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("Models"))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("FaceEmbedder.mlmodelc").path) }
    }

    // MARK: Whole-image analysis

    public func analyze(image: CGImage, makeChips: Bool = true) -> [FaceResult] {
        let faces = detect(in: image).filter { $0.box.width >= minFacePixels && $0.box.height >= minFacePixels }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return faces.compactMap { face in
            guard let (embedding, sharpness) = embed(image: image, keypoints: face.keypoints) else { return nil }
            let normalized = CGRect(x: face.box.minX / w, y: face.box.minY / h, width: face.box.width / w, height: face.box.height / h)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            return FaceResult(
                box: normalized, detScore: face.score,
                quality: Self.quality(face: face, sharpness: sharpness),
                embedding: embedding,
                chip: makeChips ? ImageLoader.squareCrop(image, around: face.box, padding: 0.22, size: 160) : nil)
        }
    }

    /// 0…1. Small, blurry or turned-away faces score low and are not used to teach recognition.
    static func quality(face: DetectedFace, sharpness: Float) -> Float {
        let size = Float(min(1, min(face.box.width, face.box.height) / 110))
        let k = face.keypoints
        let eyeDistance = max(1, hypot(k[1].x - k[0].x, k[1].y - k[0].y))
        let eyeMid = CGPoint(x: (k[0].x + k[1].x) / 2, y: (k[0].y + k[1].y) / 2)
        // How far the nose sits off the line between the eyes: 0 facing the camera, large in profile.
        let dx = k[1].x - k[0].x, dy = k[1].y - k[0].y
        let along = ((k[2].x - eyeMid.x) * dx + (k[2].y - eyeMid.y) * dy) / eyeDistance
        let yaw = Float(abs(along) / eyeDistance)
        let pose = max(0, 1 - yaw * 2.2)
        let sharp = min(1, sharpness / 120)
        return face.score * (0.35 + 0.65 * size) * (0.45 + 0.55 * sharp) * (0.4 + 0.6 * pose)
    }

    // MARK: Detection

    public func detect(in image: CGImage) -> [DetectedFace] {
        let size = Self.detectorSize
        let scale = CGFloat(size) / CGFloat(max(image.width, image.height))
        let drawW = CGFloat(image.width) * scale, drawH = CGFloat(image.height) * scale
        guard let buffer = Self.makePixelBuffer(width: size, height: size, draw: { ctx in
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            ctx.interpolationQuality = .high
            // Top-left aligned: Core Graphics' origin is bottom-left.
            ctx.draw(image, in: CGRect(x: 0, y: CGFloat(size) - drawH, width: drawW, height: drawH))
        }) else { return [] }

        detectorLock.lock()
        let output = try? detector.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)]))
        detectorLock.unlock()
        guard let output else { return [] }

        var candidates: [DetectedFace] = []
        for stride in [8, 16, 32] {
            guard let scores = output.featureValue(for: "score_\(stride)")?.multiArrayValue.map(Self.floats),
                  let boxes = output.featureValue(for: "bbox_\(stride)")?.multiArrayValue.map(Self.floats),
                  let points = output.featureValue(for: "kps_\(stride)")?.multiArrayValue.map(Self.floats) else { continue }
            let cells = size / stride
            let s = Float(stride)
            for i in 0..<scores.count where scores[i] >= scoreThreshold {
                let cell = i / 2   // two anchors per cell
                let cx = Float(cell % cells) * s, cy = Float(cell / cells) * s
                let x1 = cx - boxes[i * 4] * s, y1 = cy - boxes[i * 4 + 1] * s
                let x2 = cx + boxes[i * 4 + 2] * s, y2 = cy + boxes[i * 4 + 3] * s
                var keypoints: [CGPoint] = []
                for k in 0..<5 {
                    keypoints.append(CGPoint(x: CGFloat(cx + points[i * 10 + k * 2] * s) / scale,
                                             y: CGFloat(cy + points[i * 10 + k * 2 + 1] * s) / scale))
                }
                let box = CGRect(x: CGFloat(x1) / scale, y: CGFloat(y1) / scale, width: CGFloat(x2 - x1) / scale, height: CGFloat(y2 - y1) / scale)
                candidates.append(DetectedFace(box: box, score: scores[i], keypoints: keypoints))
            }
        }

        // Non-maximum suppression: keep the best box of each overlapping group.
        candidates.sort { $0.score > $1.score }
        var kept: [DetectedFace] = []
        for candidate in candidates where !kept.contains(where: { Self.iou($0.box, candidate.box) > 0.4 }) {
            kept.append(candidate)
        }
        return kept
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let intersection = a.intersection(b)
        guard !intersection.isNull else { return 0 }
        let overlap = intersection.width * intersection.height
        return overlap / (a.width * a.height + b.width * b.height - overlap)
    }

    // MARK: Embedding

    /// Straightens the face using its keypoints, then fingerprints it (averaged with its mirror image).
    public func embed(image: CGImage, keypoints: [CGPoint]) -> (embedding: [Float], sharpness: Float)? {
        guard keypoints.count == 5 else { return nil }
        let transform = Self.similarityTransform(from: keypoints, to: Self.template)
        guard let chip = Self.renderChip(image: image, transform: transform, mirrored: false),
              let mirrored = Self.renderChip(image: image, transform: transform, mirrored: true) else { return nil }
        embedderLock.lock()
        let a = try? embedder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: chip)]))
        let b = try? embedder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: mirrored)]))
        embedderLock.unlock()
        guard var e = a?.featureValue(for: "embedding")?.multiArrayValue.map(Self.floats), e.count == Self.embeddingSize else { return nil }
        if let m = b?.featureValue(for: "embedding")?.multiArrayValue.map(Self.floats), m.count == e.count {
            for i in 0..<e.count { e[i] += m[i] }
        }
        let norm = sqrt(e.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return nil }
        for i in 0..<e.count { e[i] /= norm }
        return (e, Self.sharpness(of: chip))
    }

    /// Least-squares similarity transform (rotate, scale, shift) taking `source` points onto `target`.
    static func similarityTransform(from source: [CGPoint], to target: [CGPoint]) -> CGAffineTransform {
        let n = CGFloat(source.count)
        let sm = CGPoint(x: source.reduce(0) { $0 + $1.x } / n, y: source.reduce(0) { $0 + $1.y } / n)
        let tm = CGPoint(x: target.reduce(0) { $0 + $1.x } / n, y: target.reduce(0) { $0 + $1.y } / n)
        var dot: CGFloat = 0, cross: CGFloat = 0, norm: CGFloat = 0
        for (p, q) in zip(source, target) {
            let px = p.x - sm.x, py = p.y - sm.y, qx = q.x - tm.x, qy = q.y - tm.y
            dot += px * qx + py * qy
            cross += px * qy - py * qx
            norm += px * px + py * py
        }
        let a = norm > 0 ? dot / norm : 1, b = norm > 0 ? cross / norm : 0
        // u = a·x − b·y + tx ;  v = b·x + a·y + ty
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: tm.x - (a * sm.x - b * sm.y), ty: tm.y - (b * sm.x + a * sm.y))
    }

    /// Draws the image through `transform` (image pixels → chip pixels, both origin top-left) into a 112×112 buffer.
    static func renderChip(image: CGImage, transform: CGAffineTransform, mirrored: Bool) -> CVPixelBuffer? {
        let size = CGFloat(chipSize), height = CGFloat(image.height)
        return makePixelBuffer(width: chipSize, height: chipSize) { ctx in
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            ctx.interpolationQuality = .high
            // Core Graphics draws with y up; images and chips are addressed with y down. Flip on the way in and out.
            let flipImage = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
            var matrix = flipImage.concatenating(transform)
            if mirrored { matrix = matrix.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size, ty: 0)) }
            matrix = matrix.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size))
            ctx.concatenate(matrix)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: height))
        }
    }

    /// Variance of the Laplacian: high for crisp faces, near zero for blurred ones.
    static func sharpness(of buffer: CVPixelBuffer) -> Float {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let p = base.assumingMemoryBound(to: UInt8.self)
        func gray(_ x: Int, _ y: Int) -> Float {
            let o = y * rowBytes + x * 4
            return 0.114 * Float(p[o]) + 0.587 * Float(p[o + 1]) + 0.299 * Float(p[o + 2])
        }
        var sum: Float = 0, sumSq: Float = 0, n: Float = 0
        for y in stride(from: 20, to: h - 20, by: 1) {
            for x in stride(from: 20, to: w - 20, by: 1) {
                let lap = gray(x - 1, y) + gray(x + 1, y) + gray(x, y - 1) + gray(x, y + 1) - 4 * gray(x, y)
                sum += lap; sumSq += lap * lap; n += 1
            }
        }
        guard n > 0 else { return 0 }
        let mean = sum / n
        return sumSq / n - mean * mean
    }

    /// The straightened 112×112 crops the recogniser actually sees, for checking alignment by eye.
    public func debugChips(image: CGImage) -> [CGImage] {
        detect(in: image).compactMap { face in
            let transform = Self.similarityTransform(from: face.keypoints, to: Self.template)
            guard let buffer = Self.renderChip(image: image, transform: transform, mirrored: false) else { return nil }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Self.chipSize, height: Self.chipSize, bitsPerComponent: 8,
                             bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: ImageLoader.colorSpace,
                             bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
        }
    }

    // MARK: Helpers

    static func makePixelBuffer(width: Int, height: Int, draw: (CGContext) -> Void) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: ImageLoader.colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        draw(ctx)
        return buffer
    }

    /// Values in logical row-major order. (The raw buffer can't be read directly: Core ML pads
    /// rows, so a 10-wide row may be stored 16 apart.)
    static func floats(_ array: MLMultiArray) -> [Float] {
        MLShapedArray<Float>(converting: array).scalars
    }
}

// MARK: - Embedding storage and maths

public enum Embedding {
    public static func data(_ values: [Float]) -> Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func floats(_ data: Data) -> [Float] {
        data.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
    }

    /// Cosine similarity of two unit vectors: 1 = same face, ~0 = unrelated.
    public static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        var sum: Float = 0
        let n = min(a.count, b.count)
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                for i in 0..<n { sum += pa[i] * pb[i] }
            }
        }
        return sum
    }
}
