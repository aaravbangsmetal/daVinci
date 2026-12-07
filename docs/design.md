# Design

The UI contract for the macOS app: surfaces, metrics, type, materials and
motion. A UI change that does not follow it is not ready. The values live in
[`DesignTokens.swift`](../macos/Sources/DaVinciKit/Design/DesignTokens.swift);
[`scripts/design-lint`](../scripts/design-lint) enforces the banned patterns.
The reasons are recorded in [decisions](decisions.md) D34 and D35.

## 1. Rules

1. **Use the system control first.** `NSButton`, `NSTextField`, `NSSearchField`,
   `NSSegmentedControl`, `NSTableView`, `NSMenu`, `NSPanel`, `NSToolbarItem`,
   SwiftUI `Form`/`List`/`LabeledContent`/`Toggle`. Reach for a custom `NSView`
   only when AppKit has no public control for the job.
2. **Custom drawing is allowed only for surfaces AppKit does not provide:**
   the terminal grid, the tab strip's geometry (drag/reorder), and the split
   layout the daemon owns. Those must still use system materials, semantic
   colours, the type scale below, and tokens for every number.
3. **No magic numbers.** Font size, spacing, radius, height, alpha and colour
   come from `DesignTokens.swift`. If a value is missing, add a token and a
   line here in the same PR.
4. **One neutral surface ramp.** Window, gutter, pane and overlay are steps on
   one ramp with no hue shift. A bluish titlebar over neutral panes is a bug.
5. **Concentric radii.** Pane radius = window radius − pane inset.
6. **Semantic colours only.** `labelColor`, `secondaryLabelColor`,
   `separatorColor` (never re-alpha'd), `controlAccentColor`,
   `selectedContentBackgroundColor`. No `NSColor(white:alpha:)` in chrome.
7. **Dynamic colours stay dynamic.** Never take `.cgColor` of a dynamic
   `NSColor` outside `effectiveAppearance.performAsCurrentDrawingAppearance`.
8. **Real materials.** Real glass on macOS 26+ (`NSGlassEffectView`);
   `NSVisualEffectView` with a semantic material is the fallback below. Glass
   supplies its own edge. No hand-built glass, gradient "beads" or fake rims.
9. **No decorative colour.** Colour comes from the accent, program icons, and
   terminal content. Chrome is monochrome.
10. **Motion is quiet.** 0.15–0.25 s, ease in/out. No scaling from 0.92, no
    springs on structural changes. Reduce Motion disables all of it.
11. **Every UI PR attaches captures** in light and dark, at 2×, plus a
    `scripts/design-shot` before/after when chrome changed.
12. **Do not copy another product's layout.** Apple's patterns are the
    reference. See [originality](../CONTRIBUTING.md#originality).


## 2. Tokens

### Surfaces (dark / light)

| Token | Dark | Light | Use |
|---|---|---|---|
| `frame` | `#2A2A2A` | `#E9E7E3` | window edge, gutter, titlebar |
| `pane` | `#1D1D1D` | `#F7F6F3` | pane body, terminal background |
| `paneDimmed` | `#1A1A1A` | `#F2F1EE` | unfocused pane |
| `raised` | `#242424` | `#FFFFFF` | hover, selected row |
| `recess` | `#0C0C0C` | `#D6D3CE` | pane edge, divider at rest |
| `highlight` | `#282828` | `#FFFFFF` | pane inner highlight |
| `overlay` | `#1C1C1C` | `#FBFBF9` | popover/panel base |

### Text

| Token | Value |
|---|---|
| `textPrimary` | `NSColor.labelColor` |
| `textSecondary` | `NSColor.secondaryLabelColor` |
| `textTertiary` | `NSColor.tertiaryLabelColor` |
| `textDisabled` | `NSColor.disabledControlTextColor` |

### Type

The macOS text styles differ from this scale in two places: `headline` is
semibold rather than the system's bold, and 11 pt regular is the system's
`subheadline`. `DesignTokens.Font` maps both. Use `NSFont.preferredFont(forTextStyle:)` / SwiftUI text styles. Terminal is
the only exception.

| Token | Value | Use |
|---|---|---|
| `title1` | 22 semibold | empty-state title |
| `title3` | 15 semibold | overlay title |
| `headline` | 13 semibold | section header, active tab |
| `body` | 13 regular | labels, rows |
| `callout` | 12 regular | pane header |
| `caption1` | 11 regular | hints, paths |
| `mono` | `monospacedSystemFont(12)` | terminal, key glyphs |

### Spacing

`2, 4, 6, 8, 12, 16, 20, 24, 32`. Standard gap is **8**.
Pane inset from window: **6**. Pane inner padding: **8**.

### Radii

| Token | Value |
|---|---|
| `control` | 6 |
| `pane` | 10 (window 16 − inset 6) |
| `panel` | 14 |
| `overlay` | 12 (find bar, failure banner) |
| `capsule` | height / 2, pills only |

### Heights

| Token | Value |
|---|---|
| `titlebar` | system (52 unified) |
| `tab` | 28 |
| `toolbarControl` | 24 × 24 |
| `paneHeader` | 22 |
| `row` | 28 |
| `paletteRow` | 28 |
| `toast` | 32 |

### Tab

| Token | Value |
|---|---|
| `markSize` | 16 |
| `markGlyph` | 10 |
| `markFillAlpha` | 0.10 (`labelColor`) |
| `activityDot` | 6 |
| `closeGlyph` | 14 (small symbol scale) |
| `closeHitTarget` | 16 |
| `hoverAlpha` | 0.60 (`raised`) |
| `minWidth` / `maxWidth` | 112 / 240 |

### Lines and alpha

| Token | Value | Use |
|---|---|---|
| `Line.paneEdge` | 0.5 | pane edge in `recess` |
| `Line.paneHighlight` | 1 | inner pane highlight in `highlight` |
| `Line.dividerHover` | 3 | divider capsule on hover |
| `Line.dividerHitArea` | 8 | divider hit area |
| `Alpha.veilDark` | 0.06 | unfocused veil, black, dark |
| `Alpha.veilLight` | 0.02 | unfocused veil, black, light |

### Icons

| Token | Value | Use |
|---|---|---|
| `Icon.sidebar` | 16 | Settings sidebar symbol |
| `Icon.emptyState` | 28 | empty-state symbol |

### Command palette

| Token | Value | Use |
|---|---|---|
| `Palette.width` | 560 | panel width |
| `Palette.height` | 360 | panel height |
| `Palette.topOffset` | 60 | gap below the key window's titlebar |

### Motion

| Token | Value |
|---|---|
| `hover` | 0.12 s ease-out |
| `overlay` | 0.20 s ease-in-out |
| `structural` | 0.24 s ease-in-out |


## 3. Recipes

### Window

- `.titled`, `.closable`, `.miniaturizable`, `.resizable`,
  `.fullSizeContentView`; transparent titlebar.
- **One real `NSToolbar`**, no empty toolbar. Its first item is the tab strip
  as a custom `NSToolbarItem.view` with Auto Layout constraints. The toolbar
  places it after the traffic lights (measured: x=91 in a 900 pt window, 4 pt
  leading inset, 28 pt tall centred in the 52 pt band). Trailing items are the
  machine `NSMenuToolbarItem` and the `+` `NSToolbarItem`.
- Because the toolbar owns the placement, delete `reservedLeading`, the
  zoom-button measurement and the content-view header. The strip never has to
  guess where the traffic lights are.
- `window.backgroundColor` = terminal background (no flash on theme switch).

### Tabs (our layout: top, in the titlebar)

- Height 28, continuous radius 6, **no gap** between adjacent tabs.
- Selected: `raised` fill. Unselected: transparent. Hover: `raised` at 60%.
- 1 px `separatorColor` used at its own alpha between tabs.
- Label 13 regular, `textPrimary` selected / `textSecondary` otherwise.
  No weight change.
- Program mark: 16 pt circle, `labelColor @ 0.10` fill, 10 pt glyph, accent
  only when the tab is the key window's selected tab. Never a 22 pt bead.
- Close: 14 pt symbol, 16 pt hit target, appears on hover.
- Drag/reorder follows the pointer without animation; reflow animates width.
- Mark: a monochrome `textSecondary` silhouette of the program's app-bundle
  icon when it runs from a bundle, otherwise the terminal glyph. Unseen output or a bell adds a 6 pt dot to the mark.
- Material: `GlassSurface` wrapper. Backend is real glass on macOS 26+, with
  `NSVisualEffectView(.titlebar)` below. The window has one band material,
  behind the toolbar; the strip paints none of its own.

### Machine control (top right)

- `NSMenuToolbarItem` / `NSMenuButton`: 16 pt `laptopcomputer`/`server.rack`,
  13 pt label, standard toolbar padding.
- Anchors its menu at the control. No hand-drawn pill, no 30 pt rect.

### Panes

- No gutter of a different colour: the 6 pt inset is `frame`.
- No light border. Edge = 0.5 pt `recess` + 1 pt `highlight` inside.
- Radius 10, concentric with the window.
- Header 22 pt: 13 pt program name in `textPrimary`, folder in
  `textSecondary`, 8 pt gap. **No program icon** (product decision: name only).
- Controls: 24×24 `NSButton` (`.accessoryBarAction`), 13 pt symbol,
  `contentTintColor = textSecondary`, 8 pt spacing, visible on the focused
  pane and on hover only.
- Unfocused: veil `black @ 0.06` (dark) / `black @ 0.02` (light). Text is not
  dimmed by the veil.
- Cursor: solid block in every pane; blinking only in the focused pane. Never
  hollow.
- Minimum pane size must fit chrome: header 22 + body 24 + padding = **56**.

### Divider

- 1 px `separatorColor` at rest; 3 pt capsule `textTertiary` on hover.
- Hit area 8 pt.
- No grab handle, no 36 pt bar.

### Terminal

- SF Mono 12 (`NSFont.monospacedSystemFont`), integer cell height, leading
  capped at 1 pt.
- 8 pt padding inside the pane, no card inset.
- Selection = `selectedContentBackgroundColor`, find highlight = accent @ 0.25.

### Overlays (find, failure, undo)

- Real glass on macOS 26+, `NSVisualEffectView(.popover)` fallback below;
  radius 12 (capsule for the toast); glass provides its own edge. No
  hand-made shadow and no border.
- Toast: 32 pt tall, 13 pt message, 11 pt countdown.

### Command palette

- Borderless `NSPanel`: `isOpaque = false`, `backgroundColor = .clear`,
  `hasShadow = true`, `level = .floating`, `hidesOnDeactivate = true`.
- Content: `GlassSurface` in the `.regular` style, radius 14. On macOS 26+ it
  is real glass; below that it is `NSVisualEffectView(.popover)`. Glass
  provides its own edge, so there is no inner rim.
- Anchored to the window's top centre, 60 pt below the titlebar.
- Search: `NSSearchField`, default size, capsule.
- Rows: 28 pt, 13 pt single line, right-aligned glyph shortcut, `›` for
  submenus. No category column, no subtitles, no 44 pt rows.
- Footer: 11 pt keycap hints.
- Menu name: "Command Palette…" (not "Finder").

### Settings

- SwiftUI `NavigationSplitView`, `List(.sidebar)`, `.searchable`,
  `Form(.grouped)`. Do not hide the form background.
- Back/forward: keep `ControlGroup(.navigation)` — on SDK 26 it renders as the
  system capsule. Verify after the SDK switch.
- Sidebar icons: monochrome SF Symbols, 16 pt, `textSecondary` — or real
  artwork. No flat gradient tiles.
- Selection and switches: system accent.
- Sections: General, Appearance, Terminal, Keys, Notifications, Hosts,
  Advanced. Every control reads and writes `config.toml`.
- Shortcuts: recorder `NSButton` showing `⇧⌘D`; click to record, Escape
  cancels, Delete clears. No text fields with `cmd+shift+d`.
- Empty states: SF Symbol 28 pt, title1, one caption, one capsule button.

### Sheets

- `NSViewController` in a sheet; standard `NSGridView` form; no colon labels;
  `Cancel` left of the default button, right-aligned; Enter default, Escape
  cancel.

### About

- Stock `orderFrontStandardAboutPanel`. With no icon yet, the placeholder is
  expected; an original icon is a separate design task.

### Menus

- Standard titles and order. "Command Palette…", not "Finder…".
- Appearance submenu lives in Settings, not duplicated in View.


## 4. Banned patterns

These fail `scripts/design-lint`. Violations that predate the lint are listed
in `scripts/design-lint.baseline`; a change that fixes one removes its line
with `scripts/design-lint --update-baseline`, and no change adds one without
review. When the baseline is empty, delete it.

- `NSColor.separatorColor.withAlphaComponent(...)` in chrome.
- `NSColor(white:` / `NSColor(srgbRed:` in chrome outside `DesignTokens`.
- `systemFont(ofSize:` / `monospacedSystemFont(ofSize:` outside
  `DesignTokens` and `TerminalTheme`.
- `layer?.borderWidth` outside `DesignTokens`.
- `NSBezierPath` / `NSGradient` / `NSShadow` outside the terminal renderer and
  the tab strip's geometry.
- `NSPanel(styleMask: [.titled` for a palette/popover.
- `TextField` for a shortcut.
- A new `NSView` subclass without a recipe in this file.


## 5. Accessibility and appearance matrix

Every UI change is checked in:

- Light and dark.
- Increase Contrast.
- Reduce Motion.
- 1× and 2×.
- VoiceOver: role, label, value, focus order.
- Full screen and split screen.


## 6. Verification

`scripts/design-shot` and `davinci-app-test --design` do not exist yet; the
work that adds them updates this section and [testing](testing.md).

- `scripts/design-lint` — banned patterns and token usage. `scripts/check`
  runs it.
- `scripts/design-shot` — launches the dev build, sets the window frame, takes
  light/dark captures into `.context/design-shots/<branch>/`.
- `davinci-app-test --design` — renders the tab strip, pane card and palette
  offscreen at 2× and asserts:
  - the titlebar band contains ≥ 400 non-background pixels;
  - the pane edge is darker than the pane;
  - the gutter equals `frame`;
  - no chrome pixel exceeds `#3A3A3A` except text/glyphs.

A PR that changes chrome without these artefacts is not ready.
