// Draws the Keepsake app icon and writes App/Assets.xcassets/AppIcon.appiconset.
// Usage: swift scripts/make-icon.swift <repo root>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, a])! }

func draw(size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    ctx.interpolationQuality = .high

    // Rounded-square tile with a warm gradient.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0, 0, 0.28))
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil))
    ctx.setFillColor(color(255, 140, 80))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil))
    ctx.clip()
    let background = CGGradient(colorsSpace: space, colors: [color(255, 190, 92), color(255, 122, 89), color(232, 74, 111)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])

    // A photo print: white card with a little landscape in it.
    func card(center: CGPoint, angle: CGFloat, sky: [CGColor], hill: CGColor, far: CGColor, sun: CGColor?) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)
        let paper = CGRect(x: -215, y: -250, width: 430, height: 500)
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: color(90, 20, 30, 0.35))
        ctx.addPath(CGPath(roundedRect: paper, cornerWidth: 30, cornerHeight: 30, transform: nil))
        ctx.setFillColor(color(255, 253, 248))
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        let photo = CGRect(x: -183, y: -130, width: 366, height: 348)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: photo, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.clip()
        let gradient = CGGradient(colorsSpace: space, colors: sky as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: photo.maxY), end: CGPoint(x: 0, y: photo.minY), options: [])
        if let sun {
            ctx.setFillColor(sun)
            ctx.fillEllipse(in: CGRect(x: 40, y: 60, width: 96, height: 96))
        }
        ctx.setFillColor(far)
        ctx.move(to: CGPoint(x: -183, y: -130)); ctx.addLine(to: CGPoint(x: -183, y: -20)); ctx.addLine(to: CGPoint(x: -70, y: 78))
        ctx.addLine(to: CGPoint(x: 40, y: -30)); ctx.addLine(to: CGPoint(x: 183, y: -130)); ctx.closePath(); ctx.fillPath()
        ctx.setFillColor(hill)
        ctx.move(to: CGPoint(x: -110, y: -130)); ctx.addLine(to: CGPoint(x: 70, y: 22)); ctx.addLine(to: CGPoint(x: 183, y: -64))
        ctx.addLine(to: CGPoint(x: 183, y: -130)); ctx.closePath(); ctx.fillPath()
        ctx.restoreGState()
        ctx.restoreGState()
    }

    card(center: CGPoint(x: 452, y: 548), angle: 0.17, sky: [color(196, 208, 226), color(226, 232, 240)], hill: color(150, 164, 186), far: color(176, 188, 206), sun: nil)
    card(center: CGPoint(x: 560, y: 478), angle: -0.10, sky: [color(96, 178, 236), color(190, 228, 250)], hill: color(46, 140, 120), far: color(88, 176, 150), sun: color(255, 214, 92))
    ctx.restoreGState()
    return ctx.makeImage()!
}

let iconset = root.appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
var images: [[String: String]] = []
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    let destination = CGImageDestinationCreateWithURL(iconset.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, draw(size: points * scale), nil)
    CGImageDestinationFinalize(destination)
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: iconset.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": ["version": 1, "author": "xcode"]], options: [.prettyPrinted])
    .write(to: root.appendingPathComponent("App/Assets.xcassets/Contents.json"))
print("wrote \(iconset.path)")
