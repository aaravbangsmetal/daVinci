import CoreGraphics
import Foundation

/// A device-independent colour with components in 0...1. The renderer plans
/// and tests against this value; only the draw step turns it into a CGColor.
public struct RGBAColor: Equatable, Hashable, Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(gray: CGFloat, alpha: CGFloat = 1) {
        self.init(red: gray, green: gray, blue: gray, alpha: alpha)
    }

    public var cgColor: CGColor { cgColor(in: nil) }

    /// The same components in a chosen colour space. `nil` is sRGB, the
    /// renderer's default; `terminal.colors.displayP3` passes Display P3 so
    /// theme and program values are interpreted, not converted, in the wider
    /// space.
    public func cgColor(in colorSpace: CGColorSpace?) -> CGColor {
        CGColor(
            colorSpace: colorSpace
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB(),
            components: [red, green, blue, alpha]
        ) ?? CGColor(gray: red, alpha: alpha)
    }

    public func dimmed(_ factor: CGFloat) -> RGBAColor {
        RGBAColor(
            red: red * factor,
            green: green * factor,
            blue: blue * factor,
            alpha: alpha
        )
    }
}

/// How indexed 256-colour entries (16...255) are resolved. `standard` uses
/// the conventional xterm 6×6×6 cube and grayscale ramp; `theme` harmonizes the
/// cube and grayscale ramp with the active theme's paper, ink and ANSI hues.
public enum ExtendedPaletteMode: String, CaseIterable, Codable, Sendable {
    case standard
    case theme

    public var settingsTitle: String {
        switch self {
        case .standard: "Standard"
        case .theme: "Theme"
        }
    }
}

/// The view's declared colours. The daemon's terminal never sees this; it
/// only reports symbolic defaults, so each client can draw its own theme.
public struct TerminalPalette: Equatable, Sendable {
    public var foreground: RGBAColor
    public var background: RGBAColor
    public var cursor: RGBAColor
    public var cursorText: RGBAColor
    /// Selection fill for a key window, drawn behind the glyphs.
    public var selection: RGBAColor
    /// Selection fill for a window that is not key, drawn behind the glyphs.
    public var selectionInactive: RGBAColor
    public var ansi: [RGBAColor]

    public init(
        foreground: RGBAColor,
        background: RGBAColor,
        cursor: RGBAColor,
        cursorText: RGBAColor,
        selection: RGBAColor? = nil,
        selectionInactive: RGBAColor? = nil,
        ansi: [RGBAColor]
    ) {
        precondition(ansi.count == 16, "the reference palette has 16 ANSI entries")
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.cursorText = cursorText
        self.selection = selection ?? cursor
        self.selectionInactive = selectionInactive ?? self.selection
        self.ansi = ansi
    }

    /// A light background keeps the darker of selection and grid so text
    /// stays dark; a dark one keeps the lighter so text stays light.
    public var selectionBlendsDarker: Bool {
        ThemeContrast.relativeLuminance(background) > 0.5
    }

    /// An original neutral palette used by the reference renderer and its
    /// fixtures. Themes in P13 replace it; this is not a copy of another
    /// terminal's artwork.
    public static let reference = TerminalPalette(
        foreground: RGBAColor(red: 0.843, green: 0.855, blue: 0.878),
        background: RGBAColor(red: 0.063, green: 0.071, blue: 0.086),
        cursor: RGBAColor(red: 0.498, green: 0.831, blue: 0.757),
        cursorText: RGBAColor(red: 0.063, green: 0.071, blue: 0.086),
        ansi: [
            RGBAColor(red: 0.090, green: 0.102, blue: 0.129),
            RGBAColor(red: 0.878, green: 0.424, blue: 0.459),
            RGBAColor(red: 0.596, green: 0.765, blue: 0.475),
            RGBAColor(red: 0.847, green: 0.702, blue: 0.416),
            RGBAColor(red: 0.424, green: 0.714, blue: 1.000),
            RGBAColor(red: 0.780, green: 0.573, blue: 0.918),
            RGBAColor(red: 0.337, green: 0.784, blue: 0.784),
            RGBAColor(red: 0.784, green: 0.800, blue: 0.831),
            RGBAColor(red: 0.357, green: 0.392, blue: 0.447),
            RGBAColor(red: 1.000, green: 0.541, blue: 0.580),
            RGBAColor(red: 0.706, green: 0.878, blue: 0.541),
            RGBAColor(red: 0.941, green: 0.820, blue: 0.541),
            RGBAColor(red: 0.549, green: 0.784, blue: 1.000),
            RGBAColor(red: 0.851, green: 0.667, blue: 1.000),
            RGBAColor(red: 0.525, green: 0.878, blue: 0.878),
            RGBAColor(red: 1.000, green: 1.000, blue: 1.000),
        ]
    )

    public func resolve(
        _ color: TerminalColor,
        frameForeground: TerminalColor,
        frameBackground: TerminalColor,
        extendedPaletteMode: ExtendedPaletteMode = .standard
    ) -> RGBAColor {
        switch color {
        case .defaultForeground:
            if case .defaultForeground = frameForeground { return self.foreground }
            return resolve(
                frameForeground,
                frameForeground: frameForeground,
                frameBackground: frameBackground,
                extendedPaletteMode: extendedPaletteMode
            )
        case .defaultBackground:
            if case .defaultBackground = frameBackground { return self.background }
            return resolve(
                frameBackground,
                frameForeground: frameForeground,
                frameBackground: frameBackground,
                extendedPaletteMode: extendedPaletteMode
            )
        case .indexed(let index):
            return extendedColor(index, mode: extendedPaletteMode)
        case .rgb(let red, let green, let blue):
            return RGBAColor(
                red: CGFloat(red) / 255,
                green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255
            )
        }
    }

    /// 256-colour indexing. Indices 0...15 come from the palette; 16...255
    /// either use the conventional cube and grey ramp (`standard`) or
    /// interpolate across the theme's background, ANSI hues and foreground
    /// (`theme`).
    private func extendedColor(_ index: UInt8, mode: ExtendedPaletteMode) -> RGBAColor {
        switch index {
        case 0...15:
            return ansi[Int(index)]
        case 16...231:
            let value = Int(index) - 16
            let steps: [CGFloat] = [0, 0.373, 0.529, 0.686, 0.843, 1]
            let r = steps[(value / 36) % 6]
            let g = steps[(value / 6) % 6]
            let b = steps[value % 6]
            switch mode {
            case .standard:
                return RGBAColor(red: r, green: g, blue: b)
            case .theme:
                return harmonizedCubeColor(r: r, g: g, b: b)
            }
        default:
            switch mode {
            case .standard:
                let level = CGFloat(Int(index) - 232) / 23
                return RGBAColor(gray: 0.05 + level * 0.9)
            case .theme:
                let level = CGFloat(Int(index) - 231) / 25
                return Self.lerp(background, foreground, t: level)
            }
        }
    }

    private func harmonizedCubeColor(r: CGFloat, g: CGFloat, b: CGFloat) -> RGBAColor {
        let x00 = Self.lerp(background, ansi[1], t: r)
        let x10 = Self.lerp(ansi[2], ansi[3], t: r)
        let x01 = Self.lerp(ansi[4], ansi[5], t: r)
        let x11 = Self.lerp(ansi[6], foreground, t: r)
        let y0 = Self.lerp(x00, x10, t: g)
        let y1 = Self.lerp(x01, x11, t: g)
        return Self.lerp(y0, y1, t: b)
    }

    private static func lerp(_ a: RGBAColor, _ b: RGBAColor, t: CGFloat) -> RGBAColor {
        RGBAColor(
            red: a.red + (b.red - a.red) * t,
            green: a.green + (b.green - a.green) * t,
            blue: a.blue + (b.blue - a.blue) * t,
            alpha: a.alpha + (b.alpha - a.alpha) * t
        )
    }
}
