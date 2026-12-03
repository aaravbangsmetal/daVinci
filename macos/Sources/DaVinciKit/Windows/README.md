# Windows

The app-side model for P10.3. It is independent of the daemon's layout tree and
of the P10.1 split and P10.2 tab views, so it can land before or beside them.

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

`WindowHideDelegate` turns the red button into `orderOut` and never returns
true from `windowShouldClose`. `WindowMenuController` keeps a **Hidden
Windows** submenu current and brings a window back. `AppDelegate` keeps the app
alive when the last window is hidden and gives the window full-screen
behavior.

## Wiring P10.1/P10.2

The workspace should map its pane, tab and window identities onto
`PaneID`/`TabID`/`WindowID` and call this model for visibility, sharing, moves,
full screen and close. P10.6's `PaneDragHost` can resolve a `PaneDrag` to
`movePane` without changing the program behind it. The AppKit layer only needs
to call `hideWindow` when a window leaves the screen and to refresh the menu.
