# Undo close

The app-side model for P10.4. Closing a pane, tab or window is instant and
reversible for 30 seconds. The daemon retains the live layout and its
programs; this layer records the close, keeps the toast honest and routes
Command-Z to the right undo stack.

- `ClosedItem` is one retained close: the workspace's opaque ID, its scope, a
  bounded title, a monotonic timestamp and the nested-close order.
- `UndoCloseStore` keeps at most one record per scope, like the daemon's
  closing list. A later close in the same scope evicts the older record and
  returns it so only that content is terminated.
- `UndoToast` and `UndoToastView` show "Pane closed: title" beside the seconds
  left. The toast has no button; Command-Z is the whole interaction, and the
  view passes clicks through to the terminal.
- `UndoCommandRouter` sends Command-Z to a focused text field or text editor
  and only routes it to the closing list when nothing textual is focused.
- `UndoCommandTarget` is the Edit menu's `undo:` target. It performs workspace
  undo for terminals and forwards the action to the responder chain when a
  text field or editor is focused.
- `UndoCloseCoordinator` binds the store to an `UndoCloseHost`. `retain`
  moves content to the closing list without interrupting it, `restore` puts
  the same content back, and `discard` is the only call that may terminate it.

## Wiring a workspace

The workspace conforms to `UndoCloseHost`:

- `retain(item)` sends the daemon's `pane.close` / `tab.close` /
  `window.close` control request, using the documented revision guard. The
  daemon keeps the process running for the grace period.
- `restore(item)` sends `pane.undo` with the record's ID. The daemon returns
  `restored_id` and `kind`; the workspace re-attaches the same pane.
- `discard(item)` ends the retained process after expiry or replacement.

After a close, call `coordinator.recordClose(scope:id:title:at:)`. Drive a
one-second timer that calls `coordinator.expire(at:)` and
`coordinator.refreshToast(at:)`, then apply `coordinator.toast` to the
installed `UndoToastView`. Set an `UndoCommandTarget` for the Edit menu's
`undo:` item; it calls `coordinator.handleUndoCommand` for terminals and lets
the responder chain perform normal text undo.

Closing and undoing never interrupts a running program: the only termination
path is `discard`, which is reached after the deadline or a same-scope
replacement, never by `retain` or `restore`.
