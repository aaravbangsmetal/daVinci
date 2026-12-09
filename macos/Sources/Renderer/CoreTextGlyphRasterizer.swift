import CoreGraphics
import CoreText
import Foundation

/// Rasterizes glyphs from a `FontCatalog` into tight glyph bitmaps.
///
/// Fonts that carry colour glyphs render into a premultiplied BGRA buffer;
/// every other face renders coverage into an 8-bit grayscale buffer. The font
/// is rebuilt from the key's PostScript name at the requested scale, so a key
/// can be replayed after its page was evicted.
public final class CoreTextGlyphRasterizer: GlyphRasterizing {
    public let catalog: FontCatalog

    private struct FontKey: Hashable {
        let name: String
        let scale: Int
        let style: FontStyle
    }

    private var fonts: [FontKey: CTFont] = [:]

    public init(catalog: FontCatalog) {
        self.catalog = catalog
    }

    public func rasterize(_ key: GlyphKey) -> GlyphBitmap? {
        let font = resolvedFont(for: key)
        var glyph = key.glyph

        var bounds = CGRect.zero
        _ = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &bounds, 1)
        let minX = Int(bounds.minX.rounded(.down))
        let minY = Int(bounds.minY.rounded(.down))
        let maxX = Int(bounds.maxX.rounded(.up))
        let maxY = Int(bounds.maxY.rounded(.up))
        let width = maxX - minX
        let height = maxY - minY
        guard width > 0, height > 0 else { return nil }

        let isColor = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        let format: AtlasFormat = isColor ? .bgra : .r8
        guard let pixels = isColor
            ? drawColor(font: font, glyph: glyph, width: width, height: height, origin: CGPoint(x: -minX, y: -minY))
            : drawMask(font: font, glyph: glyph, width: width, height: height, origin: CGPoint(x: -minX, y: -minY))
        else {
            return nil
        }

        return GlyphBitmap(
            format: format,
            width: width,
            height: height,
            bearingX: minX,
            bearingY: -maxY,
            pixels: pixels
        )
    }

    private func resolvedFont(for key: GlyphKey) -> CTFont {
        let fontKey = FontKey(name: key.font, scale: key.scale, style: key.style)
        if let cached = fonts[fontKey] { return cached }

        let size = max(0.1, catalog.size * key.scaleValue)
        var font = CTFontCreateWithName(key.font as CFString, size, nil)
        if key.style.isBold, let bold = copy(font, trait: .traitBold, size: size) {
            font = bold
        }
        if key.style.isItalic, let italic = copy(font, trait: .traitItalic, size: size) {
            font = italic
        }
        fonts[fontKey] = font
        return font
    }

    private func copy(
        _ font: CTFont,
        trait: CTFontSymbolicTraits,
        size: CGFloat
    ) -> CTFont? {
        CTFontCreateCopyWithSymbolicTraits(font, size, nil, trait, trait)
    }

    private func drawMask(
        font: CTFont,
        glyph: CGGlyph,
        width: Int,
        height: Int,
        origin: CGPoint
    ) -> [UInt8]? {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(false)
        // One phase-0 image per glyph: the draw path snaps its quads to whole
        // device pixels and samples the atlas 1:1, so a second subpixel phase
        // would only blur the same glyph.
        context.setAllowsFontSubpixelPositioning(false)
        context.setAllowsFontSubpixelQuantization(false)

        var mutableGlyph = glyph
        var position = origin
        CTFontDrawGlyphs(font, &mutableGlyph, &position, 1, context)
        return copyPixels(from: context, width: width, height: height, bytesPerPixel: 1)
    }

    private func drawColor(
        font: CTFont,
        glyph: CGGlyph,
        width: Int,
        height: Int,
        origin: CGPoint
    ) -> [UInt8]? {
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(false)
        // One phase-0 image per glyph: the draw path snaps its quads to whole
        // device pixels and samples the atlas 1:1, so a second subpixel phase
        // would only blur the same glyph.
        context.setAllowsFontSubpixelPositioning(false)
        context.setAllowsFontSubpixelQuantization(false)

        var mutableGlyph = glyph
        var position = origin
        CTFontDrawGlyphs(font, &mutableGlyph, &position, 1, context)
        return copyPixels(from: context, width: width, height: height, bytesPerPixel: 4)
    }

    private func copyPixels(
        from context: CGContext,
        width: Int,
        height: Int,
        bytesPerPixel: Int
    ) -> [UInt8]? {
        guard let base = context.data else { return nil }
        let sourceRow = context.bytesPerRow
        let destinationRow = width * bytesPerPixel
        let source = base.bindMemory(to: UInt8.self, capacity: sourceRow * height)
        var pixels = [UInt8](repeating: 0, count: destinationRow * height)
        for row in 0..<height {
            let sourceStart = row * sourceRow
            let destinationStart = row * destinationRow
            for column in 0..<destinationRow {
                pixels[destinationStart + column] = source[sourceStart + column]
            }
        }
        return pixels
    }
}
