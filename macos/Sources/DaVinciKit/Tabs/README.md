# Tabs

The app-side `window → [tab]` layer for P10.2. It never owns a PTY or a split
tree: each tab carries an opaque `content` handle supplied by the workspace
host, so tabs can be created, reordered and moved between windows without the
daemon being involved.

- `TabTitle` resolves a name from an explicit rename, then the program's own
  title, then the working-directory basename, then `Terminal`. Program titles
  are untrusted: control characters are collapsed and the result is bounded.
- `Tab` keeps unseen-output and bell marks. Output marks only a background
  tab; a bell stays until the tab is selected or acknowledged.
- `TabWorkspace` validates every ID and returns a result instead of trapping.
  `newTab`, `closeTab`, `selectTab`, `selectNextTab`, `selectPreviousTab`,
  `moveTab` and the title setters cover the phase actions. Closing the last
  tab removes its window. `ClosedTab` carries enough position for P10.4's undo.
- `TabStripLayout` is deterministic geometry. Tabs take a natural width, then
  compress evenly to a minimum, then scroll. `visibilityOffset` guarantees any
  selected tab can be brought fully into view, which is what keeps 100 tabs
  usable.
- `TabStripKeyMapper` maps layout-independent key codes to `TabStripCommand`,
  so keyboard behavior is testable without an `NSEvent`.
- `TabStripView` is the original AppKit strip. It is the first item of the
  window's toolbar, so the system places it after the traffic lights and
  centres it in the title-bar band; it never measures window buttons. Tabs
  are 28 pt, touch each other, and use `DesignTokens` for every size, alpha
  and radius: a `raised` fill for the selected tab, `raised` at 60% on hover,
  a 16 pt program mark (the app's icon when the program runs from a bundle,
  otherwise the terminal glyph), a 13 pt title and a close control on hover.
  Empty space drags the window and a double click follows the system
  title-bar setting. It also does inline rename, mouse reorder and VoiceOver
  children (a tab group of radio buttons).
- `TabToolbar` owns the window's one `NSToolbar`: the strip, the machine
  `NSMenuToolbarItem` (menu from `TabStripView.identityMenuProvider`) and the
  new-tab item.
- `TabSpring` drives the strip's motion. Hit testing always uses the
  laid-out frames; what is drawn follows them, so inserts and removals fade,
  the selection slides, and a dragged tab follows the pointer while the rest
  reflow. Reduce Motion makes changes immediate.

## Keyboard

| Keys | Action |
|---|---|
| ⌃Tab / ⌃⇧Tab | next / previous tab |
| ⌘[ / ⌘] (or ⌘⇧[ / ⌘⇧]) | previous / next tab |
| ← / → (strip focused) | previous / next tab |
| Home / End | first / last tab |
| ⌘1–⌘8 | select that tab |
| ⌘9 | last tab |
| ⌘T | new tab |
| ⌘W | close tab |
| ⌘⇧← / ⌘⇧→ | move tab left / right |
| Return | rename selected tab |

## Wiring a view

After any model change, build `TabStripItem`s with `Tab.stripItem` (add a
`TabMark` with `with(mark:)`) and call
`reload(items:selectedIndex:)`. Answer the callbacks by applying the same
action to `TabWorkspace` and reloading:

- `onSelect` -> `selectTab`
- `onClose` -> `closeTab`
- `onRename` -> `renameTab` (`nil` clears the explicit name)
- `onMove` -> `moveTab(_:toIndex:in:)`
- `onNewTab` -> create a pane with the host, then `newTab` (the toolbar's
  `+` item calls it too)
- `onMoveToNewWindow` -> the P10.3 window host moves the tab

Feed daemon title events into `setProgramTitle`/`setDirectory`, output into
`noteOutput`, and bells into `noteBell`. The tab strip itself performs no I/O
and never reads terminal contents.
