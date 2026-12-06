import CoreGraphics
import CoreText
import Foundation

public enum FontRole: String, Codable, Sendable {
    case regular
    case bold
    case italic
    case boldItalic = "bold-italic"
}

/// The four faces the reference renderer needs. An empty family selects the
/// system monospaced face (SF Mono); fixtures name a family to stay stable.
public struct TerminalFont: @unchecked Sendable {
    public let regular: CTFont
    public let bold: CTFont
    public let italic: CTFont
    public let boldItalic: CTFont

    public init(family: String = "", size: CGFloat = TerminalFont.defaultSize) {
        if family.isEmpty || family == TerminalFont.systemFamilyName {
            self.regular = TerminalFont.system(size: size, bold: false, italic: false)
            self.bold = TerminalFont.system(size: size, bold: true, italic: false)
            self.italic = TerminalFont.system(size: size, bold: false, italic: true)
            self.boldItalic = TerminalFont.system(size: size, bold: true, italic: true)
            return
        }
        if let regular = TerminalFont.make("\(family)-Regular", size: size) {
            self.regular = regular
        } else {
            self.regular = CTFontCreateUIFontForLanguage(.system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }
        self.bold = TerminalFont.make("\(family)-Bold", size: size) ?? self.regular
        self.italic = TerminalFont.make("\(family)-Italic", size: size) ?? self.regular
        self.boldItalic = TerminalFont.make("\(family)-BoldItalic", size: size) ?? self.bold
    }

    private static func make(_ name: String, size: CGFloat) -> CTFont? {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let actual = CTFontCopyPostScriptName(font) as String
        guard actual.caseInsensitiveCompare(name) == .orderedSame else { return nil }
        return font
    }

    public func face(_ role: FontRole) -> CTFont {
        switch role {
        case .regular: return regular
        case .bold: return bold
        case .italic: return italic
        case .boldItalic: return boldItalic
        }
    }

    public static func role(bold: Bool, italic: Bool) -> FontRole {
        switch (bold, italic) {
        case (false, false): return .regular
        case (true, false): return .bold
        case (false, true): return .italic
        case (true, true): return .boldItalic
        }
    }
}

/// Measured cell geometry. All points are in a y-up coordinate space, so row 0
/// is the top row when its origin is computed from `bounds.maxY`.
public struct TerminalMetrics: Equatable, Sendable {
    public var cellWidth: CGFloat
    public var cellHeight: CGFloat
    public var ascent: CGFloat
    public var descent: CGFloat
    public var leading: CGFloat

    public init(font: TerminalFont) {
        let face = font.regular
        var glyphs = [CGGlyph](repeating: 0, count: 1)
        var characters = [UniChar](repeating: 0, count: 1)
        characters[0] = Array("M".utf16)[0]
        _ = CTFontGetGlyphsForCharacters(face, &characters, &glyphs, 1)
        var advance = CGSize.zero
        _ = CTFontGetAdvancesForGlyphs(face, .horizontal, &glyphs, &advance, 1)
        // A monospaced face reports the same advance for every glyph. Keep a
        // defensive floor so an unexpected fallback cannot produce zero cells.
        self.cellWidth = max(1, ceil(advance.width))
        self.ascent = CTFontGetAscent(face)
        self.descent = CTFontGetDescent(face)
        // A tall leading spreads rows apart; cap it so line spacing stays
        // close to the face. The cell height is whole points so rows never
        // straddle a pixel.
        self.leading = min(CTFontGetLeading(face), TerminalFont.maximumLeading)
        self.cellHeight = max(1, ceil(ascent + descent + leading))
    }

    public func rowMinY(_ row: Int, in bounds: CGRect) -> CGFloat {
        bounds.maxY - CGFloat(row + 1) * cellHeight
    }

    public func cellRect(column: Int, row: Int, width: Int = 1, in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.minX + CGFloat(column) * cellWidth,
            y: rowMinY(row, in: bounds),
            width: CGFloat(width) * cellWidth,
            height: cellHeight
        )
    }

    /// CoreText draws from a baseline. Centre the face's ascent/descent inside
    /// the measured cell so fixture geometry does not depend on leading.
    public func baselineY(_ row: Int, in bounds: CGRect) -> CGFloat {
        let top = rowMinY(row, in: bounds) + cellHeight
        let line = ascent + descent
        let gap = max(0, cellHeight - line) / 2
        return top - gap - ascent
    }
}
