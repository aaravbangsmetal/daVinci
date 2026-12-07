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
        // A missing or proportional family would spread glyphs across cells
        // sized for its widest letter, so anything else uses the system face.
        let named = family.isEmpty || family == TerminalFont.systemFamilyName
            ? nil
            : TerminalFont.monospaced(family: family, size: size)
        guard let regular = named else {
            self.regular = TerminalFont.system(size: size, bold: false, italic: false)
            self.bold = TerminalFont.system(size: size, bold: true, italic: false)
            self.italic = TerminalFont.system(size: size, bold: false, italic: true)
            self.boldItalic = TerminalFont.system(size: size, bold: true, italic: true)
            return
        }
        self.regular = regular
        self.bold = TerminalFont.styled(regular, .traitBold) ?? regular
        self.italic = TerminalFont.styled(regular, .traitItalic) ?? regular
        self.boldItalic = TerminalFont.styled(regular, [.traitBold, .traitItalic]) ?? self.bold
    }

    /// Resolves a family by name, then by PostScript name, and accepts it only
    /// when the face is monospaced.
    static func monospaced(family: String, size: CGFloat) -> CTFont? {
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontFamilyNameAttribute: family] as CFDictionary
        )
        let candidates = [
            CTFontCreateWithFontDescriptor(descriptor, size, nil),
            CTFontCreateWithName(family as CFString, size, nil),
            CTFontCreateWithName("\(family)-Regular" as CFString, size, nil),
        ]
        return candidates.first { font in
            let actualFamily = CTFontCopyFamilyName(font) as String
            let actualName = CTFontCopyPostScriptName(font) as String
            let named = actualFamily.caseInsensitiveCompare(family) == .orderedSame
                || actualName.caseInsensitiveCompare(family) == .orderedSame
                || actualName.caseInsensitiveCompare("\(family)-Regular") == .orderedSame
            return named && CTFontGetSymbolicTraits(font).contains(.traitMonoSpace)
        }
    }

    private static func styled(_ font: CTFont, _ traits: CTFontSymbolicTraits) -> CTFont? {
        CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits)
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

    public init(font: TerminalFont, displayScale: CGFloat = 2) {
        let face = font.regular
        let scale = max(1, displayScale)
        var glyphs = [CGGlyph](repeating: 0, count: 1)
        var characters = [UniChar](repeating: 0, count: 1)
        characters[0] = Array("0".utf16)[0]
        _ = CTFontGetGlyphsForCharacters(face, &characters, &glyphs, 1)
        var advance = CGSize.zero
        _ = CTFontGetAdvancesForGlyphs(face, .horizontal, &glyphs, &advance, 1)
        // A monospaced face reports the same advance for every glyph. Round it
        // to a whole device pixel so cell edges land on the backing grid; the
        // glyph can overhang by up to half a pixel, which is invisible. The
        // floor keeps an unexpected fallback from producing zero cells.
        self.cellWidth = max(1 / scale, (advance.width * scale).rounded() / scale)
        self.ascent = CTFontGetAscent(face)
        self.descent = CTFontGetDescent(face)
        // A tall leading spreads rows apart; cap it so line spacing stays
        // close to the face. The height rounds up to a device pixel so rows
        // share an edge and a descender is never clipped.
        self.leading = min(CTFontGetLeading(face), TerminalFont.maximumLeading)
        let line = ascent + descent + leading
        self.cellHeight = max(1 / scale, (line * scale).rounded(.up) / scale)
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
