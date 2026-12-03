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
blanks, invalid cursors, JSON round-trips and an offscreen CoreText draw.
