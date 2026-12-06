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
- `TabStripView` is the original AppKit strip and doubles as the window's
  title bar. It keeps the traffic lights' space clear (none in full screen),
  draws capsule tabs with a circular icon badge, a hover-only close control,
  a glass capsule behind the selected tab, unseen-output and bell marks on
  the badge, the machine identity and the new-tab control at the trailing
  edge. Empty space drags the window and a double click follows the system
  title-bar setting. It also does inline rename, mouse reorder and VoiceOver
  children for every tab.
- `TabSpring` drives the strip's motion. Hit testing always uses the
  laid-out frames; what is drawn follows them on springs, so inserts and
  removals scale and fade, the selection capsule slides, and a dragged tab
  follows the pointer while the rest reflow. Every animation is
  interruptible, and Reduce Motion makes changes immediate.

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

After any model change, build `TabStripItem`s with `Tab.stripItem` and call
`reload(items:selectedIndex:)`. Answer the callbacks by applying the same
action to `TabWorkspace` and reloading:

- `onSelect` -> `selectTab`
- `onClose` -> `closeTab`
- `onRename` -> `renameTab` (`nil` clears the explicit name)
- `onMove` -> `moveTab(_:toIndex:in:)`
- `onNewTab` -> create a pane with the host, then `newTab`
- `onMoveToNewWindow` -> the P10.3 window host moves the tab

Feed daemon title events into `setProgramTitle`/`setDirectory`, output into
`noteOutput`, and bells into `noteBell`. The tab strip itself performs no I/O
and never reads terminal contents.
