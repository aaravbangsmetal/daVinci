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
  draws it, and releases it. It never queues frames.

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
