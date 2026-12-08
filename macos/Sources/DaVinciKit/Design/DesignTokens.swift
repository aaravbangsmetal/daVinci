import AppKit

/// The only source of UI constants. See `docs/design.md` section 2.
/// A missing value is added here and in the contract in the same change.
///
/// Chrome surfaces are semantic system colours. They follow light and dark,
/// Increase Contrast, the accent and key-window state without a token per
/// appearance; only genuinely app-specific metrics live here as numbers.
public enum DesignTokens {
    // MARK: Surfaces

    /// Semantic system surfaces. The window, pane edges and overlays take
    /// their tone from AppKit, so a theme switch is one appearance change.
    public enum Surface {
        /// The window behind the pane cards and the gap between them.
        public static var window: NSColor { .windowBackgroundColor }
        /// A pane card when its program has not supplied a paper colour.
        public static var pane: NSColor { .textBackgroundColor }
        /// Panels and popovers.
        public static var overlay: NSColor { .windowBackgroundColor }
        /// The pane paper over the window material when Translucent panes is
        /// on. Glyphs stay fully opaque.
        public static let translucentPaneAlpha: CGFloat = 0.82
    }

    /// Glass is the functional layer. Below macOS 26 the same surfaces use
    /// this semantic material; neither path draws an edge of its own.
    public enum Glass {
        public static var fallbackMaterial: NSVisualEffectView.Material { .popover }
    }

    /// The system fills for pointer states. They differ from the pane paper in
    /// both appearances, so hover and press stay visible where
    /// `controlBackgroundColor` matched the base.
    public enum Fill {
        public static var hover: NSColor { .quaternarySystemFill }
        public static var pressed: NSColor { .tertiarySystemFill }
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
        /// The terminal and key glyphs are the only fixed-size text. It
        /// matches the terminal's default face size.
        public static let monoSize: CGFloat = 13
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
        /// Space between two pane cards. It equals the inset and the split
        /// divider, so the window's rhythm is one value.
        public static let paneGap: CGFloat = paneInset
        public static let panePadding: CGFloat = 10
        /// Space between the pane header and its terminal grid.
        public static let paneContentGap: CGFloat = s
        /// Gap between the zoom button's trailing edge and the first pane
        /// header's content. Equal to the header padding, so the header reads
        /// as one row with the window buttons.
        public static let afterWindowButtons: CGFloat = panePadding
    }

    // MARK: Radii

    public enum Radius {
        public static let control: CGFloat = 6
        /// A Settings sidebar icon tile.
        public static let settingsTile: CGFloat = 5
        public static let window: CGFloat = 16
        /// Pane corner, concentric with the window at the pane inset.
        public static let pane: CGFloat = 10
        /// A floating overlay: find bar, toast, failure and status.
        public static let overlay: CGFloat = 12
        /// The command palette.
        public static let palette: CGFloat = 14
        /// Pills only.
        public static func capsule(height: CGFloat) -> CGFloat { height / 2 }
    }

    // MARK: Heights

    /// The title bar keeps AppKit's own height; the first header follows the
    /// buttons' measured line, so there is no title-bar height token.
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

    // MARK: Sizes

    /// Fixed sizes that are neither a height nor a spacing.
    public enum Size {
        /// The Settings window's content size, in points.
        public static let settingsWindow = NSSize(width: 720, height: 520)
    }

    // MARK: Lines and alpha

    public enum Line {
        /// Pane hairline in `separatorColor`, drawn only with Increase Contrast.
        public static let paneEdge: CGFloat = 0.5
    }

    // MARK: Focus

    public enum Focus {
        /// How far an unfocused pane's veil dims its content.
        public static let inactiveDim: CGFloat = 0.2
        /// A dimming layer for an unfocused pane. It is black in dark
        /// appearances and white in light ones, so text contrast falls in both.
        /// Resolve it inside `performAsCurrentDrawingAppearance`.
        public static var veil: NSColor {
            NSColor(name: nil) { appearance in
                let match = appearance.bestMatch(from: [.darkAqua, .aqua])
                return match == .darkAqua ? .black : .white
            }
        }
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

    // MARK: Motion

    public struct Motion: Sendable {
        public let duration: TimeInterval
        public let timing: CAMediaTimingFunctionName

        public var timingFunction: CAMediaTimingFunction { CAMediaTimingFunction(name: timing) }

        public static let hover = Motion(duration: 0.12, timing: .easeOut)
        public static let overlay = Motion(duration: 0.20, timing: .easeInEaseOut)
        /// Structural changes such as a split appearing or closing.
        public static let structural = Motion(duration: 0.20, timing: .easeInEaseOut)
        /// Focus moving between panes.
        public static let focus = Motion(duration: 0.15, timing: .easeInEaseOut)

        /// Zero when Reduce Motion is on, so callers never branch.
        @MainActor public var effectiveDuration: TimeInterval {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
        }
    }

    // MARK: Helpers

    /// One hairline around a pane card, in the system separator colour. It
    /// never re-alphas the dynamic colour, so Increase Contrast still works.
    /// Resolve it again when the appearance changes. Pass false at rest: the
    /// card has no edge until Increase Contrast asks for one.
    @MainActor
    public static func applyPaneEdge(to view: NSView, showsEdge: Bool = true) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        guard showsEdge else {
            layer.borderWidth = 0
            return
        }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.borderColor = NSColor.separatorColor.cgColor
        }
        layer.borderWidth = Line.paneEdge
    }
}
