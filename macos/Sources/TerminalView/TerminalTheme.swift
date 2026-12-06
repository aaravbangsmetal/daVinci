import AppKit
import CoreGraphics
import CoreText
import Foundation

extension TerminalFont {
    /// Matches the app's `mono` design token: SF Mono 12.
    public static let defaultSize: CGFloat = 12
    /// The settings value that also selects the system face.
    public static let systemFamilyName = "SF Mono"
    static let maximumLeading: CGFloat = 1

    static func system(size: CGFloat, bold: Bool, italic: Bool) -> CTFont {
        let base = NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        guard italic else { return base as CTFont }
        let traits = CTFontSymbolicTraits.traitItalic
        return CTFontCreateCopyWithSymbolicTraits(base as CTFont, size, nil, traits, traits) ?? (base as CTFont)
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

/// Original light and dark palettes. The backgrounds equal the app's `pane`
/// surface token so the grid and the pane chrome read as one surface.
public enum TerminalTheme {
    public static let daylight = TerminalPalette(
        foreground: RGBAColor(red: 0x1F / 255, green: 0x25 / 255, blue: 0x2C / 255),
        background: RGBAColor(red: 0xF7 / 255, green: 0xF6 / 255, blue: 0xF3 / 255),
        cursor: RGBAColor(red: 0x0F / 255, green: 0x73 / 255, blue: 0x78 / 255),
        cursorText: RGBAColor(red: 0xF7 / 255, green: 0xF6 / 255, blue: 0xF3 / 255),
        ansi: [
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
    )

    public static let midnight = TerminalPalette(
        foreground: RGBAColor(red: 0xE6 / 255, green: 0xE9 / 255, blue: 0xEC / 255),
        background: RGBAColor(red: 0x1D / 255, green: 0x1D / 255, blue: 0x1D / 255),
        cursor: RGBAColor(red: 0x7F / 255, green: 0xD1 / 255, blue: 0xC1 / 255),
        cursorText: RGBAColor(red: 0x1D / 255, green: 0x1D / 255, blue: 0x1D / 255),
        ansi: [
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
    )

    public static func palette(for variant: TerminalThemeVariant) -> TerminalPalette {
        variant == .dark ? midnight : daylight
    }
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
