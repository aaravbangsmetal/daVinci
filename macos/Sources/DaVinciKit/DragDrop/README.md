# Drag and drop

The model for P10.6. AppKit supplies drag events; this layer never owns the
window, tab or split tree, so it can land before and independently of that
tree.

- `ShellQuoting` turns an untrusted dropped file name into exactly one POSIX
  shell word. `DroppedFiles` filters `URL`s down to local files and joins the
  quoted paths.
- `DragPayload` is either a pane move or a file list. `PaneDropTarget` names a
  split (relative to a pane), a tab, a window, a new tab or a new window.
- `DragSession` records a payload and a hovered target. `commit(accepted:)` is
  the only method that produces a `DragOperation`; `cancel()` and a rejected
  drop produce nothing. That is what makes a cancelled drag a no-op.
- `DragCoordinator` binds a session to a `PaneDragHost`. The host answers
  `canMovePane` / `canInsertPaths` without mutating, and only receives
  `movePane` / `insertPaths` after a drop is accepted.
- `DragPasteboard` encodes a pane drag with a bounded, versioned private type
  and reads Finder file URLs. Malformed pasteboard data is ignored.

## Wiring a view

A pane view registers `DragPasteboard.readableTypes`, then:

1. On drag start, write the pane with `DragPasteboard.write(pane:to:)` or let
   AppKit write the file URLs, and call `DragCoordinator.begin`.
2. On `draggingEntered` / `draggingUpdated`, resolve the pointer to a
   `PaneDropTarget` and call `hover`; return `.copy` only when it returns true.
3. On `draggingExited`, call `leaveTarget`.
4. On `performDragOperation`, call `drop(on:)`; return its result.
5. On `draggingEnded` with `operation == []`, call `cancel`.

The workspace conforms to `PaneDragHost` and maps `PaneDropTarget` onto its
split tree, route moved panes through the daemon's pane ownership, and send
quoted file text through the pane's paste path so the daemon supplies
bracketed paste.
