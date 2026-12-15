import AppKit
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
/// system monospaced face (SF Mono); the app's default is Menlo, and fixtures
/// name a family to stay stable.
public struct TerminalFont: @unchecked Sendable {
    public let regular: CTFont
    public let bold: CTFont
    public let italic: CTFont
    public let boldItalic: CTFont
    public let weight: TerminalFontWeight
    /// The face setting: a PostScript or style name of the family. Empty means
    /// the weight setting, or the family's normal weight, picks the face.
    public let face: String
    /// The family face regular text draws from, as its font describes it.
    public let regularFace: TerminalFontFace?
    /// Every fixed-pitch face of the family this font draws from.
    public let faces: [TerminalFontFace]
    /// `terminal.font.lineHeight`: a percentage of the face's own line added
    /// below and above the glyph. Zero keeps the measured line.
    public let lineHeightPercent: CGFloat
    /// `terminal.font.cellWidth`: a percentage of the face's own advance added
    /// to each cell's width. Zero keeps the measured advance.
    public let cellWidthPercent: CGFloat
    /// `terminal.font.ligatures`: whether CoreText shapes ligatures when the
    /// chosen face provides them.
    public let ligaturesEnabled: Bool
    /// `terminal.font.fallback`: an installed fixed-pitch family consulted
    /// before the automatic fallback scan for clusters missing from the face.
    public let fallbackFamily: String

    public init(
        family: String = "",
        size: CGFloat = TerminalFont.defaultSize,
        weight: TerminalFontWeight = .automatic,
        face: String = "",
        lineHeightPercent: CGFloat = TerminalLineHeight.defaultPercent,
        cellWidthPercent: CGFloat = TerminalCellWidth.defaultPercent,
        ligaturesEnabled: Bool = true,
        fallbackFamily: String = ""
    ) {
        self.weight = weight
        self.face = face
        self.lineHeightPercent = TerminalLineHeight.clamped(lineHeightPercent)
        self.cellWidthPercent = TerminalCellWidth.clamped(cellWidthPercent)
        self.ligaturesEnabled = ligaturesEnabled
        self.fallbackFamily = fallbackFamily
        // Every face comes from the family's own fixed-pitch faces and the
        // weights they publish. A missing or proportional family would spread
        // glyphs across cells sized for its widest letter, so it falls back
        // to the system monospaced family. Glyphs these faces and CoreText's
        // cascade cannot draw are resolved per cluster at draw time.
        let resolved = TerminalFont.resolvedFamily(family)
        let faces = TerminalFontFaces.faces(family: resolved)
        let upright = faces.filter { !$0.italic }
        let italics = faces.filter(\.italic)

        let named = face.isEmpty
            ? nil
            : faces.first { $0.postScriptName == face || $0.styleName == face }
        let requested = weight.value.map(Double.init)
        let regular: (face: TerminalFontFace, weight: Double)?
        if let named {
            regular = (named, requested.flatMap { named.weightAxis?.contains($0) == true ? $0 : nil } ?? named.weight)
        } else if let requested {
            regular = TerminalFont.pick(requested, in: upright)
        } else {
            // A family's default is its normal weight, as CSS defines it.
            regular = TerminalFont.pick(TerminalFontFaces.normalWeight, in: upright)
        }
        self.faces = faces
        self.regularFace = regular?.face
        guard let regular else {
            let fallback = TerminalFont.systemMonospaced(size: size)
            self.regular = fallback
            self.bold = TerminalFont.styled(fallback, .traitBold) ?? fallback
            self.italic = TerminalFont.styled(fallback, .traitItalic) ?? fallback
            self.boldItalic = TerminalFont.styled(self.bold, .traitItalic) ?? self.bold
            return
        }

        let slant = regular.face.italic ? italics : upright
        let regularFont = TerminalFont.font(regular.face, weight: regular.weight, size: size)
        let bolder = TerminalFontFaces.bolder(regular.weight)
        let boldFont = TerminalFont.pick(bolder, in: slant)
            .flatMap { $0.weight > regular.weight ? $0 : nil }
            .map { TerminalFont.font($0.face, weight: $0.weight, size: size) }
            ?? TerminalFont.styled(regularFont, .traitBold)
            ?? regularFont
        let boldWeight = TerminalFontFaces.weight(of: boldFont)
        // Italic text takes the italic face nearest the regular weight; a
        // family without one gets CoreText's own italic of the same face.
        let italicFont = (regular.face.italic ? nil : TerminalFont.pick(regular.weight, in: italics))
            .map { TerminalFont.font($0.face, weight: $0.weight, size: size) }
            ?? TerminalFont.styled(regularFont, .traitItalic)
            ?? regularFont
        let boldItalicFont = (regular.face.italic ? nil : TerminalFont.pick(boldWeight, in: italics))
            .map { TerminalFont.font($0.face, weight: $0.weight, size: size) }
            ?? TerminalFont.styled(boldFont, .traitItalic)
            ?? boldFont
        self.regular = regularFont
        self.bold = boldFont
        self.italic = italicFont
        self.boldItalic = boldItalicFont
    }

    /// The `terminal.font.style` and `terminal.font.weight` that draw this
    /// family at `weight` in the current slant. A face published at that
    /// weight is chosen by name and keeps its own weight; otherwise the
    /// nearest variable face whose axis covers it is drawn at that weight.
    public func setting(choosing weight: Int) -> (face: String, weight: TerminalFontWeight) {
        let italic = regularFace?.italic ?? false
        let slant = faces.filter { $0.italic == italic }
        if let named = slant.first(where: { Int($0.weight.rounded()) == weight }) {
            return (named.postScriptName, .automatic)
        }
        let target = Double(weight)
        let variable = slant
            .filter { $0.weightAxis?.contains(target) == true }
            .min { abs($0.weight - target) < abs($1.weight - target) }
        return ((variable ?? regularFace)?.postScriptName ?? face, TerminalFontWeight(weight))
    }

    /// The weight the regular face draws at, on the 1–1000 scale.
    public var cssWeight: Int {
        TerminalFont.cssWeight(of: regular)
    }

    public static func cssWeight(of font: CTFont) -> Int {
        Int(TerminalFontFaces.weight(of: font).rounded())
    }

    /// The installed family a setting names: a family name, or the PostScript
    /// name of one of its faces. Empty when it names nothing fixed-pitch, so
    /// the system monospaced family is used.
    static func resolvedFamily(_ family: String) -> String {
        guard !family.isEmpty else { return "" }
        if !TerminalFontFaces.faces(family: family).isEmpty { return family }
        let named = CTFontCreateWithName(family as CFString, defaultSize, nil)
        guard (CTFontCopyPostScriptName(named) as String).caseInsensitiveCompare(family) == .orderedSame,
              CTFontGetSymbolicTraits(named).contains(.traitMonoSpace)
        else { return "" }
        return CTFontCopyFamilyName(named) as String
    }

    /// A face and the weight to draw it at: a named face at that weight, else
    /// a variable face whose axis covers it at exactly that weight, else the
    /// face CSS matching picks at its own weight.
    private static func pick(
        _ weight: Double,
        in faces: [TerminalFontFace]
    ) -> (face: TerminalFontFace, weight: Double)? {
        // A face the font names at that weight, to the unit the setting holds.
        if let named = faces.first(where: { abs($0.weight - weight) < 0.5 }) {
            return (named, named.weight)
        }
        if let variable = faces.first(where: { $0.weightAxis?.contains(weight) == true }) {
            return (variable, weight)
        }
        return TerminalFontFaces.match(weight, in: faces).map { ($0, $0.weight) }
    }

    /// The face at `size`, at `weight` along its axis when it is variable.
    private static func font(_ face: TerminalFontFace, weight: Double, size: CGFloat) -> CTFont {
        let font = CTFontCreateWithName(face.postScriptName as CFString, size, nil)
        guard face.weightAxis != nil, weight != face.weight else { return font }
        let descriptor = CTFontDescriptorCreateCopyWithVariation(
            CTFontCopyFontDescriptor(font),
            NSNumber(value: TerminalFontFaces.weightAxisTag),
            weight
        )
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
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
    /// Backing pixels per point. Baselines and cell edges snap to this grid.
    public var scale: CGFloat

    public init(font: TerminalFont, displayScale: CGFloat = 2) {
        let face = font.regular
        let scale = max(1, displayScale)
        self.scale = scale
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
        let adjustedAdvance = advance.width * (1 + font.cellWidthPercent / 100)
        self.cellWidth = max(1 / scale, (adjustedAdvance * scale).rounded() / scale)
        self.ascent = CTFontGetAscent(face)
        self.descent = CTFontGetDescent(face)
        // Line height is the face's own: ascent + descent + leading, with
        // nothing added. The height rounds to the nearest device pixel, so
        // 12 pt Menlo is a 14 pt cell; the glyph line is centred inside it.
        self.leading = CTFontGetLeading(face)
        let line = ascent + descent + leading
        let adjusted = line * (1 + font.lineHeightPercent / 100)
        self.cellHeight = max(1 / scale, (adjusted * scale).rounded() / scale)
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
    /// the measured cell, then snap to the backing grid: a baseline between
    /// device pixels makes CoreText rasterize every glyph at a fractional
    /// offset, which blurs and fattens the stems.
    public func baselineY(_ row: Int, in bounds: CGRect) -> CGFloat {
        let top = rowMinY(row, in: bounds) + cellHeight
        let line = ascent + descent
        let gap = max(0, cellHeight - line) / 2
        let baseline = top - gap - ascent
        return (baseline * scale).rounded() / scale
    }
}
