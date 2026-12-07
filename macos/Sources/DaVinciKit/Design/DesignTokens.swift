import AppKit

/// The only source of UI constants. See `docs/design.md` section 2.
/// A missing value is added here and in the contract in the same change.
public enum DesignTokens {
    // MARK: Surfaces

    /// One neutral ramp with no hue shift, so window, gutter, pane and
    /// overlay read as steps of the same material.
    public enum Surface {
        /// The window edge and the gap between panes.
        public static let frame = dynamic("frame", dark: 0x131313, light: 0xE9E7E3)
        /// The focused pane. The terminal paints its own paper on the same
        /// step of the ramp.
        public static let pane = dynamic("pane", dark: 0x202020, light: 0xF7F6F3)
        public static let paneDimmed = dynamic("paneDimmed", dark: 0x1A1A1A, light: 0xF2F1EE)
        public static let raised = dynamic("raised", dark: 0x242424, light: 0xFFFFFF)
        public static let recess = dynamic("recess", dark: 0x0C0C0C, light: 0xD6D3CE)
        public static let highlight = dynamic("highlight", dark: 0x2C2C2C, light: 0xFFFFFF)
        public static let overlay = dynamic("overlay", dark: 0x1C1C1C, light: 0xFBFBF9)
    }

    // MARK: Text colour

    public enum Text {
        public static var primary: NSColor { .labelColor }
        public static var secondary: NSColor { .secondaryLabelColor }
        public static var tertiary: NSColor { .tertiaryLabelColor }
        public static var disabled: NSColor { .disabledControlTextColor }
    }

    // MARK: Type

    /// Text styles track the system so Dynamic Type and future SDK metrics
    /// apply. Two contract styles have no exact macOS style: `headline` is
    /// semibold, not the system's bold, and `caption1` is 11 pt, which macOS
    /// names `subheadline`.
    public enum Font {
        public static var title1: NSFont { NSFont.preferredFont(forTextStyle: .title1) }
        public static var title3: NSFont { NSFont.preferredFont(forTextStyle: .title3) }
        public static var headline: NSFont { weighted(NSFont.preferredFont(forTextStyle: .body), .semibold) }
        /// A pane header's program name: body size, medium weight.
        public static var paneTitle: NSFont { weighted(NSFont.preferredFont(forTextStyle: .body), .medium) }
        public static var body: NSFont { NSFont.preferredFont(forTextStyle: .body) }
        public static var callout: NSFont { NSFont.preferredFont(forTextStyle: .callout) }
        public static var caption1: NSFont { NSFont.preferredFont(forTextStyle: .subheadline) }
        /// The terminal and key glyphs are the only fixed-size text.
        public static let monoSize: CGFloat = 12
        public static var mono: NSFont { NSFont.monospacedSystemFont(ofSize: monoSize, weight: .regular) }

        private static func weighted(_ font: NSFont, _ weight: NSFont.Weight) -> NSFont {
            let descriptor = font.fontDescriptor.addingAttributes([
                .traits: [NSFontDescriptor.TraitKey.weight: weight],
            ])
            return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
        }
    }

    // MARK: Spacing

    public enum Space {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 6
        public static let m: CGFloat = 8
        public static let l: CGFloat = 12
        public static let xl: CGFloat = 16
        public static let xxl: CGFloat = 20
        public static let xxxl: CGFloat = 24
        public static let huge: CGFloat = 32

        public static let gap: CGFloat = m
        /// Inset from the window edge to the first pane card.
        public static let paneInset: CGFloat = m
        /// Space between two pane cards.
        public static let paneGap: CGFloat = 9
        public static let panePadding: CGFloat = 10
        /// Space between the pane header and its terminal grid.
        public static let paneContentGap: CGFloat = s

        // Pane header metrics, all measured from the pane's leading edge.
        public static let paneHeaderIcon: CGFloat = 18
        public static let paneHeaderTitle: CGFloat = 30
        public static let paneHeaderTextGap: CGFloat = s
        /// Controls are 24 pt boxes, so zero space puts their centres 24 pt
        /// apart.
        public static let paneControlSpacing: CGFloat = 0
        /// The last control's centre is this far from the trailing edge.
        public static let paneControlTrailing: CGFloat = 18
    }

    // MARK: Radii

    public enum Radius {
        public static let control: CGFloat = 6
        /// A Settings sidebar icon tile.
        public static let settingsTile: CGFloat = 5
        public static let window: CGFloat = 16
        /// Pane corner, concentric with the window at the measured inset.
        public static let pane: CGFloat = 10
        public static let panel: CGFloat = 14
        /// Pills only.
        public static func capsule(height: CGFloat) -> CGFloat { height / 2 }
    }

    // MARK: Heights

    /// The titlebar has no token: `.fullSizeContentView` and a transparent
    /// title bar put the workspace at the window's top edge.
    public enum Height {
        /// The control box; the glyph inside is `Icon.paneControl`.
        public static let paneControl: CGFloat = 24
        public static let paneHeader: CGFloat = 35
        public static let row: CGFloat = 28
        public static let paletteRow: CGFloat = 28
        public static let toast: CGFloat = 32
        /// Header, the content gap, one text row and the padding must fit.
        public static let paneMinimum: CGFloat = 80
    }

    // MARK: Lines and alpha

    public enum Line {
        /// Pane edge in `Surface.recess`.
        public static let paneEdge: CGFloat = 0.5
        /// Inner pane highlight in `Surface.highlight`.
        public static let paneHighlight: CGFloat = 1
        /// Divider capsule under the pointer.
        public static let dividerHover: CGFloat = 3
        /// Divider hit area across the split.
        public static let dividerHitArea: CGFloat = Space.paneGap
        /// Inner rim of a floating panel such as the command palette.
        public static let panelRim: CGFloat = 1
    }

    // MARK: Icons

    public enum Icon {
        /// Monochrome sidebar symbol in Settings.
        public static let sidebar: CGFloat = 16
        /// The coloured tile behind a Settings sidebar symbol, and the symbol.
        public static let settingsTile: CGFloat = 20
        public static let settingsGlyph: CGFloat = 11
        /// The app icon in the Settings version row.
        public static let appIcon: CGFloat = 40
        /// Symbol above an empty-state title.
        public static let emptyState: CGFloat = 28
        /// Program mark in a pane header.
        public static let paneHeader: CGFloat = 14
        /// Glyph inside a pane header control.
        public static let paneControl: CGFloat = 14
    }

    // MARK: Command palette

    public enum Palette {
        public static let width: CGFloat = 560
        public static let height: CGFloat = 360
        /// Gap between the bottom of the key window's titlebar and the panel.
        public static let topOffset: CGFloat = 60
    }

    public enum Alpha {
        /// Unfocused pane veil: black in dark, white in light.
        public static let veilDark: CGFloat = 0.06
        public static let veilLight: CGFloat = 0.02
    }

    // MARK: Motion

    public struct Motion: Sendable {
        public let duration: TimeInterval
        public let timing: CAMediaTimingFunctionName

        public var timingFunction: CAMediaTimingFunction { CAMediaTimingFunction(name: timing) }

        public static let hover = Motion(duration: 0.12, timing: .easeOut)
        public static let overlay = Motion(duration: 0.20, timing: .easeInEaseOut)
        public static let structural = Motion(duration: 0.24, timing: .easeInEaseOut)

        /// Zero when Reduce Motion is on, so callers never branch.
        @MainActor public var effectiveDuration: TimeInterval {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
        }
    }

    // MARK: Helpers

    /// Draws the panel rim. Resolves the dynamic colour in the layer's own
    /// appearance, so call it again when the appearance changes.
    @MainActor
    public static func applyPanelRim(to view: NSView) {
        view.wantsLayer = true
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        view.layer?.borderWidth = Line.panelRim
    }

    private static func dynamic(_ name: String, dark: UInt32, light: UInt32) -> NSColor {
        NSColor(name: NSColor.Name("davinci.\(name)")) { appearance in
            rgb(appearance.isDarkVariant ? dark : light)
        }
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension NSAppearance {
    /// True for every dark variant, including high-contrast and vibrant dark.
    public var isDarkVariant: Bool {
        bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            .map { $0 == .darkAqua || $0 == .accessibilityHighContrastDarkAqua } ?? false
    }
}
