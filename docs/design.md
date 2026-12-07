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
   the terminal grid. Splits are a real `NSSplitView` tree, not a custom
   layout. It must use system materials, semantic colours, the type scale
   below, and tokens for every number.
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
8. **Real materials.** `NSGlassEffectView` (SDK 26) or
   `NSVisualEffectView` with a semantic material. No hand-built glass, gradient
   "beads" or fake rims.
9. **No decorative colour.** Colour comes from the accent, program icons, and
   terminal content. Chrome is monochrome.
10. **Motion is quiet.** 0.15–0.25 s, ease in/out. No scaling from 0.92, no
    springs on structural changes. Reduce Motion disables all of it.
11. **Every UI PR attaches captures** in light and dark, at 2×, plus a
    `scripts/design-shot` before/after when chrome changed.
12. **Do not copy another product's layout.** Apple's patterns are the
    reference. See [originality](../CONTRIBUTING.md#originality).


## 2. Tokens

### Surfaces

Chrome uses the system surface colours, so light and dark, Increase Contrast,
the accent and key-window state apply without a token per appearance.

| Token | Colour | Use |
|---|---|---|
| `Surface.window` | `NSColor.windowBackgroundColor` | window edge and the gap between panes |
| `Surface.pane` | `NSColor.textBackgroundColor` | a pane card before its program supplies a paper colour |
| `Surface.raised` | `NSColor.controlBackgroundColor` | hover, selected row |
| `Surface.overlay` | `NSColor.windowBackgroundColor` | popover/panel base |

The terminal's own palette supplies the pane paper, so the header and the grid
read as one surface.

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
| `headline` | 13 semibold | section header |
| `paneTitle` | 13 medium | pane header program name |
| `body` | 13 regular | labels, rows, pane path |
| `caption1` | 11 regular | hints |
| `mono` | `monospacedSystemFont(12)` | terminal, key glyphs |

### Spacing

`2, 4, 6, 8, 9, 12, 16, 20, 24, 32`. Standard gap is **8**.
Pane inset from the window: **8**. Gap between panes: **9**.
Pane inner padding: **10** at the sides and bottom; **6** below the header.
Full screen drops the pane inset to **0**.

### Radii

| Token | Value |
|---|---|
| `control` | 6 |
| `settingsTile` | 5 |
| `pane` | 10 |
| `panel` | 14 |
| `capsule` | height / 2, pills only |

### Heights

| Token | Value |
|---|---|
| `paneHeader` | 35 |
| `paneControl` | 24 × 24 |
| `row` | 28 |
| `paletteRow` | 28 |
| `toast` | 32 |
| `paneMinimum` | 80 |

### Pane header

| Token | Value | Use |
|---|---|---|
| `Space.panePadding` | 10 | leading and trailing inset |
| `Space.s` | 6 | icon to title, title to path, traffic lights to content |
| `Height.paneControl` | 24 | square control box |
| `Icon.paneHeader` | 14 | program mark, scaled with the title font |
| `Icon.paneControl` | 14 | control glyph |
| `Height.paneHeader` | 35 | header row; the window buttons are centred on it |

### Lines and alpha

| Token | Value | Use |
|---|---|---|
| `Line.paneEdge` | 0.5 | pane hairline in `separatorColor` |
| `Line.panelRim` | 1 | inner rim of a floating panel, `separatorColor` |

### Icons

| Token | Value | Use |
|---|---|---|
| `Icon.sidebar` | 16 | sidebar symbol |
| `Icon.settingsTile` | 20 | Settings sidebar icon tile |
| `Icon.settingsGlyph` | 11 | symbol inside a Settings tile |
| `Icon.appIcon` | 40 | app icon in Settings > General |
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
  `.fullSizeContentView`; transparent title bar, hidden title, no toolbar,
  `titlebarSeparatorStyle = .none`. Content starts at the window's top edge.
- There is no title-bar band. `WindowChrome` hides the empty titlebar
  container and moves the real `standardWindowButton` views into the
  top-left pane's header row; the header's text starts after them. They are
  never drawn. The container's class name is the only private AppKit handle
  this uses; if it is absent the buttons stay in place rather than break.
- Dragging the header moves the window. Double-clicking it zooms the pane.
- Full screen: the cards drop their outer inset, and AppKit takes the
  buttons back into the titlebar so the system reveals them with the menu
  bar on hover.
- Default 1440 × 860, minimum 640 × 420.
- One window shows one session. The title is hidden but set, because the
  Window menu, Mission Control and VoiceOver still read it.
- `window.backgroundColor` = `Surface.window` (no flash on theme switch).

### Sessions

- A session is one daemon tab: a split tree of panes with a stable,
  single-word name (`andromeda`, `orion`, `lyra`, …).
- Sessions live in the File menu: New Session, New Window, Add Remote Host…,
  Go to Directory…, Open Session ▸, Rename Session…, Close Session.
- The Open Session submenu is rebuilt in `menuNeedsUpdate`; no polling.
- Names are lowercase letters only, one word, unique, and stored against the
  daemon tab id. Rename validates before it writes.
- There is no tab strip, tab bar or tab menu item anywhere.

### Panes

- The 8 pt outer inset and the 9 pt gaps are the window surface; no divider
  line at rest. Full screen has a 0 pt inset.
- One hairline: 0.5 pt `separatorColor`. No inner highlight, no second edge.
- Radius 10, continuous corners.
- Header 35 pt, the same fill as the pane, no separator:
  - Program mark 14 pt at 10 pt leading; scrolled with the title's font so
    both share a baseline.
  - Title 13 medium `textPrimary`; path 13 regular `textSecondary`, 6 pt after
    the title.
  - The top-left pane hosts the window buttons; its text starts 6 pt after
    them. Every other header lines up with the title's leading edge.
  - Controls 14 pt glyphs in 24 pt boxes, `contentTintColor =
    secondaryLabelColor`, flush with the padding. Visible on the focused pane
    and on hover only. Split right, split down, new window, zoom, close.
  - Hover uses the system button's rounded fill; a zoomed pane shows its
    toggle on.
- Unfocused panes are the same flat tone with the same text colour. Only the
  controls hide, so there is no double shading or inner band.
- Cursor: solid block in every pane; blinking only in the focused pane. Never
  hollow.
- Minimum pane size must fit chrome: header 35 + gap 6 + a row + padding = **80**.

### Splits

- One `NSSplitView` per split in the daemon's tree; its divider is the 9 pt
  gap between cards. Nothing is drawn in it, at rest or on hover.
- AppKit owns the drag, the resize cursor and the splitter's accessibility.
  The model ratio follows the divider and is reported to the daemon through
  the same coalescing path as the pane sizes.
- Collapsing a subview by double-clicking a divider is disabled; panes close
  through the header or the menu.
- A zoomed pane is moved into a full-size host above the split tree, so its
  card keeps one frame and the other panes stay laid out underneath.

### Terminal

- SF Mono 13 (`NSFont.monospacedSystemFont`); cell width is the `0` advance
  rounded to a whole backing pixel, so glyphs keep the face's tracking.
- Cell height is ascent + descent + leading rounded up to a backing pixel;
  rows and columns share an edge with no gap or seam.
- Text `labelColor`, background `textBackgroundColor`, cursor
  `controlAccentColor`; each resolves for the current appearance.
- 10 pt horizontal padding, 6 pt below the header, no card inset.
- Selection = `selectedTextBackgroundColor` blended over the grid, find
  highlight = accent @ 0.25.

### Overlays (find, failure, undo)

- `NSVisualEffectView(.popover)` or glass; radius 12; no hand-made shadow;
  no 0.5 pt border.
- Toast: 32 pt tall, 13 pt message, 11 pt countdown.

### Command palette

- Borderless `NSPanel`: `isOpaque = false`, `backgroundColor = .clear`,
  `hasShadow = true`, `level = .floating`, `hidesOnDeactivate = true`.
- Content: `GlassSurface` panel, radius 14, 1 pt inner rim. Until
  `GlassSurface` is available to it, the palette uses
  `NSVisualEffectView(.popover)` with the same radius and rim.
- Anchored to the window's top centre, 60 pt below the titlebar.
- Search: `NSSearchField`, default size, capsule.
- Rows: 28 pt, 13 pt single line, right-aligned glyph shortcut, `›` for
  submenus. No category column, no subtitles, no 44 pt rows.
- Footer: 11 pt keycap hints.
- Menu name: "Command Palette…" (not "Finder").

### Settings

- The SwiftUI `Settings` scene owns the window. Content is
  `NavigationSplitView` with `List(.sidebar)`, `.searchable` in the sidebar
  and `Form(.grouped)` panes. Do not hide the form background or set a window
  colour: the sidebar and content materials give the two tones and the SDK
  supplies the glass.
- Back/forward: `ControlGroup(.navigation)` in the toolbar; the pane name is
  the navigation title.
- Sidebar icons: a white SF Symbol (`Icon.settingsGlyph`) on a
  `Icon.settingsTile` tile with `Radius.settingsTile`, filled with a system
  colour (`Color.gradient`). Groups are separated by list sections.
- Selection and switches: system accent.
- Sections: General, Remote Hosts, Interface, Themes, Terminal, Shortcuts,
  Notifications, Developer. Every control reads and writes `config.toml` or
  opens a system panel.
- Shortcuts: grouped list of every action with a filter field; recorder
  `NSButton` showing `⇧⌘D` or "Record Shortcut"; click to record, Escape
  cancels, Delete clears. No text fields with `cmd+shift+d`.
- Empty states: SF Symbol 28 pt, headline, one caption, one capsule button.

### Sheets

- `NSViewController` in a sheet; standard `NSGridView` form; no colon labels;
  `Cancel` left of the default button, right-aligned; Enter default, Escape
  cancel.

### About

- Stock `orderFrontStandardAboutPanel`. With no icon yet, the placeholder is
  expected; an original icon is a separate design task.

### Menus

- Standard titles and order. "Command Palette…", not "Finder…".
- File: New Session ⌘N, New Window ⇧⌘N, Add Remote Host…, Go to Directory… ⇧⌘G,
  Open Session ▸, Rename Session…, Close Session ⇧⌘W, Close Window ⌘W, Reopen
  Closed Pane ⇧⌘T.
- No New Tab, Next Tab, Previous Tab or Close Tab anywhere.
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
- `NSBezierPath` / `NSGradient` / `NSShadow` outside the terminal renderer.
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
- `davinci-app-test --design` — renders the window, the focused and unfocused
  pane card (with its header) and the palette offscreen at 2× and asserts:
  - the pane edge is one uniform separator hairline;
  - focused and unfocused cards share one flat fill;
  - the header is 35 pt, the title 13 pt and the program mark 14 pt;
  - controls are visible on the focused pane and hidden otherwise;
  - the window capture shows the standard buttons on the first header row,
    centred on it, with the title starting after them.

A PR that changes chrome without these artefacts is not ready.
