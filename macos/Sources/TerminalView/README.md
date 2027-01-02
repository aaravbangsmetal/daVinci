# TerminalView

The CoreText reference renderer for P7.1. It draws one acquired mirror frame
into an AppKit view. Correctness comes first: P8.3 compares its Metal output
against this path, so a style, wide-cell, cursor, alternate-screen or
scrollback change must update the fixtures in the same change.

## Shape

- `TerminalFrame` is the immutable frame the view needs: columns, rows,
  screen mode, restored history, the live screen, a scrollback offset and a
  cursor. `resolve()` clips or pads rows to the viewport and maps the cursor
  through scrollback.
- `CoreTextTerminalRenderer` turns a frame into a `TerminalRenderPlan`
  (backgrounds, decorations, shaped runs and cursor geometry) and draws that
  plan with CoreText. Splitting plan and draw keeps fixture tests independent
  of a display and of font rasterization details.
- `TerminalView` asks its `TerminalFrameSource` for one frame per AppKit draw,
  draws it, and releases it. It never queues frames. It plans the frame once
  and passes the same plan to the draw step; `planBuilds` counts the work.
- Selection bands are passed to the draw step and painted before the glyphs,
  with `selectedTextBackgroundColor` in a key window and
  `unemphasizedSelectedTextBackgroundColor` otherwise. Glyph colours never
  change. The find highlight is still drawn after the text.
- The cursor is a block in the foreground colour by default, or the theme's
  cursor colour (the system accent in the default theme) when
  `terminal.cursor.color = "accent"`. Its glyph is drawn in the
  background colour. A pane without focus, or a window that isn't key, shows
  the program's shape replaced by a hollow block, and never blinks. A focused
  cursor blinks when `terminal.cursor.blink` is on, unless the program asked
  for a steady shape. The on and off periods come from the system's
  insertion-point defaults, falling back to
  `TerminalTheme.cursorBlinkFallback`; typing or moving the cursor restarts
  the visible phase. Only the cursor cell is repainted for a blink.
- `resetCursorRects` gives the grid an I-beam, an arrow while the program
  receives mouse reports, and a pointing hand over a Command-hovered link.
  It leaves out every `TerminalCursorCover` in the window and every visible
  subview (the find bar), so chrome over the grid keeps the arrow.
- The hover preview uses the caption text style and a semantic panel
  background, so it follows the appearance and carries no literal font size.

## P8.3 instanced draw

`DrawList.swift`, `InstancedDrawPlanner.swift` and `MetalTerminalRenderer.swift`
turn the reference plan into instanced quads:

- `DrawList` is an ordered list of quads for backgrounds, glyphs, decorations,
  cursor, selection and images. Coordinates are top-left, y-down points; the
  planner flips the reference plan's y-up rectangles once.
- `InstancedDrawPlanner` caches each row's quads by `DrawRowKey`
  (screen + source row). A row rebuilds only when its cells, cursor, or an
  intersecting selection or image change, so scrolling moves identities with
  the text instead of reusing a stale window index.
- ASCII runs take a per-glyph fast path. Other runs are shaped by P8.1; a run
  under the cursor is split before, at and after the cursor cell so a
  ligature cannot swallow it.
- `MetalTerminalRenderer` uploads every live P8.2 atlas page as one texture.
  Encoding walks the ordered instances and issues one instanced draw per
  untextured run or atlas page, preserving order without a texture array.
  `render` reads an offscreen BGRA frame for the pixel comparison.

`DrawChecks` proves the row cache, the ASCII fast path, the cursor split and a
pixel comparison against the P7.1 reference at 1x and 2x. The tolerance is a
mean absolute error of at most 2.5% and at least 97.5% of pixels within 64/255
per channel; CoreText's subpixel glyph rasterization and the cached atlas
differ by design at thin stems. A machine without a Metal device reports the
comparison as unavailable instead of failing.

## P8.4 pacing

`TerminalPacing.swift` owns the pacing state machine and `TerminalDisplayLink.swift`
supplies the production vsync source.

- `TerminalFramePacer` decides whether a state change draws now or waits for a
  tick. When the link is paused (idle) the first request returns `presentNow`,
  so an echo arriving while idle draws immediately. Further requests during
  the same burst return `waitForDisplayLink`; only the latest state is kept,
  never a frame queue. A present carries the generation it started with, so
  damage that arrived during drawing survives to the next tick.
- The link runs only while a frame is pending or an animation is active. An
  empty tick stops it, which bounds the tail of a burst to one extra tick.
  Hidden, occluded and sleeping views keep the link paused and hold their
  pending frame; becoming visible or waking presents it at once.
- `TerminalView` installs a `ViewDisplayLink` when it moves into a window and
  forwards `invalidateFrame`, visibility, sleep and synchronized-output changes
  to the driver. `setAsleep` is also called from the workspace sleep
  notifications. Cursor blinking still invalidates at its own cadence instead
  of drawing every vsync.
- `TerminalPacingPresentation.swift` applies two or three drawables and direct
  or transaction presentation to a `CAMetalLayer`. The benchmark in
  `tests/pacing` compares them by measurement; the recorded results are in
  [evidence](../../../docs/evidence.md).

`PacingChecks` proves the idle fast path, burst coalescing, stale-generation
retention, skipped-present retry, hidden/sleeping/synchronized pauses and the
view's link transitions. The benchmark is the source of the 60 Hz and 120 Hz
input-to-present numbers.

## Links

P9.4 adds `Links.swift`. `LinkResolver` validates the target under a cell:

- An explicit OSC 8 cell asks the `TerminalLinkSource` for its true URI. The
  URI always wins over the displayed text, so a program cannot paint a safe
  URL while linking somewhere else, and a missing or unapproved URI is
  dropped rather than falling back to the text.
- Otherwise the resolver scans the logical line (joining soft wraps) for an
  http, https or mailto URL, then for an existing file path including a
  `path:line:column` suffix. Tilde paths expand and relative paths resolve
  against the pane's working directory.

`TerminalView` exposes `updateHover(at:commandHeld:)` and
`openLink(at:)`. With Command held, a hovered link shows its true target in a
small preview and uses the pointing-hand cursor; Command-click sends it to
`LinkOpening`. `WorkspaceLinkOpener` opens URLs with `NSWorkspace` and files
with the user's default application for that file type, which is their editor
for source files. Only the approved schemes are ever handed to the system.

## P8.6 effects

- Direct inline images travel as placements in `TerminalFrame.images`. The
  reference renderer clips each rectangle to the viewport and draws it from
  `TerminalImageCache`; a placement without pixels gets a placeholder instead
  of disappearing. The cache is byte-bounded, evicts least-recently-used
  entries and drops half or all of itself on memory pressure.
- Synchronized output is a view hold. `setSynchronizedOutput(true)` suppresses
  draws while the program composes a frame; releasing it draws the latest
  state once. Damage that arrives during the hold is coalesced, never queued.
- Hyperlink cells carry a flag from the engine and draw an underline of kind
  `hyperlink`. An explicit underline wins so a cell never paints twice.
- Cursor styles, explicit cursor colour and blink requests come from the
  frame. The view owns the blink phase and the mirror stays immutable. The
  engine reports one blink flag, so a steady block reads like the default;
  the bridge marks the choices the shape distinguishes (a blinking style or
  mode 12 on, and a steady bar or underline). The view lets the program's
  choice win and otherwise follows `terminal.cursor.blink`.
- Drawing is gated by `TerminalRenderGate`: a hidden, occluded or minimized
  view acquires no frame and runs no cursor animation. The only recurring
  animation is cursor blinking, and it stops as soon as the pane is hidden.
  This is how an animation in a hidden pane uses no GPU.

## Themes

`TerminalTheme.swift` resolves the **Daylight** and **Midnight** palettes from
system colours (`labelColor`, `textBackgroundColor`, `controlAccentColor`,
`selectedTextBackgroundColor`) for the aqua or darkAqua appearance, plus the 16
original ANSI entries and the WCAG contrast helper used by the tests. It also
carries the mode-2031 report bytes. `TerminalThemeController` changes variant at
most once per actual light/dark switch; `TerminalView.apply(theme:)` updates the
renderer palette and requests one display pass. Repeating the active palette is
a no-op, so a duplicate appearance callback cannot redraw or notify a program
twice.

The client palette is not sent to the daemon, so the engine keeps its own
defaults. A program that asks for the default colours (`OSC 10/11/12`) or the
colour scheme (`CSI ? 996 n`) therefore sees the engine defaults, not the
client surface. Aligning them needs a theme message in the protocol; until then
a TUI that detects the background can pick a panel colour that does not match.

## P6.2 adapter

P6.2 (`include/davinci_client.h`) owns `acquire_frame` and `release_frame`.
This directory does not declare or edit that contract. When P6.2 lands, the
app adds a small adapter that conforms to `TerminalFrameSource`: acquire the
borrowed C frame, copy cells/styles/cursor into a `TerminalFrame`, draw, then
release. Keeping the copy here means the C frame lifetime never reaches
AppKit code.

## Test

```sh
macos/Sources/TerminalView/run-tests.sh
```

The script compiles the sources and the test runner with `swiftc` because the
parent package manifest belongs to P0.3. `Fixtures/*.json` cover styles, wide
text and clipping, all four cursor shapes, alternate screen and scrollback
including clamped offsets. Behaviour tests add padding, hidden text, inverse
blanks, invalid cursors, JSON round-trips, an offscreen CoreText draw and the
P9.4 link checks (spoofed text/URI pairs, scheme rejection, file suffix and
soft-wrap resolution, and Command-hover/click through the view).
