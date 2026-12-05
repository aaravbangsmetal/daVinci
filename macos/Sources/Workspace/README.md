# Workspace

The app-side split model and AppKit host for P10.1. The daemon owns the
window/tab/split tree; this module keeps a mirror for drawing, turns divider
drags and menu commands into intents, and sends one coalesced size per pane.

- `WorkspaceID` is a 128-bit identity in the same wire order the daemon uses.
  `WorkspaceLimits` repeats the P4.2 bounds so the app rejects the same bad
  actions without importing the Zig model.
- `SplitLayout` mirrors P4.2's reducer: binary splits with axis and ratio,
  close with sibling promotion, zoom, equalize by track count, and directional
  focus. Every action validates its IDs and returns an error instead of
  trapping. A split ID is never accepted where a pane ID is required.
- `WorkspaceGeometry` reproduces P4.2's normalized rectangles and neighbor
  search. Rectangles tile exactly at the viewport edge; directional focus
  prefers the largest shared edge, then the nearest center.
- `PaneResizeCoalescer` holds the newest requested size per pane and releases
  at most one per `16 ms` interval, with a forced final send. Unchanged sizes
  are dropped, so dragging one divider does not notify panes in the other
  branch.
- `SplitWorkspaceView` hosts one content view per pane, draws dividers above
  the content, and keeps the focus ring above both. The ring is hidden for a
  single pane and while zoomed. Divider drags update the local mirror at pointer
  speed; ratio and program-facing sizes stay coalesced until the drag ends.

## Wiring

The host provides a content view with `setContentView(_:for:)` and a size sink
with `resizeSink`. It replaces the mirror after each daemon reply with
`setLayout(_:)`; `onAction` reports the intent that produced a local change.
The view never owns a PTY and never waits for the daemon.

## Tests

The module is also a SwiftPM target. Its standalone runner compiles the same
sources directly, so the split model can be tested without linking the app:

```sh
macos/Sources/Workspace/run-tests.sh
```

The runner covers split and close failures, ratio clamping, an uneven-grid
focus fixture, zoom and equalize, zero and maximum viewports, divider drag
clamping, stale-ratio cleanup, and a 16-pane drag that must produce at most one
program resize per pane per tick.
