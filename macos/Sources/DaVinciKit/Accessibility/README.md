# Accessibility

VoiceOver support for terminal panes (P9.7). The models are pure and the
AppKit bridge owns no terminal state: a pane supplies the same lines, cursor
and selection it draws.

## Text projection

`AccessibleTerminalText` turns `TerminalLine` content into one readable string
with a UTF-16 range per line. VoiceOver addresses text with UTF-16 ranges while
the terminal counts cells, so the projection is the single place that converts
between them.

- Line identity comes from `LineID`, so accessibility ranges follow retained
  content rather than viewport rows.
- Soft-wrapped lines join without a newline. Trailing blank cells are trimmed
  at the end of each logical line, matching `SelectionModel`; blanks inside a
  wrap stay because they separate words.
- Wide glyphs contribute one cell boundary but their text width in UTF-16. A
  cursor or selection endpoint inside a wide glyph snaps to the glyph edge the
  way the selection model does.
- `maxLines` keeps only the newest lines, so 10 MiB of history never becomes an
  unbounded accessibility string. Endpoints outside the window report nil.

`AccessibleCursor` uses the same cell-boundary convention as `SelectionPoint`.
`selectionRange` and `selectedText` are derived from the pane's
`SelectionModel`, so what VoiceOver reads is what the user selected.

## Announcements

`AccessibilityAnnouncementLimiter` coalesces speech to at most one delivery per
interval. The newest same-or-higher priority announcement replaces a pending
one; a lower priority does not. Time is passed in, so the policy is
deterministic in tests and driven by the app's monotonic clock.

`TerminalAccessibilityBridge` posts `announcementRequested` through an injected
`AccessibilityAnnouncer`. Pane focus changes go through the same limiter with a
high priority and a stable key, so moving quickly cannot queue stale pane
names. Terminal text is sanitized and bounded before it reaches the
synthesizer.

## Panes

`PaneAccessibilityRegistry` is the keyboard focus order over the panes the
daemon exposes. Moving past either end wraps; focus produces a spoken label
such as "Terminal 2 of 3, build" plus a high-priority announcement.

`PaneAccessibilityDescriptor` carries the role wording for a pane container
(group) and its surface (text area). `PaneAccessibilityApplier` sets those on
`NSView`s. Keep this seam separate: P10.1 owns the split tree and is expected
to feed the registry its visible panes, apply descriptors to the container and
surface, and call `announceFocus` when focus moves. The terminal surface remains
the first responder for typing, so running a command needs no extra
accessibility path.

`TerminalAccessibilityBridge.update(lines:cursor:selection:)` pushes value,
label, help, selected range and insertion-point line, and posts
`valueChanged`/`selectedTextChanged` only when the projected state changes.

## Display settings

`AccessibilityDisplayOptions` reads reduced motion and increased contrast from
`NSWorkspace`. `AccessibilityMotion.duration` returns zero when motion is
reduced. `AccessibleColor.enhanced(against:)` raises foreground/background
contrast to at least 7:1 without tinting already legible text.
`AccessibilityDisplayObserver` watches
`accessibilityDisplayOptionsDidChangeNotification`, so a window controller can
restart or stop decorative animation and re-apply colours.

## Verification

`macos/Sources/DaVinciTest/AccessibilityChecks.swift` (run by
`davinci-app-test`) covers line and column projection across wraps and wide
glyphs, cursor and selection agreement with `SelectionModel`, bounded history,
announcement coalescing and deadlines, pane focus order and labels, AppKit
role/value/selected-range attributes, reduced motion and increased contrast.

Real VoiceOver navigation remains a manual check because CI cannot drive the
system screen reader: enable VoiceOver, focus the terminal surface, type a
command, read the output with the standard text commands, then move between
panes with the P10.1 shortcut and confirm each pane is announced by position.
