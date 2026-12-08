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

    public var cgColor: CGColor {
        CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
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
        frameBackground: TerminalColor
    ) -> RGBAColor {
        switch color {
        case .defaultForeground:
            if case .defaultForeground = frameForeground { return self.foreground }
            return resolve(
                frameForeground,
                frameForeground: frameForeground,
                frameBackground: frameBackground
            )
        case .defaultBackground:
            if case .defaultBackground = frameBackground { return self.background }
            return resolve(
                frameBackground,
                frameForeground: frameForeground,
                frameBackground: frameBackground
            )
        case .indexed(let index):
            return extendedColor(index)
        case .rgb(let red, let green, let blue):
            return RGBAColor(
                red: CGFloat(red) / 255,
                green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255
            )
        }
    }

    /// Standard 256-colour indexing. Indices 0...15 come from the palette; the
    /// rest use the conventional cube and grey ramp so an application's
    /// explicit palette does not disappear.
    private func extendedColor(_ index: UInt8) -> RGBAColor {
        switch index {
        case 0...15:
            return ansi[Int(index)]
        case 16...231:
            let value = Int(index) - 16
            let steps: [CGFloat] = [0, 0.373, 0.529, 0.686, 0.843, 1]
            return RGBAColor(
                red: steps[(value / 36) % 6],
                green: steps[(value / 6) % 6],
                blue: steps[value % 6]
            )
        default:
            let level = CGFloat(Int(index) - 232) / 23
            return RGBAColor(gray: 0.05 + level * 0.9)
        }
    }
}
