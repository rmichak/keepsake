import CoreGraphics
import Foundation

/// Where the stamp-coloured marks are in a picture, for reading a film camera's date stamp.
///
/// A camera back exposes the date onto the film through a seven-segment mask, so it comes out
/// as small glowing orange or red digits, each made of up to seven bars, in the bottom-right
/// corner of the frame. This finds those digits and reads each one from which bars are lit.
struct StampMask {
    let width: Int
    let height: Int
    /// Row by row from the top: 1 where the colour could be a stamp.
    let bits: [UInt8]

    init(width: Int, height: Int, bits: [UInt8]) {
        self.width = width
        self.height = height
        self.bits = bits
    }

    /// Works on a copy no bigger than `maxPixel` on its long side. Nil if the picture can't be drawn.
    init?(_ image: CGImage, maxPixel: Int = 1600) {
        let scale = min(1, Double(maxPixel) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var bits = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) where Self.isStampColour(Int(rgba[i * 4]), Int(rgba[i * 4 + 1]), Int(rgba[i * 4 + 2])) {
            bits[i] = 1
        }
        self.init(width: w, height: h, bits: bits)
    }

    /// Bright orange to red, far redder than blue and clearly redder than green: the glow of a
    /// date stamp, whose brightest middle can be nearly yellow-white.
    static func isStampColour(_ r: Int, _ g: Int, _ b: Int) -> Bool {
        r >= 170 && r - b >= 100 && r - g >= 30
    }

    private func at(_ x: Int, _ y: Int) -> UInt8 { bits[y * width + x] }

    // MARK: Turning

    /// The mask as the camera saw it, whichever way the picture was turned: upright, turned a
    /// quarter either way (the camera held sideways), and upside down (a print scanned that way).
    func allTurns() -> [StampMask] { [self, turnedClockwise(), turnedHalf(), turnedCounterclockwise()] }

    func turnedClockwise() -> StampMask {
        var out = [UInt8](repeating: 0, count: bits.count)
        let w = height, h = width
        for y in 0..<h { for x in 0..<w { out[y * w + x] = at(y, height - 1 - x) } }
        return StampMask(width: w, height: h, bits: out)
    }

    func turnedCounterclockwise() -> StampMask {
        var out = [UInt8](repeating: 0, count: bits.count)
        let w = height, h = width
        for y in 0..<h { for x in 0..<w { out[y * w + x] = at(width - 1 - y, x) } }
        return StampMask(width: w, height: h, bits: out)
    }

    func turnedHalf() -> StampMask { StampMask(width: width, height: height, bits: bits.reversed()) }

    // MARK: Reading

    struct Glyph {
        var x0: Int, y0: Int, x1: Int, y1: Int   // bounds of the lit pixels, inclusive
        var h: Int { y1 - y0 + 1 }
        var w: Int { x1 - x0 + 1 }
    }

    /// The text of each row of stamp digits along the bottom of the frame, such as "'98 7 15".
    /// Rows with a digit that can't be read are left out rather than guessed.
    func stampLines() -> [String] {
        let base = min(width, height)
        guard base >= 120 else { return [] }
        let top = height * 6 / 10            // stamps sit in the bottom of the frame
        // Joining gaps a pixel or two wide puts the separate bars of one digit together. In a small
        // picture that can also join the apostrophe to the year, so it is tried without as well.
        var result: [String] = []
        for radius in [max(1, base / 900), 0] {
            for line in stampLines(top: top, radius: radius, base: base) where !result.contains(line) { result.append(line) }
        }
        return result
    }

    private func stampLines(top: Int, radius: Int, base: Int) -> [String] {
        let glyphs = components(fromRow: top, radius: radius)
        guard !glyphs.isEmpty, glyphs.count < 4000 else { return [] }

        let minDigit = max(8, Int(Double(base) * 0.012)), maxDigit = Int(Double(base) * 0.09)
        let digits = glyphs.filter { $0.h >= minDigit && $0.h <= maxDigit && $0.w <= $0.h && $0.w * 10 >= $0.h }
            .sorted { $0.x0 < $1.x0 }

        // Rows of digits about the same height, bottoms lined up, close together. A 1, 4 or 7 is a
        // little shorter than the rest: it has no bar along the bottom, or the top.
        var lines: [[Glyph]] = []
        for g in digits {
            if let i = lines.firstIndex(where: { line in
                let last = line[line.count - 1]
                let tallest = line.max { $0.h < $1.h }!
                let h = max(g.h, tallest.h)
                return abs(g.y1 - tallest.y1) * 4 <= h && abs(g.h - tallest.h) * 10 <= h * 3 && g.x0 - last.x1 <= h * 2
            }) {
                lines[i].append(g)
            } else {
                lines.append([g])
            }
        }

        var result: [String] = []
        for line in lines where line.count >= 4 {
            let lineH = line.map(\.h).max()!
            let lineTop = line.map(\.y0).min()!
            let lineBottom = line.map(\.y1).max()!
            // The apostrophe before a two-digit year: a short mark level with the tops of the digits.
            let marks = glyphs.filter { g in
                g.h * 20 >= lineH * 3 && g.h * 2 <= lineH && g.w * 5 <= lineH * 2
                    && abs(g.y0 - lineTop) * 5 <= lineH && g.x0 >= line[0].x0 - lineH * 2 && g.x1 <= line[line.count - 1].x1
            }
            var items: [(glyph: Glyph, text: String?)] = line.map { ($0, readDigit($0, top: lineTop, bottom: lineBottom)) } + marks.map { ($0, "'") }
            guard !items.contains(where: { $0.text == nil }) else { continue }
            // A 1's bars sit at the right of its space; measure gaps from where its space begins.
            let others = items.filter { $0.text != "1" && $0.text != "'" }.map(\.glyph.w).sorted()
            let digitWidth = others.isEmpty ? lineH / 2 : others[others.count / 2]
            for i in items.indices where items[i].text == "1" {
                items[i].glyph.x0 = min(items[i].glyph.x0, items[i].glyph.x1 - digitWidth + 1)
            }
            items.sort { $0.glyph.x1 < $1.glyph.x1 }
            var text = ""
            for (i, item) in items.enumerated() {
                if i > 0 {
                    let gap = item.glyph.x0 - items[i - 1].glyph.x1
                    // Digits of one number sit close; a field (year, month, day) is set apart by about a digit's width.
                    if gap * 3 > lineH, items[i - 1].text != "'" { text += " " }
                }
                text += item.text ?? ""
            }
            // Any thin red or orange streak reads as a 1 (stripes, balloon strings, hangers), so a row
            // of nearly all 1s is far more often streaks than a stamp. Every real stamp but the rare
            // all-1s dates ("'11 1 11") has at least two other digits.
            guard text.filter({ $0.isNumber && $0 != "1" }).count >= 2 else { continue }
            result.append(text)
        }
        return result
    }

    /// Which of the seven bars of a digit are lit, read from the mask between the digit's left
    /// and right edges and the row's top and bottom.
    func readDigit(_ glyph: Glyph, top: Int, bottom: Int) -> String? {
        var g = glyph
        g.y0 = min(g.y0, top)
        g.y1 = max(g.y1, bottom)
        // A 1 is just the two right-hand bars: a narrow mark.
        if g.w * 3 < g.h { return "1" }
        func lit(_ fx0: Double, _ fx1: Double, _ fy0: Double, _ fy1: Double) -> Bool {
            let xa = g.x0 + Int(Double(g.w) * fx0), xb = max(xa + 1, g.x0 + Int(Double(g.w) * fx1))
            let ya = g.y0 + Int(Double(g.h) * fy0), yb = max(ya + 1, g.y0 + Int(Double(g.h) * fy1))
            var on = 0, all = 0
            for y in ya..<min(yb, height) { for x in xa..<min(xb, width) { all += 1; on += Int(at(x, y)) } }
            return all > 0 && on * 10 >= all * 3
        }
        let segments = [
            lit(0.25, 0.75, 0.00, 0.17),   // 0 top
            lit(0.00, 0.30, 0.18, 0.42),   // 1 upper left
            lit(0.70, 1.00, 0.18, 0.42),   // 2 upper right
            lit(0.25, 0.75, 0.42, 0.58),   // 3 middle
            lit(0.00, 0.30, 0.58, 0.82),   // 4 lower left
            lit(0.70, 1.00, 0.58, 0.82),   // 5 lower right
            lit(0.25, 0.75, 0.83, 1.00),   // 6 bottom
        ]
        let code = segments.enumerated().reduce(0) { $0 | ($1.element ? 1 << $1.offset : 0) }
        return Self.digitCodes[code]
    }

    private static let digitCodes: [Int: String] = {
        func code(_ lit: [Int]) -> Int { lit.reduce(0) { $0 | 1 << $1 } }
        var table: [Int: String] = [:]
        let shapes: [(String, [[Int]])] = [
            ("0", [[0, 1, 2, 4, 5, 6]]),
            ("1", [[2, 5], [1, 4]]),
            ("2", [[0, 2, 3, 4, 6]]),
            ("3", [[0, 2, 3, 5, 6]]),
            ("4", [[1, 2, 3, 5]]),
            ("5", [[0, 1, 3, 5, 6]]),
            ("6", [[0, 1, 3, 4, 5, 6], [1, 3, 4, 5, 6]]),
            ("7", [[0, 2, 5], [0, 1, 2, 5]]),
            ("8", [[0, 1, 2, 3, 4, 5, 6]]),
            ("9", [[0, 1, 2, 3, 5, 6], [0, 1, 2, 3, 5]]),
        ]
        for (digit, variants) in shapes { for lit in variants { table[code(lit)] = digit } }
        return table
    }()

    /// Groups of stamp-coloured pixels from `fromRow` down, each joined across gaps up to
    /// `radius` wide, with the bounds of the pixels themselves.
    private func components(fromRow: Int, radius: Int) -> [Glyph] {
        let rows = height - fromRow
        guard rows > 0 else { return [] }
        // Grow every lit pixel by `radius`, so the separate bars of one digit touch.
        var grown = [UInt8](repeating: 0, count: width * rows)
        var across = [UInt8](repeating: 0, count: width * rows)
        for y in 0..<rows {
            let row = (fromRow + y) * width
            var lastLit = Int.min / 2
            for x in 0..<width {
                if bits[row + x] != 0 { lastLit = x }
                if x - lastLit <= radius { across[y * width + x] = 1 }
            }
            lastLit = Int.max / 2
            for x in stride(from: width - 1, through: 0, by: -1) {
                if bits[row + x] != 0 { lastLit = x }
                if lastLit - x <= radius { across[y * width + x] = 1 }
            }
        }
        for x in 0..<width {
            var lastLit = Int.min / 2
            for y in 0..<rows {
                if across[y * width + x] != 0 { lastLit = y }
                if y - lastLit <= radius { grown[y * width + x] = 1 }
            }
            lastLit = Int.max / 2
            for y in stride(from: rows - 1, through: 0, by: -1) {
                if across[y * width + x] != 0 { lastLit = y }
                if lastLit - y <= radius { grown[y * width + x] = 1 }
            }
        }

        // Label the grown groups; keep the bounds of the original pixels in each.
        var label = [Int32](repeating: -1, count: width * rows)
        var glyphs: [Glyph] = []
        var stack: [Int] = []
        for start in 0..<(width * rows) where grown[start] != 0 && label[start] < 0 {
            let id = Int32(glyphs.count)
            var g = Glyph(x0: Int.max, y0: Int.max, x1: Int.min, y1: Int.min)
            label[start] = id
            stack.append(start)
            while let p = stack.popLast() {
                let x = p % width, y = p / width
                if bits[(fromRow + y) * width + x] != 0 {
                    g.x0 = min(g.x0, x); g.x1 = max(g.x1, x)
                    g.y0 = min(g.y0, fromRow + y); g.y1 = max(g.y1, fromRow + y)
                }
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < rows else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < width else { continue }
                        let q = ny * width + nx
                        if grown[q] != 0 && label[q] < 0 { label[q] = id; stack.append(q) }
                    }
                }
            }
            if g.x0 <= g.x1 { glyphs.append(g) }
            if glyphs.count >= 4000 { break }
        }
        return glyphs
    }
}
