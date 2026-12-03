import CoreGraphics
import CoreText
import Foundation

/// The four faces the renderer may ask for. P8.1 resolves each one through
/// real faces first, then a synthetic fallback (stroke or shear) last.
public enum FontStyle: String, CaseIterable, Codable, Sendable {
    case regular
    case bold
    case italic
    case boldItalic = "bold-italic"

    public var isBold: Bool {
        self == .bold || self == .boldItalic
    }

    public var isItalic: Bool {
        self == .italic || self == .boldItalic
    }

    public static func style(bold: Bool, italic: Bool) -> FontStyle {
        switch (bold, italic) {
        case (false, false): return .regular
        case (true, false): return .bold
        case (false, true): return .italic
        case (true, true): return .boldItalic
        }
    }
}

/// Measured cell geometry. Sizes are integer device pixels so a glyph and its
/// neighbours always share the same grid at every backing scale.
public struct FontMetrics: Equatable, Sendable {
    public let scale: CGFloat
    /// Cell width in device pixels.
    public let cellWidth: Int
    /// Cell height in device pixels.
    public let cellHeight: Int
    /// Text metrics in points, used for baseline placement only.
    public let ascent: CGFloat
    public let descent: CGFloat
    public let leading: CGFloat

    public init(font: CTFont, scale: CGFloat) {
        let safeScale = max(0.5, scale)
        self.scale = safeScale

        var glyph = CGGlyph(0)
        var character = Array("M".utf16)[0]
        _ = CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        var advance = CGSize.zero
        _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)

        let measuredWidth = advance.width > 0 ? advance.width : CTFontGetSize(font) * 0.6
        // Round once at 1x, then scale the integer size. This keeps 2x exactly
        // twice 1x instead of accumulating a second ceil at the higher scale.
        let baseWidth = max(1, Int(ceil(measuredWidth)))
        self.cellWidth = max(1, Int((Double(baseWidth) * safeScale).rounded()))

        self.ascent = CTFontGetAscent(font)
        self.descent = CTFontGetDescent(font)
        self.leading = CTFontGetLeading(font)
        let measuredHeight = self.ascent + self.descent + self.leading
        let baseHeight = max(1, Int(ceil(measuredHeight)))
        self.cellHeight = max(1, Int((Double(baseHeight) * safeScale).rounded()))
    }

    /// Cell size in points, derived from the integer pixel size.
    public var cellWidthPoints: CGFloat { CGFloat(cellWidth) / scale }
    public var cellHeightPoints: CGFloat { CGFloat(cellHeight) / scale }

    public func rowMinY(_ row: Int, in bounds: CGRect) -> CGFloat {
        bounds.maxY - CGFloat(row + 1) * cellHeightPoints
    }

    public func baselineY(_ row: Int, in bounds: CGRect) -> CGFloat {
        let top = rowMinY(row, in: bounds) + cellHeightPoints
        let line = ascent + descent
        let gap = max(0, cellHeightPoints - line) / 2
        return top - gap - ascent
    }

    public func cellRect(column: Int, row: Int, width: Int = 1, in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.minX + CGFloat(column) * cellWidthPoints,
            y: rowMinY(row, in: bounds),
            width: CGFloat(max(1, width)) * cellWidthPoints,
            height: cellHeightPoints
        )
    }
}

/// A font chosen for a cluster, with the reason it was chosen and whether the
/// style had to be synthesised. The last-resort face is reported explicitly so
/// callers can draw a visible fallback instead of silently shipping tofu.
public struct ResolvedFace: @unchecked Sendable {
    public enum Source: String, Codable, Sendable {
        case primary
        case userFallback = "user-fallback"
        case systemFallback = "system-fallback"
        case emoji
        case lastResort = "last-resort"
    }

    public let font: CTFont
    public let postScriptName: String
    public let source: Source
    public let syntheticBold: Bool
    public let syntheticItalic: Bool

    public init(
        font: CTFont,
        postScriptName: String,
        source: Source,
        syntheticBold: Bool,
        syntheticItalic: Bool
    ) {
        self.font = font
        self.postScriptName = postScriptName
        self.source = source
        self.syntheticBold = syntheticBold
        self.syntheticItalic = syntheticItalic
    }

    public var isLastResort: Bool {
        postScriptName == "LastResort"
    }

    public var isColorGlyph: Bool {
        CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
    }
}

extension ResolvedFace: Equatable {
    public static func == (lhs: ResolvedFace, rhs: ResolvedFace) -> Bool {
        lhs.postScriptName == rhs.postScriptName
            && lhs.source == rhs.source
            && lhs.syntheticBold == rhs.syntheticBold
            && lhs.syntheticItalic == rhs.syntheticItalic
    }
}
