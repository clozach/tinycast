import AppKit
import CoreText

@main
@MainActor
struct GridGlyphChecks {
    static let size = CGSize(width: 64, height: 64)

    static func main() {
        let hyphen = GridGlyphLine.fitting("‐", in: size)
        let dash = GridGlyphLine.fitting("—", in: size)
        precondition(dash.width > hyphen.width)
        precondition(dash.ascent == hyphen.ascent && dash.descent == hyphen.descent)
        let wide = GridGlyphLine.fitting("d㏖→→→", in: size)
        precondition(wide.width <= size.width + 1)
        for scale in [1, 2] {
            for text in ["‐", "—", "◌\u{301}", "🧘🏻‍♀️", "→", "🐻‍❄️"] {
                checkBox(text, scale: scale)
            }
            let missing = GridGlyphLine.fitting("\u{10FFFF}", in: size)
            precondition(pixels(missing, scale: scale, outlined: false) == pixels(missing, scale: scale, outlined: true))
        }
        checkNamedFont()
        print("Measured dash widths, fitted multi-glyph line and dotted-circle / symbol / emoji boxes at 1× and 2×")
    }

    /// A font read from a file draws its own shapes; an unreadable one leaves the system font in place.
    static func checkNamedFont() {
        let file = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Zapfino.ttf")
        let system = GridGlyphLine.fitting("Q", in: size)
        let named = GridGlyphLine.fitting("Q", fontFile: file, in: size)
        precondition(pixels(named, scale: 2, outlined: false) != pixels(system, scale: 2, outlined: false))
        precondition(named.width <= size.width + 1 && named.height <= size.height + 1)
        let absent = GridGlyphLine.fitting("Q", fontFile: URL(fileURLWithPath: "/nowhere.ttf"), in: size)
        precondition(pixels(absent, scale: 2, outlined: false) == pixels(system, scale: 2, outlined: false))
    }

    /// Compare on/off pixels against the typographic rectangle; interior glyph pixels stay identical.
    static func checkBox(_ text: String, scale: Int) {
        let layout = GridGlyphLine.fitting(text, in: size)
        let plain = pixels(layout, scale: scale, outlined: false)
        let framed = pixels(layout, scale: scale, outlined: true)
        let side = Int(size.width) * scale
        let left = Int(((size.width - layout.width) * CGFloat(scale) / 2).rounded())
        let top = Int(((size.height - layout.height) * CGFloat(scale) / 2).rounded())
        let right = left + Int((layout.width * CGFloat(scale)).rounded()) - 1
        let bottom = top + Int((layout.height * CGFloat(scale)).rounded()) - 1
        var added = 0
        for y in 0..<side {
            for x in 0..<side {
                let pixel = (y * side + x) * 4
                if plain[pixel..<pixel + 4] == framed[pixel..<pixel + 4] { continue }
                let horizontal = (left...right).contains(x) && (y == top || y == bottom)
                let vertical = (top...bottom).contains(y) && (x == left || x == right)
                precondition(horizontal || vertical, "Moved ink or stray outline for \(text) at \(x),\(y)")
                added += 1
            }
        }
        precondition(added > 8 && added < 2 * (right - left + bottom - top), "Expected a dashed box for \(text)")
    }

    static func pixels(_ layout: GridGlyphLine, scale: Int, outlined: Bool) -> [UInt8] {
        let side = Int(size.width) * scale
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        layout.draw(in: context, size: size, scale: CGFloat(scale), ink: NSColor.black.cgColor, outlined: outlined)
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
    }
}
