import AppKit
import CoreText
import SwiftUI

/// An opted-in text tile uses one shaped line for both the visible glyph and its selection.
struct ExtensionGridGlyph: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.self) private var environment
    let text: String
    let outlined: Bool
    var fontFile: URL?

    var body: some View {
        Canvas { graphics, size in
            let layout = GridGlyphLine.fitting(text, fontFile: fontFile, in: size)
            let ink = Color.primary.resolve(in: environment).cgColor
            graphics.withCGContext { context in
                layout.draw(in: context, size: size, scale: displayScale, ink: ink, outlined: outlined)
            }
        }
        .accessibilityLabel(Text(verbatim: text))
    }
}

/// Reads a font from an extension's assets without registering it with the app or the system.
enum GridGlyphFont {
    private static let descriptors = NSCache<NSURL, CTFontDescriptor>()

    static func font(_ file: URL?, size: CGFloat) -> NSFont {
        guard let file, let descriptor = descriptor(file) else { return .systemFont(ofSize: size) }
        return CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
    }

    private static func descriptor(_ file: URL) -> CTFontDescriptor? {
        if let known = descriptors.object(forKey: file as NSURL) { return known }
        guard
            let found = (CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor])?.first
        else { return nil }
        descriptors.setObject(found, forKey: file as NSURL)
        return found
    }
}

struct GridGlyphLine {
    let line: CTLine
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    var height: CGFloat { ascent + descent }

    private init(_ text: String, fontFile: URL?, pointSize: CGFloat) {
        let attributed = NSAttributedString(string: text, attributes: [
            .font: GridGlyphFont.font(fontFile, size: pointSize),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        line = CTLineCreateWithAttributedString(attributed)
        var above: CGFloat = 0, below: CGFloat = 0
        width = CGFloat(CTLineGetTypographicBounds(line, &above, &below, nil))
        ascent = above
        descent = below
    }

    static func fitting(_ text: String, fontFile: URL? = nil, in size: CGSize) -> Self {
        let nominal = max(1, min(size.width, size.height) * 0.72)
        let natural = Self(text, fontFile: fontFile, pointSize: nominal)
        let scale = min(size.width / max(1, natural.width), size.height / max(1, natural.height))
        return scale < 1 ? Self(text, fontFile: fontFile, pointSize: max(1, nominal * scale)) : natural
    }

    private var hasFontCoverage: Bool {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        return !runs.isEmpty && runs.allSatisfy { run in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[kCTFontAttributeName] as? NSFont,
                !font.fontName.contains("LastResort")
            else { return false }
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            return !glyphs.contains(0)
        }
    }

    /// The context uses the view's top-left origin. Stroke and text share the snapped origin.
    func draw(in context: CGContext, size: CGSize, scale: CGFloat, ink: CGColor, outlined: Bool) {
        let pixel = 1 / max(1, scale)
        func snapped(_ value: CGFloat) -> CGFloat { (value / pixel).rounded() * pixel }
        let box = CGRect(
            x: snapped((size.width - width) / 2), y: snapped((size.height - height) / 2),
            width: snapped(width), height: snapped(height))
        if outlined, box.width > pixel, box.height > pixel, hasFontCoverage {
            context.saveGState()
            context.setAlpha(0.45)
            context.setStrokeColor(ink)
            context.setLineWidth(pixel)
            context.setLineDash(phase: 0, lengths: [2, 2])
            context.stroke(box.insetBy(dx: pixel / 2, dy: pixel / 2))
            context.restoreGState()
        }

        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: box.minX, y: box.minY + ascent)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(ink)
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
