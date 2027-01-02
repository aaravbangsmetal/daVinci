import AppKit
import CoreGraphics
import CoreText
import Foundation

extension TerminalFont {
    /// The app's default face size. Menlo at 12 pt is the native macOS body
    /// size with a 7 pt advance and a 14 pt cell at 1x.
    public static let defaultSize: CGFloat = 12
    /// The app's default family. A family the user configured always wins;
    /// Menlo ships a real Bold face, so bold text is never synthesized.
    public static let defaultFamily = "Menlo"
    /// The menu label of the system monospaced face, the empty family. A
    /// configured family that is not installed also falls back to it.
    public static let systemFamilyName = "SF Mono"

    /// The system monospaced face at a terminal size. The size is the user's
    /// terminal setting, not a chrome text style.
    static func systemMonospaced(size: CGFloat) -> CTFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
    }
}

/// The weight the terminal face draws at, on the 1–1000 scale fonts publish
/// (OS/2 `usWeightClass`, the OpenType `wght` axis). `automatic` keeps the
/// chosen face's own weight.
public struct TerminalFontWeight: Hashable, Sendable {
    public let value: Int?

    public static let automatic = TerminalFontWeight(value: nil)

    public init(_ value: Int) {
        self.value = min(1000, max(1, value))
    }

    private init(value: Int?) {
        self.value = value
    }

    /// The names older settings files used, read so they keep their meaning.
    /// They are never written.
    public init?(legacyName: String) {
        switch legacyName {
        case "light": self.init(300)
        case "regular": self.init(400)
        case "medium": self.init(500)
        default: return nil
        }
    }
}

/// The cursor shapes the user can choose. A program's own DECSCUSR request is
/// drawn unless Force style is on; mirrors only draw, never reply.
public enum TerminalCursorStyle: String, CaseIterable, Codable, Sendable {
    case block
    case bar
    case underline

    public var title: String {
        switch self {
        case .block: "Block"
        case .bar: "Bar"
        case .underline: "Underline"
        }
    }

    public var shape: CursorShape {
        switch self {
        case .block: .block
        case .bar: .bar
        case .underline: .underline
        }
    }
}

/// How fast the focused cursor blinks. The pre-settings boolean still loads:
/// true is Normal and false is Off.
public enum TerminalCursorBlinkSpeed: String, CaseIterable, Codable, Sendable {
    case off
    case slow
    case normal
    case fast

    public var title: String {
        switch self {
        case .off: "Off"
        case .slow: "Slow"
        case .normal: "Normal"
        case .fast: "Fast"
        }
    }

    public var isBlinking: Bool { self != .off }

    /// The on and off periods in seconds. Each speed uses one period for both
    /// phases so the cursor never looks asymmetric; the values live here with
    /// the rest of the terminal's drawing tokens.
    public var periods: (on: TimeInterval, off: TimeInterval) {
        switch self {
        case .off: (0, 0)
        case .slow: (TerminalCursorBlinkTiming.slow, TerminalCursorBlinkTiming.slow)
        case .normal: (TerminalCursorBlinkTiming.normal, TerminalCursorBlinkTiming.normal)
        case .fast: (TerminalCursorBlinkTiming.fast, TerminalCursorBlinkTiming.fast)
        }
    }
}

/// The blink periods, in seconds. Normal keeps the system insertion point's
/// familiar half-second pace; Slow and Fast step around it.
public enum TerminalCursorBlinkTiming {
    public static let slow: TimeInterval = 1.0
    public static let normal: TimeInterval = TerminalTheme.cursorBlinkFallback
    public static let fast: TimeInterval = 0.25
}

/// The bounds of `terminal.font.lineHeight`, a percentage adjustment to the
/// face's own line. Zero is the measured line; negative tightens and positive
/// opens the row. The PTY is told the resulting rows.
public enum TerminalLineHeight {
    public static let minimumPercent: CGFloat = -20
    public static let maximumPercent: CGFloat = 100
    public static let defaultPercent: CGFloat = 0

    public static func clamped(_ percent: CGFloat) -> CGFloat {
        guard percent.isFinite else { return defaultPercent }
        return min(maximumPercent, max(minimumPercent, percent))
    }
}

/// The bounds of `terminal.font.thickness`, a percentage of the drawn ink.
/// 100 keeps today's coverage exactly; lower values thin every face's strokes
/// and higher values thicken them. The default is a little lighter.
public enum TerminalFontThickness {
    public static let minimumPercent: CGFloat = 60
    public static let maximumPercent: CGFloat = 140
    public static let neutralPercent: CGFloat = 100
    /// Chosen from the `GlyphWeightChecks` ink histogram: Menlo Regular 12 pt
    /// on the dark paper draws about 14% less ink than 100 while every stem
    /// keeps a solid core.
    public static let defaultPercent: CGFloat = 85

    public static func clamped(_ percent: CGFloat) -> CGFloat {
        guard percent.isFinite else { return defaultPercent }
        return min(maximumPercent, max(minimumPercent, percent))
    }

    /// The coverage curve's bias: zero at 100, negative to thin and positive
    /// to thicken. The shader and the CoreText path share this rule, so a
    /// percentage draws the same weight through both renderers. The measured
    /// mapping makes 60 and 140 land near 60% and 140% of the 100 ink while
    /// keeping the default's 13.5% drop.
    public static func bias(for percent: CGFloat) -> Float {
        let clamped = clamped(percent)
        let delta = (clamped - neutralPercent) / neutralPercent
        return Float(delta * (0.8 + 3.6 * abs(delta)))
    }

    /// Reshape one sampled edge coverage with the bias. The quadratic window
    /// fixes 0 and 1, so holes stay clear and solid stems stay solid while
    /// the antialiased edge moves.
    public static func coverage(_ coverage: Float, bias: Float) -> Float {
        guard bias != 0 else { return coverage }
        return min(1, max(0, coverage + bias * 4 * coverage * (1 - coverage)))
    }
}

/// The two themes daVinci ships. They are original palettes: a warm daylight
/// paper and a cool midnight ink, both checked for readable contrast.
public enum TerminalThemeVariant: String, CaseIterable, Sendable {
    case light
    case dark
}

/// The scheme a program receives from `CSI ? 996 n`. The raw values are the
/// engine's report values, not an arbitrary local enum.
public enum TerminalColorScheme: UInt8, Sendable {
    case dark = 1
    case light = 2

    public init(variant: TerminalThemeVariant) {
        self = variant == .dark ? .dark : .light
    }

    /// Mode 2031 wants an unsolicited `CSI ? 997 ; n n` after a scheme change.
    public var reportBytes: [UInt8] {
        Array("\u{1B}[?997;\(rawValue)n".utf8)
    }
}

/// The one tone scale shared by the chrome and the terminal. The dark
/// appearance keeps a deeper selection and ANSI palette, while the pane paper
/// and the terminal paper are the system paper itself. The scale lives here
/// because the terminal module cannot see the chrome tokens;
/// `DesignTokens.Surface` uses the same paper through `panePaper`.
public enum Tone {
    /// The dark appearance's depth for the terminal's selection and ANSI
    /// palette: a ten percent step toward black. The selection resolves from
    /// the system highlight first and then keeps this step so it stays
    /// visible against the darker paper.
    public static let darkModeScale: CGFloat = 0.9

    /// How far the default text in the light appearance gives up the label
    /// colour's ink, so it reads as a soft near-black rather than a heavy one.
    /// It keeps 7:1 over the glass pane on a black backdrop.
    public static let lightTextSoftening: CGFloat = 0.08

    /// The same step in the dark appearance. The glass pane over a white
    /// backdrop leaves the full label colour only just above 7:1, so any
    /// dimming here would break that floor; it stays 0 until the pane tint
    /// is retuned with it.
    public static let darkTextSoftening: CGFloat = 0

    /// The WCAG AA floor for body text on the terminal paper.
    public static let minimumTextContrast: Double = 4.5

    /// The floor a cursor keeps against the pane paper. A program can ask
    /// for any cursor colour with OSC 12, including white on the light paper;
    /// below this ratio the cursor is nudged toward the readable ink instead
    /// of disappearing.
    public static let minimumCursorContrast: Double = 3.0

    /// The dark appearance's one further step toward black for the pane paper
    /// and the terminal paper. The window base has its own step,
    /// `darkGapBlend`, so the gap stays within three levels of this paper.
    public static let darkSurfaceBlend: CGFloat = 0.50

    /// The dark appearance's step toward black for the gap and window base.
    /// At 47 % the window base lands within two levels of the unfocused paper,
    /// as the owner's reference does; the card edge and focus shade separate
    /// the cards, not the gap tone.
    public static let darkGapBlend: CGFloat = 0.47

    /// The pane paper both the chrome and the terminal use. It is the system
    /// text background in light, and in dark the system under-page background
    /// stepped toward black by `darkSurfaceBlend`, so the terminal and the
    /// card report one paper and a program's colour query matches the viewer's
    /// surface.
    public static var panePaper: NSColor {
        NSColor(name: nil) { appearance in
            var resolved = NSColor.textBackgroundColor
            appearance.performAsCurrentDrawingAppearance {
                guard appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua else {
                    resolved = NSColor.textBackgroundColor
                    return
                }
                let base = NSColor.underPageBackgroundColor
                resolved = base.blended(withFraction: darkSurfaceBlend, of: .black) ?? base
            }
            return resolved
        }
    }

    /// A semantic colour, one scale deeper in the dark appearance only. The
    /// result stays dynamic; resolve it inside
    /// `performAsCurrentDrawingAppearance`.
    public static func darkened(_ color: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = color
            appearance.performAsCurrentDrawingAppearance {
                guard appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua else {
                    return
                }
                resolved = deeper(color)
            }
            return resolved
        }
    }

    /// The concrete one-step-deeper form of a colour already resolved for the
    /// current drawing appearance.
    public static func deeper(_ color: NSColor) -> NSColor {
        color.blended(withFraction: 1 - darkModeScale, of: .black) ?? color
    }

    /// The default text: the label colour with `fraction` less of its ink.
    /// The alpha carries the step, so the glyph still composites over the
    /// live paper and backdrop exactly as the label colour does.
    public static func softenedText(_ label: RGBAColor, fraction: CGFloat) -> RGBAColor {
        RGBAColor(
            red: label.red,
            green: label.green,
            blue: label.blue,
            alpha: label.alpha * (1 - fraction)
        )
    }

    /// One palette entry at the dark scale. The alpha is preserved.
    public static func scaled(_ color: RGBAColor) -> RGBAColor {
        RGBAColor(
            red: color.red * darkModeScale,
            green: color.green * darkModeScale,
            blue: color.blue * darkModeScale,
            alpha: color.alpha
        )
    }

    /// A scaled entry, lifted toward white just enough to keep
    /// `minimumTextContrast` against `background`. The two dimmest ANSI entries
    /// need it once the paper is deeper; the rest stay at the scale.
    public static func keepingTextContrast(
        _ color: RGBAColor,
        against background: RGBAColor,
        minimum: Double = minimumTextContrast
    ) -> RGBAColor {
        guard ThemeContrast.ratio(color, background) < minimum else { return color }
        func lifted(_ fraction: CGFloat) -> RGBAColor {
            RGBAColor(
                red: color.red + (1 - color.red) * fraction,
                green: color.green + (1 - color.green) * fraction,
                blue: color.blue + (1 - color.blue) * fraction,
                alpha: color.alpha
            )
        }
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if ThemeContrast.ratio(lifted(middle), background) >= minimum {
                high = middle
            } else {
                low = middle
            }
        }
        return lifted(high)
    }

    /// A cursor colour lifted or darkened toward the ink that reads on
    /// `background` until it reaches the cursor floor. Colours that already
    /// pass are returned unchanged, so a visible program colour stays exact.
    public static func keepingCursorContrast(
        _ color: RGBAColor,
        against background: RGBAColor
    ) -> RGBAColor {
        guard ThemeContrast.ratio(color, background) < minimumCursorContrast else { return color }
        // White cannot reach 3:1 against some midtones. Choose the endpoint
        // with more contrast before searching for the smallest visible change.
        let luminance = ThemeContrast.relativeLuminance(background)
        let lift = 1.05 / (luminance + 0.05) > (luminance + 0.05) / 0.05
        func adjusted(_ fraction: CGFloat) -> RGBAColor {
            if lift {
                return RGBAColor(
                    red: color.red + (1 - color.red) * fraction,
                    green: color.green + (1 - color.green) * fraction,
                    blue: color.blue + (1 - color.blue) * fraction,
                    alpha: color.alpha
                )
            }
            return RGBAColor(
                red: color.red * (1 - fraction),
                green: color.green * (1 - fraction),
                blue: color.blue * (1 - fraction),
                alpha: color.alpha
            )
        }
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if ThemeContrast.ratio(adjusted(middle), background) >= minimumCursorContrast {
                high = middle
            } else {
                low = middle
            }
        }
        return adjusted(high)
    }

    /// A cheap per-cell nudge for "Improve text contrast". Unlike
    /// `keepingTextContrast`, this runs on every painted cell while the option
    /// is on, so it takes a fixed eight steps toward the ink that reads on the
    /// cell background instead of a binary search. A colour that already
    /// passes is returned unchanged.
    public static func legibleText(
        _ color: RGBAColor,
        against background: RGBAColor,
        minimum: Double = minimumTextContrast
    ) -> RGBAColor {
        guard ThemeContrast.ratio(color, background) < minimum else { return color }
        let lift = ThemeContrast.relativeLuminance(background) < 0.5
        func step(_ value: CGFloat) -> CGFloat {
            lift ? value + (1 - value) * 0.25 : value * 0.75
        }
        var red = color.red
        var green = color.green
        var blue = color.blue
        for _ in 0..<8 {
            red = step(red)
            green = step(green)
            blue = step(blue)
            let next = RGBAColor(red: red, green: green, blue: blue, alpha: color.alpha)
            if ThemeContrast.ratio(next, background) >= minimum { return next }
        }
        return RGBAColor(red: red, green: green, blue: blue, alpha: color.alpha)
    }
}

/// The two system highlight fills for one appearance. The active fill is the
/// key window's selected-text background and the inactive one is the
/// unemphasised copy a non-key window uses.
public struct TerminalSelectionColors: Equatable, Sendable {
    public var active: RGBAColor
    public var inactive: RGBAColor

    public init(active: RGBAColor, inactive: RGBAColor) {
        self.active = active
        self.inactive = inactive
    }
}

/// Light and dark palettes. Surface, text, cursor and selection resolve from
/// system colours so the grid blends with the pane material and follows the
/// accent colour and Increase Contrast. ANSI entries have no system equivalent
/// that stays readable on both surfaces, so they are original values checked
/// for contrast by the theme tests. The dark palette takes the one `Tone` step
/// on its selection and ANSI entries; the background is the system pane paper
/// and the light ANSI palette does not move. The default text takes the
/// appearance's `Tone` softening step.
public enum TerminalTheme {
    public static var daylight: TerminalPalette { palette(for: .light) }
    public static var midnight: TerminalPalette { palette(for: .dark) }

    /// The system highlight colours for an appearance. In dark the existing
    /// `Tone` scale applies so the selection stays visible against the deeper
    /// paper. Returns nil when the system cannot resolve a colour, which lets
    /// a theme's stored selection remain as the fallback.
    public static func systemSelection(for variant: TerminalThemeVariant) -> TerminalSelectionColors? {
        guard let active = resolvedSystemColor(.selectedTextBackgroundColor, variant: variant),
              let inactive = resolvedSystemColor(.unemphasizedSelectedTextBackgroundColor, variant: variant)
        else { return nil }
        let dark = variant == .dark
        return TerminalSelectionColors(
            active: dark ? Tone.scaled(active) : active,
            inactive: dark ? Tone.scaled(inactive) : inactive
        )
    }

    /// A selection fill as it is painted over the terminal paper. A
    /// translucent system highlight composites over the paper.
    public static func selectionFill(_ selection: RGBAColor, over background: RGBAColor) -> RGBAColor {
        let alpha = min(max(selection.alpha, 0), 1)
        return RGBAColor(
            red: selection.red * alpha + background.red * (1 - alpha),
            green: selection.green * alpha + background.green * (1 - alpha),
            blue: selection.blue * alpha + background.blue * (1 - alpha),
            alpha: 1
        )
    }

    /// Replaces a palette's selection fills with the system highlight and
    /// keeps the theme's foreground at the AA floor against them. A theme's
    /// stored selection is only a fallback for when the system cannot resolve
    /// its highlight.
    public static func applyingSystemSelection(
        to palette: TerminalPalette,
        variant: TerminalThemeVariant
    ) -> TerminalPalette {
        guard let system = systemSelection(for: variant) else { return palette }
        var updated = palette
        updated.selection = system.active
        updated.selectionInactive = system.inactive
        let activeFill = selectionFill(system.active, over: palette.background)
        let inactiveFill = selectionFill(system.inactive, over: palette.background)
        let activeRatio = ThemeContrast.ratio(palette.foreground, activeFill)
        let inactiveRatio = ThemeContrast.ratio(palette.foreground, inactiveFill)
        if min(activeRatio, inactiveRatio) < Tone.minimumTextContrast {
            let fill = activeRatio <= inactiveRatio ? activeFill : inactiveFill
            updated.foreground = Tone.keepingTextContrast(palette.foreground, against: fill)
        }
        return updated
    }

    private static func resolvedSystemColor(
        _ color: NSColor,
        variant: TerminalThemeVariant
    ) -> RGBAColor? {
        let appearance = NSAppearance(named: variant == .dark ? .darkAqua : .aqua)
        var resolved: RGBAColor?
        let draw = {
            guard let srgb = color.usingColorSpace(.sRGB) else { return }
            resolved = RGBAColor(
                red: srgb.redComponent,
                green: srgb.greenComponent,
                blue: srgb.blueComponent,
                alpha: srgb.alphaComponent
            )
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
        return resolved
    }

    public static func palette(for variant: TerminalThemeVariant) -> TerminalPalette {
        let appearance = NSAppearance(named: variant == .dark ? .darkAqua : .aqua)
        func resolve(_ color: NSColor) -> RGBAColor {
            var resolved = RGBAColor(gray: 0)
            let draw = {
                let srgb = color.usingColorSpace(.sRGB) ?? color
                resolved = RGBAColor(
                    red: srgb.redComponent,
                    green: srgb.greenComponent,
                    blue: srgb.blueComponent,
                    alpha: srgb.alphaComponent
                )
            }
            if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
            return resolved
        }
        let dark = variant == .dark
        let background = resolve(Tone.panePaper)
        let cursor = resolve(.controlAccentColor)
        // Whichever system text colour reads best on the accent block.
        let inks = [resolve(.textColor), resolve(.textBackgroundColor)]
        let cursorText = inks.max {
            ThemeContrast.ratio($0, cursor) < ThemeContrast.ratio($1, cursor)
        } ?? inks[0]
        let ansi = dark
            ? midnightANSI.map {
                Tone.keepingTextContrast(Tone.scaled($0), against: background)
            }
            : daylightANSI
        let selection = dark
            ? Tone.scaled(resolve(.selectedTextBackgroundColor))
            : resolve(.selectedTextBackgroundColor)
        let selectionInactive = dark
            ? Tone.scaled(resolve(.unemphasizedSelectedTextBackgroundColor))
            : resolve(.unemphasizedSelectedTextBackgroundColor)
        let palette = TerminalPalette(
            // Increase Contrast keeps the full label colour.
            foreground: Tone.softenedText(
                resolve(.labelColor),
                fraction: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                    ? 0
                    : (dark ? Tone.darkTextSoftening : Tone.lightTextSoftening)
            ),
            background: background,
            cursor: cursor,
            cursorText: cursorText,
            selection: selection,
            selectionInactive: selectionInactive,
            ansi: ansi
        )
        return applyingSystemSelection(to: palette, variant: variant)
    }

    /// Used when the system does not report an insertion-point period.
    public static let cursorBlinkFallback: TimeInterval = 0.5

    private static let hoverPreviewFaceSize: CGFloat =
        NSFont.preferredFont(forTextStyle: .caption1).pointSize

    /// The hover preview sits inside the grid, so it uses the caption text
    /// style rather than a terminal size of its own.
    public static var hoverPreviewFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: hoverPreviewFaceSize, weight: .regular)
    }

    /// A semantic panel background; a real `NSVisualEffectView` cannot be
    /// composited inside the grid's bitmap. It takes the same dark tone step
    /// as the window material behind the panes.
    public static var hoverPreviewBackground: NSColor {
        Tone.darkened(.windowBackgroundColor)
    }

    public static let hoverPreviewInset: CGFloat = 6
    public static let hoverPreviewCornerRadius: CGFloat = 4

    private static let daylightANSI: [RGBAColor] = [
        RGBAColor(red: 0x20 / 255, green: 0x26 / 255, blue: 0x2E / 255),
        RGBAColor(red: 0xB3 / 255, green: 0x25 / 255, blue: 0x2F / 255),
        RGBAColor(red: 0x2F / 255, green: 0x6E / 255, blue: 0x2E / 255),
        RGBAColor(red: 0x87 / 255, green: 0x5C / 255, blue: 0x00 / 255),
        RGBAColor(red: 0x1F / 255, green: 0x5A / 255, blue: 0xA8 / 255),
        RGBAColor(red: 0x7B / 255, green: 0x2F / 255, blue: 0x8F / 255),
        RGBAColor(red: 0x0B / 255, green: 0x6B / 255, blue: 0x73 / 255),
        RGBAColor(red: 0x5B / 255, green: 0x64 / 255, blue: 0x6E / 255),
        RGBAColor(red: 0x61 / 255, green: 0x6A / 255, blue: 0x74 / 255),
        RGBAColor(red: 0xC7 / 255, green: 0x30 / 255, blue: 0x3B / 255),
        RGBAColor(red: 0x34 / 255, green: 0x77 / 255, blue: 0x34 / 255),
        RGBAColor(red: 0x94 / 255, green: 0x64 / 255, blue: 0x00 / 255),
        RGBAColor(red: 0x2E / 255, green: 0x70 / 255, blue: 0xC4 / 255),
        RGBAColor(red: 0x96 / 255, green: 0x43 / 255, blue: 0xAA / 255),
        RGBAColor(red: 0x0F / 255, green: 0x73 / 255, blue: 0x78 / 255),
        RGBAColor(red: 0x45 / 255, green: 0x4E / 255, blue: 0x58 / 255),
    ]

    private static let midnightANSI: [RGBAColor] = [
        RGBAColor(red: 0x8A / 255, green: 0x96 / 255, blue: 0xA3 / 255),
        RGBAColor(red: 0xF0 / 255, green: 0x7A / 255, blue: 0x82 / 255),
        RGBAColor(red: 0x8F / 255, green: 0xD1 / 255, blue: 0x7A / 255),
        RGBAColor(red: 0xE9 / 255, green: 0xC4 / 255, blue: 0x6A / 255),
        RGBAColor(red: 0x7A / 255, green: 0xB8 / 255, blue: 0xFF / 255),
        RGBAColor(red: 0xC9 / 255, green: 0x9B / 255, blue: 0xF0 / 255),
        RGBAColor(red: 0x6F / 255, green: 0xD4 / 255, blue: 0xD4 / 255),
        RGBAColor(red: 0xD5 / 255, green: 0xDA / 255, blue: 0xE0 / 255),
        RGBAColor(red: 0x7C / 255, green: 0x89 / 255, blue: 0x96 / 255),
        RGBAColor(red: 0xFF / 255, green: 0x9A / 255, blue: 0xA0 / 255),
        RGBAColor(red: 0xA8 / 255, green: 0xE6 / 255, blue: 0x92 / 255),
        RGBAColor(red: 0xF5 / 255, green: 0xD8 / 255, blue: 0x8A / 255),
        RGBAColor(red: 0x9A / 255, green: 0xCC / 255, blue: 0xFF / 255),
        RGBAColor(red: 0xDD / 255, green: 0xB8 / 255, blue: 0xFF / 255),
        RGBAColor(red: 0x8F / 255, green: 0xE8 / 255, blue: 0xE8 / 255),
        RGBAColor(red: 0xFF / 255, green: 0xFF / 255, blue: 0xFF / 255),
    ]
}

/// WCAG 2.1 contrast, used to keep a palette from shipping unreadable pairs.
public enum ThemeContrast {
    public static func relativeLuminance(_ color: RGBAColor) -> Double {
        func channel(_ value: CGFloat) -> Double {
            let clamped = Double(min(max(value, 0), 1))
            return clamped <= 0.04045
                ? clamped / 12.92
                : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(color.red)
            + 0.7152 * channel(color.green)
            + 0.0722 * channel(color.blue)
    }

    public static func ratio(_ first: RGBAColor, _ second: RGBAColor) -> Double {
        let a = relativeLuminance(first)
        let b = relativeLuminance(second)
        let lighter = max(a, b)
        let darker = min(a, b)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// Holds the active palette and emits one change per actual scheme change.
/// The system appearance observer calls `set`; a duplicate appearance
/// notification cannot redraw or notify the child twice.
@MainActor
public final class TerminalThemeController {
    public private(set) var variant: TerminalThemeVariant
    public private(set) var palette: TerminalPalette
    public private(set) var scheme: TerminalColorScheme
    public var onChange: ((TerminalPalette, TerminalColorScheme) -> Void)?

    public init(variant: TerminalThemeVariant = .dark) {
        self.variant = variant
        self.palette = TerminalTheme.palette(for: variant)
        self.scheme = TerminalColorScheme(variant: variant)
    }

    /// Returns true when the scheme changed. Color-only palettes are not
    /// part of the public change signal because programs only observe the
    /// scheme.
    @discardableResult
    public func set(variant: TerminalThemeVariant) -> Bool {
        guard variant != self.variant else { return false }
        self.variant = variant
        palette = TerminalTheme.palette(for: variant)
        scheme = TerminalColorScheme(variant: variant)
        onChange?(palette, scheme)
        return true
    }
}
