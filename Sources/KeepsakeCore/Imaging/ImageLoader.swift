import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageLoader {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Decodes a photo upright (EXIF rotation applied), scaled so its longest side is at most `maxPixel`.
    public static func loadImage(url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A representative frame from a video, upright.
    public static func videoPoster(url: URL, maxPixel: Int) -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try? blockingAwait {
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            let at = CMTime(seconds: duration.isFinite ? min(1.0, duration / 2) : 0, preferredTimescale: 600)
            return UncheckedImage(image: try await generator.image(at: at).image)
        }.image
    }

    private struct UncheckedImage: @unchecked Sendable { let image: CGImage }

    public static func resized(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxPixel else { return image }
        let scale = Double(maxPixel) / Double(longest)
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    @discardableResult
    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// Difference hash: 64 bits describing how brightness changes across the picture.
    /// Resized, recompressed and lightly edited copies of a photo give (nearly) the same bits.
    public static func dhash(_ image: CGImage) -> Int64? {
        let w = 9, h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var bits: UInt64 = 0
        for y in 0..<h {
            for x in 0..<(w - 1) {
                bits <<= 1
                if pixels[y * w + x] > pixels[y * w + x + 1] { bits |= 1 }
            }
        }
        return Int64(bitPattern: bits)
    }

    /// A square crop around a rectangle (in pixels, origin top-left), padded and scaled to `size`.
    public static func squareCrop(_ image: CGImage, around rect: CGRect, padding: CGFloat, size: Int) -> CGImage? {
        let side = max(rect.width, rect.height) * (1 + padding * 2)
        var crop = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        crop = crop.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard crop.width >= 4, crop.height >= 4, let cropped = image.cropping(to: crop) else { return nil }
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        // Aspect-fill, in case the crop was clipped at an image edge.
        let scale = CGFloat(size) / min(crop.width, crop.height)
        let w = crop.width * scale, h = crop.height * scale
        ctx.draw(cropped, in: CGRect(x: (CGFloat(size) - w) / 2, y: (CGFloat(size) - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }
}
