# Windows

The app-side model for P10.3. It is independent of the daemon's layout tree and
adopts the P10.2 `TabWorkspace` through a content-handle bridge.

- `WindowScene` owns windows, tabs and panes as separate registries. A tab is
  stored once and each window keeps its own ordered `tabIDs`, so the same tab
  can appear in two windows. A pane belongs to exactly one tab.
- `hideWindow` is the red button: the window leaves the screen and appears in
  `hiddenWindows`; every tab, pane and program is untouched.
- `setOffStage` records a Stage Manager move. A user-hidden window stays
  hidden, because the red button wins over the stage.
- `movePane` keeps the pane identity, so its program never restarts. An
  emptied source tab leaves every window and an emptied window is removed;
  neither path releases a program.
- `closeWindow` is the only operation that emits `paneHandedToClosing`. Panes
  go to the daemon's P4.3 undo-close list and keep running for the grace
  period. A tab still shown by another window keeps its panes.
- `detachTab` refuses to remove the last view of a tab, so a live program
  cannot be left without a window.
- `invariantViolations` checks pane uniqueness, non-empty tabs, window
  references, selection and menu order.

`WindowHideDelegate` turns the red button into `orderOut`, never returns true
from `windowShouldClose`, and asks full screen to auto-hide the menu bar.
`WindowMenuController` keeps a **Hidden Windows** submenu current and brings a
window back. `AppDelegate` keeps the app alive when the last window is hidden.

`WindowChrome` is an observer, not a view: AppKit keeps the standard window
buttons in its title bar, and the chrome reports their union frame so the
workspace can follow it. It re-reports on resize, full-screen transitions,
backing and screen changes, and frame changes of the buttons' container.
Nothing moves, hides or re-parents an AppKit view.

## Wiring the tab model

`WindowScene(workspace:)` adopts a `TabWorkspace`. Two tabs with the same opaque
`content` handle are one shared tab shown by both windows, so the same running
session can appear in two windows. `tabWorkspace()` projects back: each window
gets its own `TabID` with the shared content handle, which is what the tab
strip expects. Hiding, full screen and Stage Manager state stay in
`WindowScene`; the tab model only owns tabs, order and selection.

P10.1 splits are still pending, so a tab currently carries one content handle
in the bridge. When the split tree lands, `movePane` keeps the same program
identity and P10.6's `PaneDragHost` can resolve a `PaneDrag` to it. The AppKit
layer only needs to call `hideWindow` when a window leaves the screen and to
refresh the menu.
