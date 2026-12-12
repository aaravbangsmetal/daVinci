import AppKit
import TerminalView

/// The only source of UI constants. See `docs/design.md` section 2.
/// A missing value is added here and in the contract in the same change.
///
/// Chrome surfaces are semantic system colours. They follow light and dark,
/// Increase Contrast, the accent and key-window state without a token per
/// appearance; only genuinely app-specific metrics live here as numbers.
/// The dark appearance takes one documented step deeper through `Tone`.
public enum DesignTokens {
    // MARK: Surfaces

    /// Semantic system surfaces. The window, pane edges and overlays take
    /// their tone from AppKit, so a theme switch is one appearance change.
    /// The pane paper is the system text background; the window base is the
    /// system's behind-window tone, so the gap reads as its own, lighter
    /// surface in dark and darker one in light.
    public enum Surface {
        /// The window behind the pane cards and the gap between them. In dark
        /// the system's under-page background is the measured tone of the
        /// behind-window material; in light the system window background is
        /// the darker base the cards sit on. Both are semantic colours, so
        /// Increase Contrast and the appearance apply without a fixed value.
        public static var window: NSColor {
            NSColor(name: nil) { appearance in
                var result = NSColor.windowBackgroundColor
                appearance.performAsCurrentDrawingAppearance {
                    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    if dark {
                        result = .underPageBackgroundColor
                    } else if let selected = NSColor(cgColor: NSColor.unemphasizedSelectedContentBackgroundColor.cgColor)?
                        .usingColorSpace(.sRGB),
                        let paper = NSColor(cgColor: NSColor.textBackgroundColor.cgColor)?
                            .usingColorSpace(.sRGB) {
                        // The raw system window background moves by 15 levels
                        // between macOS 26 and 27. The selected-content grey
                        // lifted a little toward the system paper stays in the
                        // measured 228–236 band on both.
                        result = selected.blended(withFraction: windowLightLift, of: paper) ?? selected
                    }
                }
                return result
            }
        }
        /// The share of the system paper mixed into the selected-content grey
        /// for the light gap.
        private static let windowLightLift: CGFloat = 0.22
        /// A pane's paper when it is not focused, and the base of Paper. It is
        /// the system paper itself; the pane takes no dark step deeper than the
        /// system surface, so the terminal paper and the card report one tone.
        public static var pane: NSColor { Tone.panePaper }
        /// The focused pane's paper: the pane paper shaded by `Focus.shade`.
        /// It is darker than the unfocused paper in both appearances, and the
        /// unfocused pane still carries the veil, so focus reads as a quiet
        /// tone step rather than a lifted sheet.
        public static var paneFocused: NSColor { Focus.shadedPaper }
        /// Panels and popovers.
        public static var overlay: NSColor { Tone.darkened(.windowBackgroundColor) }
        /// The pane paper's alpha inside the glass card. The behind-window
        /// material supplies the rim-free surface and the backdrop shift; this
        /// tint keeps the paper and text legible. 0.80 is the measured value
        /// that keeps the default text at 7:1 over the darkest and the
        /// brightest test backdrop; the measurement is in `docs/design.md`.
        public static let paneGlassTint: CGFloat = 0.80
    }

    /// Glass is the functional layer. Below macOS 26 the same surfaces use
    /// these semantic materials; neither path draws an edge of its own.
    public enum Glass {
        /// Floating overlays that sit over the app's content.
        public static var fallbackMaterial: NSVisualEffectView.Material { .popover }
        /// The pane card's one material on every macOS version. It samples the
        /// desktop behind the window like the window base does, so the card
        /// keeps a steady tone and shows the backdrop through its paper. The
        /// system glass is not used for panes: its specular edge appears on the
        /// horizontal sides only, and it dims the paper when the window is not
        /// key.
        public static var paneFallbackMaterial: NSVisualEffectView.Material { .underWindowBackground }
    }

    /// The system fills for pointer states. They differ from the pane paper in
    /// both appearances, so hover and press stay visible where
    /// `controlBackgroundColor` matched the base.
    public enum Fill {
        public static var hover: NSColor { .quaternarySystemFill }
        public static var field: NSColor { .quaternarySystemFill }
        public static var pressed: NSColor { .tertiarySystemFill }
        /// The selected quick-connect row. Quiet grey in both appearances; the
        /// accent fill is never used here.
        public static var selected: NSColor { .tertiarySystemFill }
        /// How far the pane paper moves toward the label colour under one
        /// header control. The card blends its own live paper, so a theme or
        /// tone change needs no new colour here: light goes slightly darker,
        /// dark slightly lighter.
        public static let headerControlHover: CGFloat = 0.025
        /// The pressed header-control step, a little further than hover.
        public static let headerControlPressed: CGFloat = 0.05
        /// Increase Contrast strengthens both steps, so the pointer state
        /// stays visible when the system asks for more contrast.
        public static let headerControlHoverIncreaseContrast: CGFloat = 0.12
        public static let headerControlPressedIncreaseContrast: CGFloat = 0.18
    }

    /// Settings sidebar tints. They are the only decorative chrome colour and
    /// the system category tints adapt to light, dark and Increase Contrast.
    public enum Color {
        /// The selected Settings row. Quiet grey in both appearances; the
        /// blue accent selection is never used here.
        public static var settingsSelection: NSColor { .unemphasizedSelectedContentBackgroundColor }
        public static var settingsTileBlue: NSColor { .systemBlue }
        public static var settingsTilePurple: NSColor { .systemPurple }
        public static var settingsTileGreen: NSColor { .systemGreen }
        public static var settingsTileOrange: NSColor { .systemOrange }
        public static var settingsTileRed: NSColor { .systemRed }
        public static var settingsTileTeal: NSColor { .systemTeal }
        public static var settingsTileIndigo: NSColor { .systemIndigo }
        /// Remote-host status. A dot reports a connection fact, not decoration:
        /// green is connected, orange is working, red needs attention.
        public static var settingsStatusConnected: NSColor { .systemGreen }
        public static var settingsStatusConnecting: NSColor { .systemOrange }
        public static var settingsStatusFailed: NSColor { .systemRed }
    }

    // MARK: Text colour

    public enum Text {
        public static var primary: NSColor { .labelColor }
        public static var secondary: NSColor { .secondaryLabelColor }
        public static var tertiary: NSColor { .tertiaryLabelColor }
        /// The dimmed glyph of a control that is visible but not available,
        /// such as Close on the only pane.
        public static var quaternary: NSColor { .quaternaryLabelColor }
        public static var disabled: NSColor { .disabledControlTextColor }
        /// A link that opens outside the app.
        public static var link: NSColor { .linkColor }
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
        /// A Settings section title outside a card. The same 13 pt semibold
        /// style as `headline`.
        public static var settingsSection: NSFont { headline }
        /// The Settings detail header title: 17 pt semibold, from the system
        /// `title2` style.
        public static var settingsTitle: NSFont {
            weighted(NSFont.preferredFont(forTextStyle: .title2), .semibold)
        }
        /// The About window's app name: larger than the system large title,
        /// at regular weight, as in the standard macOS About layout.
        public static let aboutTitleSize: CGFloat = 36
        public static var aboutTitle: NSFont {
            NSFont.systemFont(ofSize: aboutTitleSize, weight: .regular)
        }
        /// A pane header's program name: body size, medium weight.
        public static var paneTitle: NSFont { weighted(NSFont.preferredFont(forTextStyle: .body), .medium) }
        public static var body: NSFont { NSFont.preferredFont(forTextStyle: .body) }
        public static var callout: NSFont { NSFont.preferredFont(forTextStyle: .callout) }
        public static var caption1: NSFont { NSFont.preferredFont(forTextStyle: .subheadline) }
        /// The find bar's match count: caption size with tabular digits so the
        /// label does not shift as the number changes.
        public static var findCount: NSFont {
            NSFont.monospacedDigitSystemFont(ofSize: caption1.pointSize, weight: .regular)
        }
        /// The terminal and key glyphs are the only fixed-size text. It
        /// matches the terminal's default face size.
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
        /// The one gap between a pane card and the window edge, and between
        /// two cards. Every side of every card and the split divider use it.
        public static let paneGap: CGFloat = s
        /// Inset from the window edge to the first pane card. It is the same
        /// token as `paneGap`, so the four window edges and the dividers keep
        /// one rhythm.
        public static let paneInset: CGFloat = paneGap
        /// Header leading, trailing and bottom inset. It also aligns the
        /// header mark above column 0 of the terminal text.
        public static let panePadding: CGFloat = l
        /// Space between the pane header and its terminal grid.
        public static let paneContentGap: CGFloat = xxs
        /// Minimum gap between the standard window buttons and the top-row
        /// header's content.
        public static let windowButtonClearance: CGFloat = l
        /// Space between the header's kind mark and the title.
        public static let paneTitleMark: CGFloat = s
        /// Space between two pane header controls. The pitch is
        /// `Height.paneControl + headerControls`.
        public static let headerControls: CGFloat = xxs
        /// Space between a pane header's program name and its path.
        public static let titleToPath: CGFloat = s
        /// A Settings card's inner padding.
        public static let settingsCard: CGFloat = xl
    }

    // MARK: Radii

    public enum Radius {
        public static let control: CGFloat = 6
        public static let window: CGFloat = 16
        /// Pane corner, concentric with the window at the pane inset.
        public static let pane: CGFloat = 10
        /// A grouped Settings card. The same radius as a pane.
        public static let settingsCard: CGFloat = pane
        /// A floating overlay: find bar, toast, failure and status.
        public static let overlay: CGFloat = 12
        /// The command palette.
        public static let palette: CGFloat = 14
        /// Pills only.
        public static func capsule(height: CGFloat) -> CGFloat { height / 2 }
    }

    // MARK: Heights

    public enum Height {
        /// The pane header row. All panes share it: the measured window
        /// buttons set the row centre, and the header is twice that centre
        /// until AppKit reports a different frame.
        public static let paneHeader: CGFloat = 40
        /// A pane header control's square box. The four controls plus their
        /// spacing fit the minimum pane width.
        public static let paneControl: CGFloat = 22
        public static let row: CGFloat = 28
        /// A Settings sidebar row.
        public static let settingsRow: CGFloat = 32
        public static let paletteRow: CGFloat = 28
        /// A quick-connect result row: one line of title text. About 8%
        /// taller than a standard row, rounded to whole points.
        public static let quickConnectRow: CGFloat = 30
        /// The quick-connect search field's row. Its fill spans the whole
        /// row; the borderless field's own fitting height is only its text.
        public static let quickConnectField: CGFloat = 32
        public static let toast: CGFloat = 32
        /// A pane's layout slot must keep this height: header, content gap,
        /// padding and about six terminal rows. The width minimum lives in
        /// `Size`, and both clamp a divider.
        public static let paneMinimumHeight: CGFloat = 160
    }

    // MARK: Sizes

    /// Fixed sizes that are neither a height nor a spacing.
    public enum Size {
        /// The Settings window's content size in points.
        public static let settingsWindow = NSSize(width: 900, height: 720)
        /// The smallest Settings window. A saved frame may restore this size.
        public static let settingsWindowMinimum = NSSize(width: 820, height: 600)
        /// The Settings sidebar's fixed width.
        public static let settingsSidebar: CGFloat = 220
        /// A Settings sidebar row's colored symbol tile.
        public static let settingsTile: CGFloat = 20
        /// The Server status row's colored symbol tile.
        public static let settingsStatusTile: CGFloat = 28
        /// The connection dot in a Remote Hosts row.
        public static let settingsStatusDot: CGFloat = 8
        /// A pane's layout slot must keep this width: the four 26 pt header
        /// controls need 136 pt, and about 30 terminal columns stay readable.
        public static let paneMinimumWidth: CGFloat = 280
        /// The default window content size and the smallest it can be dragged.
        public static let windowDefault = NSSize(width: 1440, height: 860)
        public static let windowMinimum = NSSize(width: 640, height: 420)
        /// A one-line text field in a rename sheet.
        public static let dialogFieldWidth: CGFloat = 240
    }

    /// The first-run empty state. Its empty-state recipe is larger than the
    /// generic one because it carries the app icon and one explanation.
    public enum FirstRun {
        public static let icon: CGFloat = 72
        public static let textWidth: CGFloat = 340
        public static let iconToTitle: CGFloat = 14
        public static let detailToButton: CGFloat = 20
        public static let buttonToHint: CGFloat = 10
        public static let centerOffset: CGFloat = 16
        public static let horizontalMargin: CGFloat = 48
    }

    /// Text bounds that are part of the contract rather than a protocol
    /// constant. They count characters after cleaning.
    public enum Limit {
        /// The longest program title a pane header shows.
        public static let paneTitle = 128
    }

    /// Background polling cadences. The program owns its title and progress,
    /// so a pane that reports progress is asked more often than an idle one.
    public enum Poll {
        public static let paneInfoLocal: TimeInterval = 1.5
        public static let paneInfoRemote: TimeInterval = 10
        public static let paneProgress: TimeInterval = 0.5
    }

    // MARK: Lines and alpha

    public enum Line {
        /// Pane hairline in `separatorColor`, drawn only with Increase Contrast.
        public static let paneEdge: CGFloat = 0.5
    }

    // MARK: Focus

    public enum Focus {
        /// How far an unfocused pane's veil dims its content. The veil is the
        /// window base tone, so the step is measured from the rendered paper.
        public static let inactiveDim: CGFloat = 0.2
        /// How far the focused paper moves toward black. The two appearances
        /// have different paper brightness, so one fraction cannot produce the
        /// same rendered step in both; each value is measured against the
        /// design backdrop (4–6 levels in dark, 8–13 in light with the veil).
        /// The blend rounds to whole sRGB levels, so the light fraction is a
        /// little larger than the dark one.
        public static let shadeDark: CGFloat = 0.12
        public static let shadeLight: CGFloat = 0.075
        /// The focused paper: the pane paper shaded toward black. It resolves
        /// inside the appearance so light and dark both keep the measured
        /// step, and Increase Contrast keeps it at least as strong.
        public static var shadedPaper: NSColor {
            NSColor(name: nil) { appearance in
                var result = Surface.pane
                appearance.performAsCurrentDrawingAppearance {
                    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    result = Surface.pane.blended(
                        withFraction: dark ? shadeDark : shadeLight,
                        of: .black
                    ) ?? Surface.pane
                }
                return result
            }
        }
        /// The veil is the window base tone, the same dynamic colour as the
        /// gap. Over the pane paper it makes an unfocused pane slightly
        /// lighter in dark, and greyer in light, so the focused pane reads as
        /// the slightly darker, crisper one.
        public static var veil: NSColor { Surface.window }
    }

    // MARK: Icons

    public enum Icon {
        /// Monochrome sidebar symbol in Settings.
        public static let sidebar: CGFloat = 16
        /// A Settings sidebar row's symbol, inside the 20 pt tile.
        public static let settingsTile: CGFloat = 11
        /// A pane header control's symbol. Small and quiet next to the title.
        public static let paneControl: CGFloat = 11
        /// The foreground program's own icon at the leading edge of the pane
        /// header. It occupies the same one slot as the progress indicator.
        public static let paneProgram: CGFloat = 16
        /// The leading progress indicator: a small native spinner or a small
        /// circular determinate ring.
        public static let paneProgress: CGFloat = 16
        /// The app icon in the Settings version row.
        public static let appIcon: CGFloat = 40
        /// Symbol above an empty-state title.
        public static let emptyState: CGFloat = 28
        /// The warning or spinner at the leading edge of a connection toast.
        /// The warning triangle is about as tall as the title plus half the
        /// detail line.
        public static let toast: CGFloat = 20
        /// A symbol button in the find bar.
        public static let findBarControl: CGFloat = 11
    }

    // MARK: About

    /// The About window's fixed metrics, measured from the standard macOS
    /// About layout at 2x. Its height follows its content.
    public enum About {
        /// The app icon in the left column, vertically centred on the content.
        public static let icon: CGFloat = 136
        /// The window's content width.
        public static let width: CGFloat = 528
        /// The space above the name; the content runs under the transparent
        /// title bar, so this is measured from the window's top edge.
        public static let top: CGFloat = Space.xxl
        /// The leading margin before the icon and the gap between the icon
        /// and the right column.
        public static let leading: CGFloat = Space.huge
        public static let columnGap: CGFloat = Space.huge
        /// The trailing and bottom margins around the button row.
        public static let trailing: CGFloat = Space.xxl
        public static let bottom: CGFloat = Space.xxl
        /// The large gap between the version lines and the paragraph.
        public static let versionToText: CGFloat = 40
        /// The gap between the paragraph and the button row.
        public static let textToButtons: CGFloat = Space.xxxl
        /// The paragraph's wrapping width. It wraps the description and the
        /// copyright to exactly three lines.
        public static let textWidth: CGFloat = 268
        /// The paragraph's line count at `textWidth`.
        public static let textLines = 3
    }

    // MARK: Command palette

    public enum Palette {
        public static let width: CGFloat = 560
        public static let height: CGFloat = 360
        /// Gap between the bottom of the key window's titlebar and the panel.
        public static let topOffset: CGFloat = 60
    }

    // MARK: Quick connect

    public enum QuickConnect {
        /// The panel's width: 85% of the palette's 560, rounded to the
        /// 4 pt grid. The hint and a typical destination still fit on one line.
        public static let width: CGFloat = 476
        /// Gap between the key window's top and the anchored panel.
        public static let topOffset: CGFloat = 60
    }

    // MARK: Find

    public enum Find {
        /// The find bar's widest allowed width.
        public static let barWidth: CGFloat = 380
        /// The search field's minimum width before the bar grows.
        public static let fieldMinWidth: CGFloat = 180
    }

    // MARK: Toast

    public enum Toast {
        /// The narrowest a toast may be, so a short message still reads as one
        /// system surface.
        public static let minWidth: CGFloat = 320
        /// The widest a toast may grow; its title and subtitle truncate at
        /// their tails and keep the full text in the tooltip.
        public static let maxWidth: CGFloat = 480
        /// How long an ordinary connection may take before its progress toast
        /// appears. A fast start shows nothing.
        public static let connectingDelay: TimeInterval = 1
    }

    // MARK: Motion

    public struct Motion: Sendable {
        public let duration: TimeInterval
        public let timing: CAMediaTimingFunctionName

        public var timingFunction: CAMediaTimingFunction { CAMediaTimingFunction(name: timing) }

        public static let hover = Motion(duration: 0.12, timing: .easeOut)
        public static let overlay = Motion(duration: 0.20, timing: .easeInEaseOut)
        /// Structural changes such as a split appearing or closing. The
        /// duration is the spring's perceptual pace; it settles a little
        /// longer, with no bounce.
        public static let structural = Motion(duration: 0.24, timing: .easeInEaseOut)
        /// Focus moving between panes.
        public static let focus = Motion(duration: 0.15, timing: .easeInEaseOut)
        /// How far a closing card contracts toward its centre before it
        /// finishes fading. Small: the siblings carry the motion.
        public static let cardCloseScale: CGFloat = 0.94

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
