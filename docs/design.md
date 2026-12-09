# Design

The UI contract for the macOS app: surfaces, metrics, type, materials and
motion. A UI change that does not follow it is not ready. The values live in
[`DesignTokens.swift`](../macos/Sources/DaVinciKit/Design/DesignTokens.swift);
[`scripts/design-lint`](../scripts/design-lint) enforces the banned patterns.
The reasons are recorded in [decisions](decisions.md) D34–D37.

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
4. **Panes are paper over the window material.** The window base is a system
   material behind the content, so it takes the wallpaper tint and goes quiet
   when the window is inactive. The default pane material is **Glass**: the
   terminal paper is drawn at `Surface.paneGlassAlpha` over a system material,
   and text stays opaque. **Paper** is the opaque alternative. Reduce
   Transparency falls back to paper. Hover and pressed states use the system
   fills. Never hand-draw a glass gradient, rim, highlight or shadow.
5. **Concentric corners.** On macOS 27 and later a pane card asks AppKit for a
   container-concentric radius with `Radius.pane` as the minimum. Earlier
   systems use `Radius.pane`.
6. **Semantic colours only.** `labelColor`, `secondaryLabelColor`,
   `tertiaryLabelColor`, `separatorColor` (never re-alpha'd),
   `controlAccentColor`, `selectedContentBackgroundColor`,
   `unemphasizedSelectedContentBackgroundColor`, `textBackgroundColor`. No
   `NSColor(white:alpha:)` in chrome. Settings never uses the blue accent for
   a selected row; its category tints are only the tiles below.
7. **Dynamic colours stay dynamic.** Never take `.cgColor` of a dynamic
   `NSColor` outside `effectiveAppearance.performAsCurrentDrawingAppearance`.
8. **Liquid Glass is the functional layer.** Floating controls and overlays use
   `NSGlassEffectView` with its `contentView` set, through `GlassSurface`.
   Glass is never a sibling behind content and never sits under terminal text.
   Below macOS 26 the same surfaces use `NSVisualEffectView` with a semantic
   material. The pane header capsule is a normal control surface, not glass.
9. **No decorative colour.** Colour comes from the accent, the Settings
   category tiles, connection status dots, program icons and terminal content.
   Chrome is otherwise monochrome.
10. **Motion is quiet.** 0.15–0.25 s, ease in/out. Hover and pressed feedback
    uses `Motion.hover`. No scaling from 0.92, no springs on structural
    changes. Reduce Motion disables all of it.
11. **Every UI PR attaches evidence:** `scripts/design-shot` renders in light
    and dark at 2× (before and after when chrome changed) and the
    `scripts/design-ax` results for the live window. Add a real window capture
    when Screen Recording is available.
12. **Do not copy another product's layout.** Apple's patterns are the
    reference. See [originality](../CONTRIBUTING.md#originality).
13. **AppKit owns its own views.** Customise AppKit parts through their public
    properties and layout guides, never their view hierarchy. Do not move,
    re-parent, hide or look up by class name the standard window buttons, the
    title-bar container or toolbar internals. No private API.
14. **Focus is always visible.** The focused pane has its own paper,
    `Surface.paneFocused`. When two or more panes are visible, unfocused panes
    dim by `Focus.inactiveDim` (setting "Dim inactive panes", on by default)
    and their cursor is a hollow block. A single pane and the focused pane
    never dim. When the window isn't key, every cursor is hollow.
15. **Menus and the catalogue own commands.** Every real command has a menu
    item and a shortcut-catalogue entry. Defaults are unique. A recorded
    binding wins and the menu shows the live chord; an unbound action shows
    None. Never add an action without a handler.
16. **Settings are real.** A control appears only when it reads and writes a
    config key the app uses and applies live. Appearance is one control, in
    Themes. Do not add placeholder panes, disabled features or a control for a
    feature the app does not have.

## 2. Tokens

### Surfaces

Chrome uses the system surface colours, so light and dark, Increase Contrast,
the accent and key-window state apply without a token per appearance.

| Token | Colour | Use |
|---|---|---|
| `Surface.window` | `NSColor.windowBackgroundColor`, `Tone.darkened` | window edge and the gap between panes |
| `Surface.pane` | `NSColor.textBackgroundColor`, `Tone.darkened` | a pane card's paper when it is not focused, and the base of Paper |
| `Surface.paneFocused` | dynamic: the toned `textBackgroundColor` blended with `labelColor` (6% dark, 4% light) | the focused pane's raised paper |
| `Surface.paneGlassAlpha` | 0.82 | Glass paper alpha over the system material; glyphs stay opaque |
| `Surface.translucentPaneAlpha` | alias of `Surface.paneGlassAlpha` | the pre-v2 name, same value |
| `Surface.overlay` | `NSColor.windowBackgroundColor`, `Tone.darkened` | popover/panel base |

In Glass, each card sits on a system material and its paper is drawn at
`Surface.paneGlassAlpha`. In Paper, the paper is opaque. Reduce Transparency
uses Paper. The terminal's own palette still supplies cell colours, but the
paper follows the focus rules in the Panes recipe; the card sets it through
`TerminalView.surfaceColor`.

### Tone

The dark appearance is one measured step deeper than AppKit's system surfaces.
One scale drives the window and pane paper, the terminal paper, its selection
and its ANSI palette, so the depth is a token rather than scattered values.
Light, the accent and the system label colours do not move.

| Token | Value | Use |
|---|---|---|
| `Tone.darkModeScale` | 0.9 | the fraction a dark surface keeps after the step toward black |
| `Tone.darkened` | dynamic | resolves a semantic colour at the scale in dark only; light is unchanged |
| `Tone.minimumTextContrast` | 4.5 | the AA floor the dark ANSI palette keeps against the deeper paper |

`Tone` lives in `TerminalTheme.swift` because `TerminalView` cannot see the
chrome tokens and both sides use the same value. `DesignTokens.Surface` calls
`Tone.darkened`; `TerminalTheme.palette(for: .dark)` calls `Tone.scaled` and
lifts only the entries that would fall under `minimumTextContrast`. Never paint
a black veil over text to deepen it; the paper itself is the tone.

### Glass

Glass is the functional layer, so it has a fallback material and shape
tokens rather than a colour of its own.

| Token | Value | Use |
|---|---|---|
| `Glass.fallbackMaterial` | `NSVisualEffectView.Material.popover` | the pre-26 material behind the same content |

### Fills

The system fills for pointer states. They differ from the pane paper in both
appearances, so hover and press stay visible where `controlBackgroundColor`
matched the base.

| Token | Colour | Use |
|---|---|---|
| `Fill.hover` | `NSColor.quaternarySystemFill` | pointer hover on chrome |
| `Fill.pressed` | `NSColor.tertiarySystemFill` | pointer press on chrome |
| `Fill.selected` | `NSColor.tertiarySystemFill` | the selected quick-connect row |
| `Fill.headerControl` | `NSColor.quaternarySystemFill` | the pane header capsule at rest |
| `Fill.headerControlHover` | `NSColor.tertiarySystemFill` | the pane header capsule on hover |
| `Fill.headerControlPressed` | `NSColor.secondarySystemFill` | the pane header capsule while pressed |

### Settings colours

Sidebar tiles are the only tinted chrome. They use the system category
colours, so Increase Contrast and the appearance apply automatically.

| Token | Colour | Use |
|---|---|---|
| `Color.settingsSelection` | `NSColor.unemphasizedSelectedContentBackgroundColor` | the selected Settings row; quiet grey, never accent blue |
| `Color.settingsTileBlue` | `NSColor.systemBlue` | a Settings sidebar tile |
| `Color.settingsTilePurple` | `NSColor.systemPurple` | a Settings sidebar tile |
| `Color.settingsTileGreen` | `NSColor.systemGreen` | a Settings sidebar tile |
| `Color.settingsTileOrange` | `NSColor.systemOrange` | a Settings sidebar tile |
| `Color.settingsTileRed` | `NSColor.systemRed` | a Settings sidebar tile |
| `Color.settingsTileTeal` | `NSColor.systemTeal` | a Settings sidebar tile |
| `Color.settingsTileIndigo` | `NSColor.systemIndigo` | a Settings sidebar tile |
| `Color.settingsStatusConnected` | `NSColor.systemGreen` | a Remote Hosts connected dot |
| `Color.settingsStatusConnecting` | `NSColor.systemOrange` | a Remote Hosts connecting dot |
| `Color.settingsStatusFailed` | `NSColor.systemRed` | a Remote Hosts failed dot |

The status dots are functional, not decorative: they report a connection
fact. An idle host keeps the tertiary text colour, so a saved host that is not
connected stays quiet.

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
`subheadline`. `DesignTokens.Font` maps both. Use
`NSFont.preferredFont(forTextStyle:)` / SwiftUI text styles. Terminal is
the only exception.

| Token | Value | Use |
|---|---|---|
| `title1` | 22 semibold | empty-state title |
| `title3` | 15 semibold | overlay title |
| `headline` | 13 semibold | section header |
| `settingsSection` | 13 semibold, alias of `headline` | a Settings section title outside a card |
| `paneTitle` | 13 medium | pane header program name |
| `body` | 13 regular | labels, rows, pane path, Settings row title |
| `caption1` | 11 regular | hints, Settings footnote |
| `mono` | `monospacedSystemFont(12)` | terminal, key glyphs |

### Spacing

`2, 4, 6, 8, 12, 16, 20, 24, 32`. Standard gap is **8**.
Pane inset from the window: **8** on the top, sides and bottom. Gap between
panes: **8**, the same as the inset and the split divider.
Pane inner padding: **10** at the sides and bottom; **6** below the header.
Full screen drops the pane inset to **0**.

| Token | Value | Use |
|---|---|---|
| `Space.paneInset` | 8 | side and bottom inset from the window edge |
| `Space.windowTopInset` | 8, equal to `paneInset` | top inset from the window edge |
| `Space.paneGap` | `paneInset` | gap between cards and the split divider |
| `Space.panePadding` | 10 | header and grid padding at the sides and bottom |
| `Space.paneContentGap` | 6 | header to terminal grid |
| `Space.windowButtonClearance` | 10 | minimum gap from the standard window buttons to the top-row headers' content; the v2 name for `Space.afterWindowButtons` |
| `Space.afterWindowButtons` | 10, alias of `windowButtonClearance` | the pre-v2 name |
| `Space.headerControls` | 4 | between two pane header controls |
| `Space.titleToPath` | 6 | pane title to path |
| `Space.settingsCard` | 16 | a Settings card's inner padding |

### Radii

| Token | Value |
|---|---|
| `control` | 6 |
| `pane` | 10 |
| `settingsCard` | 10, alias of `pane` |
| `overlay` | 12 |
| `palette` | 14 |
| `capsule` | height / 2, pills only |

### Heights

| Token | Value |
|---|---|
| `titlebarBand` | 28 |
| `paneHeader` | 35 |
| `paneControl` | 26 |
| `row` | 28 |
| `settingsRow` | 32 |
| `paletteRow` | 28 |
| `toast` | 32 |
| `paneMinimumHeight` | 160 |

`titlebarBand` is the band at the top of each top-row header. The first card's
band is the one that holds AppKit's standard window buttons.

### Sizes

| Token | Value | Use |
|---|---|---|
| `settingsWindow` | 900 × 720 | Settings window content size |
| `settingsWindowMinimum` | 820 × 600 | the smallest Settings window; saved frames restore |
| `settingsSidebar` | 220 | Settings sidebar width, fixed |
| `settingsTile` | 20 | a Settings sidebar row's colored symbol tile |
| `settingsStatusTile` | 28 | the Server status row's colored symbol tile |
| `settingsStatusDot` | 8 | the connection dot in a Remote Hosts row |
| `paneMinimumWidth` | 280 | a pane's layout slot's minimum width |

### Pane header

| Token | Value | Use |
|---|---|---|
| `Space.panePadding` | 10 | leading and trailing inset |
| `Space.titleToPath` | 6 | title to path |
| `Space.s` | 6 | text to the control cluster |
| `Space.headerControls` | 4 | between the header controls |
| `Space.windowButtonClearance` | 10 | standard buttons to the top-row headers' content |
| `Height.paneControl` | 26 | the square control box and the capsule height |
| `Height.paneHeader` | 35 | header row |
| `Icon.paneControl` | 13 | a header control's symbol |

### Lines and alpha

| Token | Value | Use |
|---|---|---|
| `Line.paneEdge` | 0.5 | pane hairline in `separatorColor`, Increase Contrast only |

There is no separate focus-edge token. Focus comes from the focused paper;
Increase Contrast uses the one separator hairline above, without an accent.

### Focus

| Token | Value | Use |
|---|---|---|
| `Focus.inactiveDim` | 0.2 | veil alpha over an unfocused pane |
| `Focus.veil` | dynamic `NSColor(name:)`: `.black` in dark, `.white` in light | dimming layer over unfocused content and header |

### Icons

| Token | Value | Use |
|---|---|---|
| `Icon.sidebar` | 16 | sidebar symbol, including the Server status tile |
| `Icon.settingsTile` | 11 | a Settings sidebar row's symbol inside its 20 pt tile |
| `Icon.paneControl` | 13 | pane header control symbol |
| `Icon.appIcon` | 40 | app icon in Settings > General |
| `Icon.emptyState` | 28 | empty-state symbol |
| `Icon.toast` | 16 | the warning or spinner at a connection toast's leading edge |

### Command palette

| Token | Value | Use |
|---|---|---|
| `Palette.width` | 560 | panel width |
| `Palette.height` | 360 | panel height |
| `Palette.topOffset` | 60 | gap below the key window's titlebar |

### Quick connect

| Token | Value | Use |
|---|---|---|
| `QuickConnect.width` | 320 | panel width |
| `QuickConnect.topOffset` | 60 | gap below the key window's titlebar |
| `Height.quickConnectRow` | 28 | a single-line result row |

### Toast

| Token | Value | Use |
|---|---|---|
| `Toast.maxWidth` | 480 | the widest a connection toast may grow; its subtitle truncates at its tail |

### Motion

| Token | Value |
|---|---|
| `hover` | 0.12 s ease-out |
| `focus` | 0.15 s ease-in-out |
| `overlay` | 0.20 s ease-in-out |
| `structural` | 0.20 s ease-in-out |


## 3. Recipes

### Window

- `.titled`, `.closable`, `.miniaturizable`, `.resizable`,
  `.fullSizeContentView`; transparent title bar, hidden title,
  `titlebarSeparatorStyle = .none`. Content runs under the title bar.
- The standard window buttons stay in AppKit's title bar, where AppKit lays
  them out, tracks hover and reveals them in full screen. Nothing moves,
  hides, re-parents or frame-nudges them.
- There is no toolbar. The top row of panes is inset `Space.windowTopInset`
  (8), equal to the side and bottom `Space.paneInset`, so the window frame is
  even on every edge. Top-row headers carry a `Height.titlebarBand` (28) band
  at their top, so their title rows align. AppKit's buttons float over the
  first card's band inside the pane's paper, and the title and controls sit on
  the row below it, clear of the buttons by at least
  `Space.windowButtonClearance` (10). Measure with
  `WindowChrome.buttonsFrame(in:)`; the band grows when the measured buttons
  need more room. Recompute on resize, full screen, screen and backing changes,
  and button frame changes, as recorded in D36.
- The method must use public API only. If no public method can put the buttons
  inside the first pane's paper while keeping them clickable, the fallback is a
  thin standard title band above the panes with a uniform pane inset below it.
  Record the fallback in D37 and the PR. Never move a button.
- Only top-row headers act as the title bar. Dragging their empty area moves
  the window. On macOS 27.2, where the system drag can end without beginning
  for a custom title row, the header moves the window with the pointer, without
  system snapping or Space switching; other releases use the system drag. Double-clicking it does what System Settings ›
  Desktop & Dock › "Double-click a window's title bar to" says
  (`AppleActionOnDoubleClick`: Maximize → zoom, Minimize → miniaturize, Do
  Nothing → nothing). Pane zoom lives on the header's More menu and View ›
  Zoom Pane.
- Window base: an `NSVisualEffectView` with material `.windowBackground`,
  blending `.behindWindow` and state `.followsWindowActiveState` fills the
  content behind the split tree. The window has `isOpaque = false` and
  `backgroundColor = .clear`. Reduce Transparency is handled by the system.
- Full screen is the system full screen. The cards drop their outer inset,
  and the system reveals the buttons with the menu bar.
- Default 1440 × 860, minimum 640 × 420. One window shows one session. The
  title is hidden but set to the session name, never the app name or version.

### Sessions

- A session is one daemon tab: a split tree of panes with a stable,
  single-word name (`andromeda`, `orion`, `lyra`, …).
- Sessions live in the File menu: New Session, New Window, Add Remote Host…,
  Go to Directory…, Sessions ▸, Rename Session…, Close Session. Add Remote
  Host… opens the quick-connect panel in the Remote recipe.
- The Sessions submenu is rebuilt in `menuNeedsUpdate`; no polling. It has one
  section per machine, the current machine first: each section lists that
  machine's sessions with a checkmark on the current one, every remote section
  carries its state row and Connect or Disconnect, then comes Saved Hosts and
  Add Remote Host…. The first nine session rows keep the ⌘1–⌘9 number keys.
- Names are lowercase letters only, one word, unique, and stored against the
  daemon tab id. Rename validates before it writes.
- There is no tab strip, tab bar or tab menu item anywhere.

### Panes

- Cards are paper over the window material. The default material is Glass:
  the terminal paper is drawn at `Surface.paneGlassAlpha` over a system
  material and glyphs stay opaque. Paper is the opaque alternative. Reduce
  Transparency uses Paper. Never hand-draw a gradient, rim, highlight or
  shadow. In Glass the card places the semantic system material behind the
  whole card, and the header and the grid share the same paper and alpha.
- The focused card draws `Surface.paneFocused`; every other card draws
  `Surface.pane`. The focused pane's terminal background is visibly its paper,
  not the same flat fill as its neighbours. In Glass, both are drawn at
  `Surface.paneGlassAlpha` over the material.
- Unfocused panes carry a `Focus.veil` at `Focus.inactiveDim` when two or more
  panes are visible and Dim inactive panes is on. A single pane and the focused
  pane never dim. Focus stays visible in light, dark and Increase Contrast even
  when Dim inactive panes is off, because the focused paper differs.
- Outer inset `Space.paneInset` on the sides and bottom, `Space.windowTopInset`
  on top, both 8; gaps `Space.paneGap`, equal to the inset; full screen 0.
  A top-row header adds the `Height.titlebarBand` band above its title row so
  the row clears the standard window buttons.
- No hairline at rest. With Increase Contrast, one `separatorColor` edge of
  `Line.paneEdge`. There is no accent focus edge.
- Corners follow rule 5, with continuous curve.
- Header `Height.paneHeader`, the same paper as the pane, no separator, **no
  program icon**.
  - The title is the program name in the body text style, medium weight,
    `labelColor`, truncated at its tail.
  - The path follows `Space.titleToPath` later, in the body style and
    `secondaryLabelColor`, truncated in the middle. Its tooltip shows the
    full path.
  - While a foreground program is actively producing output, a small native
    activity spinner (`NSProgressIndicator`, `.spinning`, `.small`,
    `isDisplayedWhenStopped = false`) sits before the title,
    `Space.headerControls / 4` from it. The title line reserves the spinner's
    intrinsic width, so starting or stopping work never moves the title. A
    single output frame, such as one shell prompt, never starts it: the
    spinner appears only after about 250 ms of continuing frames and stops
    after about 400 ms with no output. Selection, find, scroll, resize and
    font changes are not program activity. The spinner's accessibility label
    is "Program running"; it leaves the VoiceOver tree while stopped, and the
    pane's name stays the accessible title.
  - Title, path and the control cluster use Auto Layout inside the header,
    so the text truncates before it can touch the controls. The header view
    itself stays frame-placed by the card.
- Controls, leading to trailing: Split Right, Split Down, Close, More
  (`ellipsis`). The More menu holds Zoom Pane (checked when zoomed) and New
  Window. The cluster is one rounded capsule of `Height.paneControl` (26) with
  `Radius.capsule(height:)`:
  - `Fill.headerControl` at rest, `Fill.headerControlHover` on hover and
    `Fill.headerControlPressed` while pressed. The capsule is a normal control
    surface, never glass; no gradient, rim or shadow. Compose it from a
    container with a rounded layer fill around an `NSStackView`; a new
    `NSView` subclass is not required.
  - Symbols use `Icon.paneControl` (13), `textSecondary` at rest and
    `textPrimary` on hover. Spacing is `Space.headerControls`.
  - Each control carries an accessibility label and a tooltip with its
    bound shortcut from the shortcut registry.
  - Visible on the focused pane and on hover; fades with `Motion.focus`,
    instantly with Reduce Motion.
- "Pane material" (Glass by default, Paper the alternative) is one real
  setting. Reduce Transparency forces Paper. The old `pane.translucent`
  boolean is read as Glass while existing files migrate.
- A pane's layout slot keeps `Size.paneMinimumWidth` (280) and
  `Height.paneMinimumHeight` (160). The two axes are separate: a left/right
  split clamps width and a stacked split clamps height. The width fits
  the four 26 pt controls (136 with padding) and about 30 terminal columns;
  the height fits the header, the content gap, padding and about six rows.
  When a split is too small for two minimums, the divider keeps the model's
  0.05–0.95 range so it still moves. The clamped placements are the sizes the
  daemon receives; no pane is committed below the minimum.
- The pane token metrics live in `DesignTokens.Space`, `Radius.pane`,
  `Height.paneHeader` and `Size.paneMinimumWidth`; the app installs them into
  the workspace at launch.

### Pane title

- The title resolves in this order:
  1. an explicit session rename;
  2. the daemon's program name for the pane;
  3. the working directory's last path component;
  4. a neutral starting state (`Starting…`) until one of those exists.
- Never `Terminal`; never a hardcoded shell, program or host name. A real
  `zsh` appears because the daemon reports it, not because the code assumes
  it.
- The subtitle is the working directory when it differs from the title. Its
  tooltip shows the full path.
- The window title stays the session name; the pane title is never the window
  title.

### Pane focus veil

- `PaneFocusVeil` is a layer-backed `NSView` placed above the pane's header
  and content. Its fill is `Focus.veil`.
- It draws at `Focus.inactiveDim` only when Dim inactive panes is on, two or
  more panes are visible and this pane is not the focused one. A focused, a
  single and a zoomed pane have no veil.
- It animates with `Motion.focus`; Reduce Motion sets it immediately.
- `hitTest(_:)` returns nil, so the terminal keeps every click, drag and the
  I-beam pointer. It is never an accessibility element.

### Splits

- One `NSSplitView` per split in the daemon's tree; its divider is the
  `Space.paneGap` between cards. Nothing is drawn in it, at rest or on hover.
- Every split owns one ratio. A nested split never borrows its parent's or a
  sibling's ratio, so dragging one column's row divider leaves the other
  column's row divider where it was. A parent resize scales the nested divider
  with the parent's size but does not change the nested ratio.
- AppKit owns the drag, the resize cursor and the splitter's accessibility.
  The model ratio follows the divider and is reported to the daemon through
  the same coalescing path as the pane sizes.
- Collapsing a subview by double-clicking a divider is disabled; panes close
  through the header or the menu.
- A zoomed pane is moved into a full-size host above the split tree, so its
  card keeps one frame and the other panes stay laid out underneath.

### Terminal

- SF Mono 12 (`NSFont.monospacedSystemFont`), stored as
  `terminal.font.family = ""` and listed as "SF Mono" at the top of the font
  picker, then installed fixed-pitch families, each drawn in its own face. A
  family the user chose wins. `terminal.font.weight` selects the regular
  face's weight (Light, Regular or Medium); bold steps one heavier. Cell width
  is the `0` advance rounded to a whole backing pixel, so glyphs keep the
  face's tracking.
- Cell height is ascent + descent + leading rounded to the nearest backing
  pixel; rows and columns share an edge with no gap or seam. Baselines snap to
  the backing grid, so a glyph is rasterized at phase 0 and sampled 1:1 from
  the atlas.
- 256-colour, truecolour, reverse-video and default-background cells paint the
  full cell box behind the text; an erase that carries a background colour
  keeps its fill, and a default-background cell leaves the paper. The text is
  never dimmed by the paper.
- The terminal paper follows the pane focus rules: `Surface.paneFocused` when
  the pane is focused, `Surface.pane` when it is not, drawn at
  `Surface.paneGlassAlpha` over the system material in Glass and opaque in
  Paper. The header and the grid read as one surface. A card sets the paper
  through `TerminalView.surfaceColor`: nil keeps the theme, the colour's alpha
  lets the material show, and text, ANSI, cursor and selection colours never
  change.
- Text `labelColor`; each cell colour resolves for the current appearance.
  The dark paper, selection and ANSI palette take the one `Tone` step and keep
  `Tone.minimumTextContrast`; the light palette is unchanged.
- 10 pt horizontal padding, 6 pt below the header, no card inset.
- Selection is drawn **behind** the glyphs, with
  `selectedTextBackgroundColor` when the window is key and
  `unemphasizedSelectedTextBackgroundColor` when it isn't. Find highlight =
  accent @ 0.25, still above the text.
- Cursor: a block in the text colour with the glyph under it in the
  background colour. `terminal.cursor.color = "accent"` uses the accent
  instead. A hollow block when the pane isn't focused or the window isn't
  key, and an unfocused cursor never blinks. Blinks by default
  (`terminal.cursor.blink`) on the system's insertion-point on and off
  periods, falling back to half a second; a program's blink or steady choice
  wins. The blink repaints only the cursor cell.
- Pointer: an I-beam over the grid; an arrow while the program has mouse
  reporting on; a pointing hand over ⌘-hovered links; hidden while typing
  until the mouse moves (`terminal.mouse.hideWhileTyping`, default on).
- Scrolling: the trackpad and mouse wheel move the scrollback through the
  pane's scroll model, and typing returns to the live bottom. The grid draws
  no scrollbar, thumb or overlay indicator. A program that turns mouse
  reporting on receives the wheel instead.

### Remote

- File › Add Remote Host… opens a compact quick-connect panel anchored to the
  key window or the focused pane's top. It is not a form sheet and not a
  multi-step wizard.
- The panel is `QuickConnect.width` (320) wide with `Space.m` padding on every
  side. Its outer corner radius is concentric with the field: the field's real
  fitting height divided by two, plus the padding. It uses `GlassSurface` with
  continuous corners, so it stays a squircle at every text size.
- One native `NSSearchField`, `controlSize = .large` and
  `focusRingType = .none`, with the placeholder `user@host or a saved host`.
  It keeps the system bezel and the magnifier. It accepts `user@host`,
  `user@host:port`, `ssh://user@host` (with an optional port) and a saved host
  name. The field is the first responder and the only text control.
- With nothing typed, one centred line in `Font.callout` and
  `secondaryLabelColor` says `Type an SSH destination, like user@host:22`,
  with `Space.m` above and below.
- For a valid destination the first row is `SSH to “<destination>”`. Below it
  come the saved hosts whose name or destination contains the typed text,
  case-insensitively, at most five. A saved row shows its name and, in
  secondary text on the same line, `saved`. When the text does not parse, one
  quiet line replaces every row: `Not an SSH destination. Use user@host or
  ssh://user@host:port`.
- Rows are one line, `Height.quickConnectRow` (28), with `Space.l` text inset.
  The highlight radius is concentric with the field: the field height divided
  by two. The selected row shows the `return` symbol in `secondaryLabelColor`
  at the row font's size. It fills with `Fill.selected`; the accent colour is
  never used. Each row has a tracking area, and hovering moves the selection
  under the pointer as a macOS menu does. Click activates; Up and Down move;
  Return connects; Escape and clicking away dismiss.
- The menu bar's File › Sessions submenu replaces the title-bar device control.
  It lists every machine and its sessions, offers Connect or Disconnect, then
  Saved Hosts and Add Remote Host…. The panel orders out on connect, the host
  is saved in `machines.toml` and the window appears only once SSH connects.
- A failed connection shows the Connection toast in the window it was started
  from; no window opens. A changed host key or a rejected login stops there.
- There is no listener, account, relay, pairing, Tailscale or web client.

### Overlays (find, failure, undo, status)

- `GlassSurface`, which uses `NSGlassEffectView` on macOS 26+ and
  `NSVisualEffectView(.popover)` below.
- Radius `Radius.overlay`. No hand-made shadow, rim or border.
- Toast: 32 pt tall, 13 pt message, 11 pt countdown.

### Connection toast

- A remote window stays off screen until its session reports connected. While
  SSH opens, the window the action started from shows `Connecting to <host>…`
  with a native small spinner. On success the toast closes and the remote
  window comes forward. On failure the hidden window is released and the same
  window shows the failure in place.
- Composed from system views only: `GlassSurface` + `NSStackView` +
  `NSImageView` + `NSTextField` + `NSButton`. No custom `NSView`.
- Capsule shape: radius is half the fitting height. Padding is `Space.l` (12)
  horizontally and `Space.m` (8) vertically. The width grows to
  `Toast.maxWidth` (480); the subtitle truncates at its tail and keeps the
  full text in its tooltip and accessibility value.
- Leading to trailing: `exclamationmark.triangle.fill` in `secondaryLabelColor`
  at `Icon.toast` (16); a vertical stack with `Can't reach <host>` in
  `Font.headline` over the real reason in `Font.callout` and
  `secondaryLabelColor`; a bordered `Retry` button (`bezelStyle = .push`,
  `controlSize = .regular`, `borderShape = .capsule` on macOS 26 and later);
  and a borderless circular close button with `xmark`, which fills with
  `Fill.hover` under the pointer.
- Known SSH causes become one plain sentence each; unknown text passes through.
  A failure toast never dismisses itself.
- Placement is the anchor window's content: trailing and bottom `Space.l`,
  above the panes and below sheets. Up to three stack upward with `Space.m`
  gaps, the oldest dismissed first; a newer toast for the same host replaces
  the older one.
- Retry reconnects in place and the warning glyph becomes a spinner. Close and
  Escape dismiss the toast while focus is inside it. The toast is an
  accessibility group labelled with the title, its buttons are labelled, and a
  failure posts an announcement with the title and the reason.
- It fades and slides in with `Motion.focus`; Reduce Motion fades only.

### Command palette

- Borderless `NSPanel`: `isOpaque = false`, `backgroundColor = .clear`,
  `hasShadow = true`, `level = .floating`, `hidesOnDeactivate = true`.
- Content is a `GlassSurface`, radius `Radius.palette`.
- Anchored to the window's top centre, 60 pt below the titlebar.
- Search: `NSSearchField`, default size, capsule.
- Rows: 28 pt, 13 pt single line, right-aligned glyph shortcut, `›` for
  submenus. No category column, no subtitles, no 44 pt rows.
- Footer: 11 pt keycap hints.
- Menu name: "Command Palette…" (not "Finder").

### Settings

- `SettingsWindowController` (AppKit) owns the window.
  - Style mask `[.titled, .closable, .fullSizeContentView]`. There is no
    minimise or zoom, so AppKit dims them, as HIG settings.md requires.
  - `toolbarStyle = .unified`, frame autosave, centred on first open.
  - The window buttons, the navigation controls and the pane title share one
    toolbar row. The title is shown once, in the toolbar, and follows the pane.
  - Content size `Size.settingsWindow` (900 × 720); the minimum is
    `Size.settingsWindowMinimum` (820 × 600). A saved frame still restores.
  - Content is `NSHostingController(rootView: SettingsView)` with
    `sceneBridgingOptions` for toolbars and title.
  - There is no SwiftUI `Settings` scene.
- The toolbar's navigation item is one `ControlGroup` with Back and Forward,
  `.controlGroupStyle(.navigation)` and ⌘[ / ⌘]. macOS 26 draws the pair in one
  glass capsule; earlier systems draw the same native group. Back and Forward
  keep the pane history.
- `NavigationSplitView` with `List(.sidebar)`, `.toolbar(removing: .sidebarToggle)`,
  `Size.settingsSidebar` (220) as the fixed width, and
  `.searchable(placement: .sidebar, prompt: "Find a setting")`. The search
  filters the sidebar rows and the pane controls as the user types.
- The first sidebar row is the Server status row. It carries a
  `Size.settingsStatusTile` (28) rounded-square symbol tile in the Server tint,
  the title, and the live daemon state below in `Font.caption1` and
  `textSecondary`: Running, Starting…, Not running or Version mismatch. It
  observes the same `DaemonStatusModel` the Server pane shows, never a fixed
  string. Selecting it opens the Server pane, so Server is not repeated in the
  groups below.
- Sidebar rows below it carry a `Size.settingsTile` (20) rounded-square symbol
  tile in one of the `Color.settingsTile*` category tints, with the section's
  SF Symbol at `Icon.settingsTile` (11) semibold, then the title in `body` on a
  `Height.settingsRow` (32) row. Groups are separated by spacing and have no
  headings.
- The selected row is filled with one grey rounded `Color.settingsSelection`
  (`unemphasizedSelectedContentBackgroundColor`) at `Radius.control`, never
  the blue `selectedContentBackgroundColor`, and it has no border, focus ring
  or second highlight. Hover uses `Fill.hover` only on an unselected row.
- There is no detail header. Content is native grouped cards: a section title
  outside the card, the system card, separators between rows, a row title with
  an optional one-line description below it (`SettingsRowLabel` or a two-`Text`
  `LabeledContent` label), controls at the trailing edge, and a footnote under
  the card in `Font.caption1` and `textSecondary`. A section heading never
  repeats its pane's title. Build the cards and rows from the grouped
  `Form`/`List` and system row views; do not draw a card with a custom view.
- Panes, in order: Server/status, General, Remote Hosts, Interface, Themes,
  Terminal, Shortcuts, Notifications, Developer. Server leads because it
  describes the machine that runs every other section.
  - General: app summary, the real update state and Check Now, and Show window
    on launch.
  - Interface: Dim inactive panes, Pane material (Glass/Paper; Reduce
    Transparency forces Paper and disables the control with a footnote),
    Pane header controls, and Restore window size and position.
  - Themes: one Appearance control (System, Light, Dark) with a preview of the
    effective palette. Appearance is not duplicated in Interface, the View
    menu or anywhere else.
  - Terminal: the font picker (SF Mono first, then installed fixed-pitch
    families, each drawn in its own face), font size, font weight, cursor
    colour, Blink cursor, Hide pointer while typing, Copy on selection, Save
    terminal history. The preview uses the effective palette, face, size,
    weight and cursor colour.
  - Shortcuts: a search field, grouped rows as
    `LabeledContent(action) { recorder }`, "None" in secondary text for an
    unbound action, click to record, Escape cancels, Delete clears, a
    restore-defaults action and conflict rejection.
  - Notifications: only the real system-notification permission and the
    finished-command alert behaviour. Show the real state and a link to System
    Settings; do not add fake position, sound or badge controls.
  - Remote Hosts: a globe empty state with one caption and Add Remote Host…,
    then saved SSH host rows with a status dot, host, user, key path and
    connect/remove, and an SSH agent section that says the system agent and
    key files are used. Adding opens the quick-connect panel.
  - Developer: developer mode, the config file location and open action, the
    daemon socket and status/log, a diagnostics summary and the real
    experimental flags. This build has none, so the pane says so.
  - Server/status: the local daemon's running state, version, socket, start
    time, copy-socket and open-log actions. It has no start, stop or restart:
    stopping the daemon ends the owner's sessions.
- Do not add Integrations, iOS/iPadOS, Tailscale, device pairing or a web
  client. Every control reads and writes `config.toml` or opens a system
  panel, and a change applies live.
- Empty states: SF Symbol 28 pt, headline, one caption, one capsule button.

### Sheets

- `NSViewController` in a sheet; standard `NSGridView` form; no colon labels;
  `Cancel` left of the default button, right-aligned; Enter default, Escape
  cancel.

### About

- The stock about panel, showing the bundle's icon.

### Menus and shortcuts

- The app runs on the AppKit lifecycle. `MainMenuBuilder` sets
  `NSApp.mainMenu` once, in `applicationWillFinishLaunching`, and sets
  `servicesMenu`, `windowsMenu` and `helpMenu`. There is no SwiftUI `App` or
  scene.
- Order: app menu, File, Edit, View, Window, Help.
  - App menu: About daVinci, Check for Updates…, a Settings submenu
    (Settings… ⌘, then General, Interface, Themes, Terminal, Shortcuts,
    Notifications, Remote Hosts and Developer), then Services, Hide ⌘H,
    Hide Others ⌥⌘H, Show All and Quit ⌘Q.
  - File: New Session ⌘N, New Window ⇧⌘N, Add Remote Host…, Go to Directory…
    ⇧⌘O, the Sessions list (Session 1–9 on ⌘1–⌘9), Next Session ⌃⇥,
    Previous Session ⌃⇧⇥, First Session, Last Session, Rename Session…,
    Close Session ⇧⌘W, Close Pane ⌥⌘W, Close Window ⌘W and Reopen Closed
    Pane ⇧⌘T.
  - Edit: Undo ⌘Z and Redo ⇧⌘Z; Cut, Copy ⌘C, Paste ⌘V and Select All ⌘A; a
    Find submenu with Find… ⌘F, Find Next ⌘G, Find Previous ⇧⌘G and Use
    Selection for Find ⌘E.
  - View: Command Palette… ⌘K, Split Right ⌘D, Split Down ⇧⌘D, Split Left,
    Split Up, Zoom Pane ⇧⏎, Equalize Panes ⌃⌘=, a Panes submenu of focus and
    divider commands, Bigger ⌘=, Smaller ⌘−, Actual Size ⌘0, Scroll to Top
    ⌘↑, Scroll to Bottom ⌘↓, Scroll Page Up ⌥⇞, Scroll Page Down ⌥⇟, Dim
    Inactive Panes, Use Glass Panes, Always Show Pane Header Controls and
    Enter Full Screen ⌃⌘F. **No Appearance submenu.**
  - Window: Minimize ⌘M, Zoom, Show Main Window, Next Window ⌘`, Previous
    Window ⇧⌘`, Minimize All, the Hidden Windows submenu and Bring All to
    Front. AppKit appends the window list.
  - Help: daVinci Help ⇧⌘/, Keyboard Shortcuts and Diagnostics.
- The shortcut catalogue covers every real command: at least **80 actions**
  in the groups App, Window, Sessions, Panes, View, Terminal, Settings, Remote
  and Help. Every action has a menu item in the menu where it belongs and a
  catalogue row. Defaults are unique across the catalogue.
- Every command item carries its action's raw value as its identifier, so
  `MainMenuBuilder.applyShortcuts` can set its key equivalent from
  `ShortcutRegistry` at install and after every config reload. A recorded
  binding wins. An unbound action shows "None" in the catalogue and no chord
  in its menu item, and returns the key to the program. Do not create an
  action with no handler.
- `shortcut.go-to-directory` defaults to ⇧⌘O because ⇧⌘G is Find Previous.
  `shortcut.new-tab` and the `shortcut.find-*` actions follow the standard
  shortcuts in HIG keyboards. An explicit `config.toml` value always wins.
- On macOS 26 and later, the app's own command items carry SF Symbols; the
  standard items keep the system's icons.


## 4. Banned patterns

These are banned. `scripts/design-lint` catches the mechanical ones; the rest
are review blockers. Violations that predate the lint are listed in
`scripts/design-lint.baseline`; a change that fixes one removes its line with
`scripts/design-lint --update-baseline`, and no change adds a baseline line
without review. When the baseline is empty, delete it.

- `NSColor.separatorColor.withAlphaComponent(...)` in chrome.
- `NSColor(white:` / `NSColor(srgbRed:` in chrome outside `DesignTokens`.
- `systemFont(ofSize:` / `monospacedSystemFont(ofSize:` outside
  `DesignTokens` and `TerminalTheme`.
- `layer?.borderWidth` outside `DesignTokens`.
- `NSBezierPath` / `NSGradient` / `NSShadow` outside the terminal renderer.
- `NSPanel(styleMask: [.titled` for a palette/popover.
- `TextField` for a shortcut.
- A new `NSView` subclass without a recipe in this file and a baseline line
  added in the same change. Prefer composing system views.
- Moving, re-parenting, hiding, removing or frame-nudging an AppKit-owned view
  (standard window buttons, title-bar container, toolbar internals).
- Looking up a view by class name (`className`, `NSStringFromClass`) or
  reading private keys (`value(forKey: "_…")`).
- Hand-drawn glass, gradients, rims, highlights or shadows on a pane, card or
  header capsule; Liquid Glass on the header capsule or behind terminal text.
- A Settings selected row in the accent blue; fixed or gradient sidebar tiles;
  a settings control that does not read and write a real config key.
- A command without a handler, or a command missing from the shortcut
  catalogue.
- A hardcoded `Terminal`, shell name or host name in chrome.


## 5. Accessibility and appearance matrix

Every UI change is checked in:

- Light and dark.
- Increase Contrast.
- Reduce Motion.
- Reduce Transparency, including the Glass → Paper fallback.
- 1× and 2×.
- VoiceOver: role, label, value, focus order.
- Full screen and split screen.


## 6. Verification

- `scripts/design-lint` — banned patterns and token usage. `scripts/check`
  runs it.
- `scripts/design-shot` — builds the test binary, runs the offscreen design
  mode and sorts the PNGs for a UI PR into
  `.context/design-shots/<branch>/light`, `/dark` and `/fullscreen`.
- `davinci-app-test --design` — renders the window, the focused and unfocused
  pane card (with its header), the palette and the Settings shell offscreen at
  2× and asserts:
  - the focused paper differs from the unfocused paper, and the focused pane's
    terminal background is not the same flat fill;
  - the pane edge is one uniform separator hairline with Increase Contrast and
    absent at rest;
  - the header is 35 pt with a 13 pt medium title and a 13 pt regular path;
  - the header's native activity spinner shows while the program is busy,
    hides when idle and never moves the title;
  - the header capsule is 26 pt with 13 pt symbols, visible on the focused
    pane and on hover, and filled with the header-control tokens;
  - Settings uses the 220 pt sidebar, 32 pt rows, 20 pt tiles, the unified
    toolbar's Back/Forward group, the live Server status row, and the grey
    `Color.settingsSelection` with no accent hue.
- `scripts/design-ax` — launches the dev bundle and checks the live window
  through the Accessibility tree: the standard window and its buttons, their
  owner and hit areas, the first pane's titlebar band and clearance, the menu
  bar and its File, Edit, View and Settings items, minimise and full screen,
  and with `--click` the split control, a header drag and the title-bar
  double-click preference. It also opens File › Add Remote Host…, confirms the
  quick-connect field has focus, types a host, checks the SSH row appears
  and that Escape dismisses the panel. Offscreen renders cannot show glass,
  title bars or window buttons because WindowServer composites them, which is
  why this check exists. It needs Accessibility permission, so it is not part
  of `scripts/check`.

A PR that changes chrome without these artefacts is not ready.
