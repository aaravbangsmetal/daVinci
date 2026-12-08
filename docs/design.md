# Design

The UI contract for the macOS app: surfaces, metrics, type, materials and
motion. A UI change that does not follow it is not ready. The values live in
[`DesignTokens.swift`](../macos/Sources/DaVinciKit/Design/DesignTokens.swift);
[`scripts/design-lint`](../scripts/design-lint) enforces the banned patterns.
The reasons are recorded in [decisions](decisions.md) D34–D36.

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
4. **Depth comes from materials, not lines.** The window base is a system
   material behind the window, so it takes the wallpaper tint and goes quiet
   when the window is inactive. Panes are the terminal paper on top of it.
   Hover and pressed states use the system fills (`quaternarySystemFill`,
   `tertiarySystemFill`). A pane edge appears only with Increase Contrast.
5. **Concentric corners.** On macOS 27 and later a pane card asks AppKit for a
   container-concentric radius with `Radius.pane` as the minimum. Earlier
   systems use `Radius.pane`.
6. **Semantic colours only.** `labelColor`, `secondaryLabelColor`,
   `separatorColor` (never re-alpha'd), `controlAccentColor`,
   `selectedContentBackgroundColor`. No `NSColor(white:alpha:)` in chrome.
7. **Dynamic colours stay dynamic.** Never take `.cgColor` of a dynamic
   `NSColor` outside `effectiveAppearance.performAsCurrentDrawingAppearance`.
8. **Glass is the functional layer.** Floating controls and overlays use
   `NSGlassEffectView` with its `contentView` set, through `GlassSurface`.
   Glass is never a sibling behind content and never sits under terminal text.
   Below macOS 26 the same surfaces use `NSVisualEffectView` with a semantic
   material. No hand-built glass, gradients, rims or shadows.
9. **No decorative colour.** Colour comes from the accent, program icons, and
   terminal content. Chrome is monochrome.
10. **Motion is quiet.** 0.15–0.25 s, ease in/out. No scaling from 0.92, no
    springs on structural changes. Reduce Motion disables all of it.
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
14. **Focus is always visible.** When two or more panes are visible, unfocused
    panes dim by `Focus.inactiveDim` (setting "Dim inactive panes", on by
    default) and their cursor is a hollow block. When the window isn't key,
    every cursor is hollow.
15. **Menus own commands.** Every command has a menu item that shows its
    current shortcut. Key handling ahead of the menus is limited to keys the
    terminal must receive first.


## 2. Tokens

### Surfaces

Chrome uses the system surface colours, so light and dark, Increase Contrast,
the accent and key-window state apply without a token per appearance.

| Token | Colour | Use |
|---|---|---|
| `Surface.window` | `NSColor.windowBackgroundColor` | window edge and the gap between panes |
| `Surface.pane` | `NSColor.textBackgroundColor` | a pane card before its program supplies a paper colour |
| `Surface.overlay` | `NSColor.windowBackgroundColor` | popover/panel base |
| `Fill.hover` | `NSColor.quaternarySystemFill` | hover |
| `Fill.pressed` | `NSColor.tertiarySystemFill` | pressed |
| `Surface.translucentPaneAlpha` | 0.82 | pane paper over the window material when Translucent panes is on |

The terminal's own palette supplies the pane paper, so the header and the grid
read as one surface.

### Glass

Glass is the functional layer, so it has a fallback material and shape
tokens rather than a colour of its own.

| Token | Value | Use |
|---|---|---|
| `Glass.fallbackMaterial` | `NSVisualEffectView.Material.popover` | the pre-26 material behind the same content |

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
| `mono` | `monospacedSystemFont(13)` | terminal, key glyphs |

### Spacing

`2, 4, 6, 8, 9, 12, 16, 20, 24, 32`. Standard gap is **8**.
Pane inset from the window: **8**. Gap between panes: **8**, the same as the
inset and the split divider.
Pane inner padding: **10** at the sides and bottom; **6** below the header.
Full screen drops the pane inset to **0**.
`Space.afterWindowButtons` is 10, the same as the header padding: the gap
between the zoom button and the first header's content, so the buttons and
the header read as one row.

### Radii

| Token | Value |
|---|---|
| `control` | 6 |
| `pane` | 10 |
| `overlay` | 12 |
| `palette` | 14 |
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

### Sizes

| Token | Value | Use |
|---|---|---|
| `settingsWindow` | 720 × 520 | Settings window content size |
| `settingsSidebar` | 215 | Settings sidebar width, fixed |

### Pane header

| Token | Value | Use |
|---|---|---|
| `Space.panePadding` | 10 | leading and trailing inset |
| `Space.titleToPath` | 6 | title to path |
| `Space.s` | 6 | text to the control cluster |
| `Space.headerControls` | 4 | between the header controls |
| `Space.afterWindowButtons` | 10 | zoom button's trailing edge to the first header's content |
| `Height.paneControl` | 24 | square control box |
| `Height.paneHeader` | 35 | header row; the window buttons are centred on it |

### Lines and alpha

| Token | Value | Use |
|---|---|---|
| `Line.paneEdge` | 0.5 | pane hairline in `separatorColor` |

### Focus

| Token | Value | Use |
|---|---|---|
| `Focus.inactiveDim` | 0.2 | veil alpha over an unfocused pane |
| `Focus.veil` | dynamic `NSColor(name:)`: `.black` in dark, `.white` in light | dimming layer over unfocused content and header |

### Icons

| Token | Value | Use |
|---|---|---|
| `Icon.sidebar` | 16 | sidebar symbol |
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
  hides or re-parents them.
- There is no toolbar: the standard title bar stays above the panes and the
  first pane header's content row follows the buttons' measured centre
  line. Its text starts `Space.afterWindowButtons` after the zoom button's
  trailing edge. Both values come from the buttons' real frames, recomputed
  on resize, full screen and appearance changes. On the current system the
  buttons centre 16 pt below the window top and the leading header starts
  10 pt after the zoom button. The method is recorded in D36.
- Only top-row headers act as the title bar. Dragging their empty area moves
  the window. Double-clicking it does what System Settings › Desktop & Dock ›
  "Double-click a window's title bar to" says (`AppleActionOnDoubleClick`:
  Maximize → zoom, Minimize → miniaturize, Do Nothing → nothing). Pane zoom
  lives on the header's More menu and View › Zoom Pane.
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
  Go to Directory…, Open Session ▸, Rename Session…, Close Session.
- The Open Session submenu is rebuilt in `menuNeedsUpdate`; no polling.
- Names are lowercase letters only, one word, unique, and stored against the
  daemon tab id. Rename validates before it writes.
- There is no tab strip, tab bar or tab menu item anywhere.

### Panes

- Cards are the terminal paper on the window material. Outer inset
  `Space.paneInset`; gaps `Space.paneGap`, equal to the inset; full screen 0.
- No hairline at rest. With Increase Contrast, one `separatorColor` edge of
  `Line.paneEdge`.
- Corners follow rule 5, with continuous curve.
- Header `Height.paneHeader`, same fill as the pane, no separator, **no
  program icon**.
  - The title is the program name in the body text style, medium weight,
    `labelColor`, truncated at its tail.
  - The path follows `Space.titleToPath` later, in the body style and
    `secondaryLabelColor`, truncated in the middle. Its tooltip shows the
    full path.
  - Title, path and the control cluster use Auto Layout inside the header,
    so the text truncates before it can touch the controls. The header view
    itself stays frame-placed by the card.
- Controls: Split Right, Split Down and Close, plus a More pull-down
  (`ellipsis`) holding Zoom Pane (checked when zoomed) and New Window.
  - Symbol buttons at small control size and small symbol scale;
    `borderShape = .circle` on macOS 26; `tertiaryLabelColor` at rest,
    `secondaryLabelColor` on hover; spacing `Space.headerControls`.
  - Each control carries an accessibility label and a tooltip with its
    bound shortcut from the shortcut registry.
  - On macOS 26 the cluster sits in one `GlassSurface` capsule with the
    radius of half the control height. Earlier systems show the cluster
    alone.
  - Visible on the focused pane and on hover; fades with `Motion.focus`,
    instantly with Reduce Motion.
- Focus follows rule 14. Unfocused panes get a `Focus.veil` at
  `Focus.inactiveDim` over the content and header, animated with
  `Motion.focus`. The veil ignores the mouse. The focused pane is never
  dimmed. A single visible pane is never dimmed.
- "Translucent panes" (off by default): the paper is drawn at
  `Surface.translucentPaneAlpha` over the window material, text stays opaque,
  and it is off while Reduce Transparency is on.
- Minimum pane size must fit chrome: header 35 + gap 6 + a row + padding = **80**.
- The pane token metrics live in `DesignTokens.Space`, `Radius.pane` and
  `Height.paneHeader`; the app installs them into the workspace at launch.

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
- AppKit owns the drag, the resize cursor and the splitter's accessibility.
  The model ratio follows the divider and is reported to the daemon through
  the same coalescing path as the pane sizes.
- Collapsing a subview by double-clicking a divider is disabled; panes close
  through the header or the menu.
- A zoomed pane is moved into a full-size host above the split tree, so its
  card keeps one frame and the other panes stay laid out underneath.

### Terminal

- SF Mono 13 (`NSFont.monospacedSystemFont`), listed as "SF Mono" (stored
  value `""`) at the top of the font picker; cell width is the `0` advance
  rounded to a whole backing pixel, so glyphs keep the face's tracking.
- Cell height is ascent + descent + leading rounded up to a backing pixel;
  rows and columns share an edge with no gap or seam.
- Text `labelColor`, background `textBackgroundColor`; each resolves for the
  current appearance.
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

### Overlays (find, failure, undo, status)

- `GlassSurface`, which uses `NSGlassEffectView` on macOS 26+ and
  `NSVisualEffectView(.popover)` below.
- Radius `Radius.overlay`. No hand-made shadow, rim or border.
- Toast: 32 pt tall, 13 pt message, 11 pt countdown.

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
  - The title follows the pane, and the window restores the last pane.
  - Content size `Size.settingsWindow` (720 × 520).
  - Content is `NSHostingController(rootView: SettingsView)` with
    `sceneBridgingOptions` for toolbars and title.
  - There is no SwiftUI `Settings` scene.
- `NavigationSplitView` with `List(.sidebar)`, `.toolbar(removing: .sidebarToggle)`,
  `Size.settingsSidebar` as the fixed width, and `.searchable` at the top of
  the sidebar. Panes are `Form(.grouped)` and scroll.
- Sidebar groups carry no headings: General, Interface, Themes, Terminal;
  Shortcuts, Notifications, Remote Hosts; Developer. Rows are
  `Label(title, systemImage:)`: monochrome symbols in the accent colour, no
  tiles, no gradients, even gaps between groups.
- Appearance is one control: Themes › Appearance (System, Light, Dark) with a
  preview of the effective palette. It is not duplicated in Interface or the
  View menu.
- Shortcuts: rows are `LabeledContent(action) { recorder }`, filtered by the
  window's search, which also filters the sidebar. Unbound rows show "None"
  in secondary text. Click to record, Escape cancels, Delete clears.
- Terminal: the font picker lists "SF Mono" (stored value `""`) first, then
  installed fixed-pitch families, each drawn in its own face. Cursor colour,
  Blink cursor and Hide pointer while typing are controls. The preview uses
  the terminal palette for the effective appearance, the selected face and
  size, and a cursor cell in the configured colour.
- Interface: "Dim inactive panes" and "Translucent panes" toggles. The second
  is disabled, with a footnote, while Reduce Transparency is on.
- Every control reads and writes `config.toml` or opens a system panel, and a
  change applies live.
- Empty states: SF Symbol 28 pt, headline, one caption, one capsule button.

### Sheets

- `NSViewController` in a sheet; standard `NSGridView` form; no colon labels;
  `Cancel` left of the default button, right-aligned; Enter default, Escape
  cancel.

### About

- The stock about panel, showing the bundle's icon.

### Menus

- The app runs on the AppKit lifecycle. `MainMenuBuilder` sets
  `NSApp.mainMenu` once, in `applicationWillFinishLaunching`, and sets
  `servicesMenu`, `windowsMenu` and `helpMenu`. There is no SwiftUI `App` or
  scene.
- Order: app menu, File, Edit, View, Window, Help.
  - App menu: About daVinci, Check for Updates…, Settings… ⌘, then Services,
    Hide, Hide Others, Show All and Quit.
  - File: New Session ⌘N, New Window ⇧⌘N, Add Remote Host…, Go to Directory…
    ⇧⌘O, the Open Session list, Next Session ⌃⇥, Previous Session ⌃⇧⇥,
    Rename Session…, Close Session ⇧⌘W, Close Pane ⌥⌘W, Close Window ⌘W and
    Reopen Closed Pane ⇧⌘T.
  - Edit: Undo ⌘Z and Redo ⇧⌘Z; Cut, Copy, Paste and Select All; a Find
    submenu with Find… ⌘F, Find Next ⌘G, Find Previous ⇧⌘G and Use Selection
    for Find ⌘E.
  - View: Command Palette… ⌘K, Split Right ⌘D, Split Down ⇧⌘D, Zoom Pane ⇧⏎,
    Equalize Panes ⌃⌘=, a Panes submenu of focus and divider commands,
    Bigger ⌘=, Smaller ⌘−, Actual Size ⌘0 and Enter Full Screen ⌃⌘F. **No
    Appearance submenu.**
  - Window: Minimize ⌘M, Zoom, the Hidden Windows submenu and Bring All to
    Front. AppKit appends the window list.
  - Help.
- Every command item carries its action's raw value as its identifier, so
  `MainMenuBuilder.applyShortcuts` can set its key equivalent from
  `ShortcutRegistry` at install and after every config reload. An unbound
  action shows no chord and returns the key to the program.
- `shortcut.go-to-directory` defaults to ⇧⌘O because ⇧⌘G is Find Previous.
  `shortcut.new-tab` and the `shortcut.find-*` actions follow the standard
  shortcuts in HIG keyboards. An explicit `config.toml` value always wins.
- On macOS 26 and later, the app's own command items carry SF Symbols; the
  standard items keep the system's icons.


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
- Moving, re-parenting, hiding or removing an AppKit-owned view (standard
  window buttons, title-bar container, toolbar internals).
- Looking up a view by class name (`className`, `NSStringFromClass`) or
  reading private keys (`value(forKey: "_…")`).


## 5. Accessibility and appearance matrix

Every UI change is checked in:

- Light and dark.
- Increase Contrast.
- Reduce Motion.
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
  pane card (with its header) and the palette offscreen at 2× and asserts:
  - the pane edge is one uniform separator hairline;
  - focused and unfocused cards share one flat fill;
  - the header is 35 pt with a 13 pt medium title and a 13 pt regular path;
  - controls are visible on the focused pane and hidden otherwise;
  - the window capture shows the standard buttons on the first header row,
    centred on it, with the title starting after them.
- `scripts/design-ax` — launches the dev bundle and checks the live window
  through the Accessibility tree: the standard window and its buttons, their
  owner and hit areas, the first header's alignment and clearance, the menu
  bar and its File, Edit, View and Settings items, minimise and full screen,
  and with `--click` the split control, a header drag and the title-bar
  double-click preference. Offscreen renders cannot show glass, title bars or
  window buttons because WindowServer composites them, which is why this
  check exists. It needs Accessibility permission, so it is not part of
  `scripts/check`.

A PR that changes chrome without these artefacts is not ready.
