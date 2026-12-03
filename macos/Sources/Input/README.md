# Input

Text input for terminal panes. The daemon still encodes keys against the
authoritative terminal modes; this module only turns AppKit events and input
method output into the v0 `pane.send` shape.

## Shape

- `TerminalKeyEvent`, `TerminalInputEvent` and `TerminalInputSink` are the seam
  to the client. The daemon receives one key or one block of committed text,
  never a preedit, and applies its own modes.
- `TerminalPhysicalKeyMap` maps macOS virtual key codes to libghostty-vt 1.0.2
  physical key values, including JIS and keypad keys.
- `TerminalKeyTranslator` preserves physical key, unshifted scalar, produced
  text, modifier side bits, repeat and release. `OptionAsAlt` decides, per
  side, whether Option starts a composition or becomes Alt.
- `TerminalInputController` is an `@preconcurrency NSTextInputClient`. It owns
  the marked text, feeds key events to an `NSTextInputContext`, reports the
  caret rectangle for the candidate window, and raises the marked-text
  callback so a host can draw the preedit.
- `TerminalInputView` is a reference host. A view that already draws embeds a
  `TerminalInputController` and forwards `keyDown`, `keyUp` and
  `flagsChanged`; call `activateInputContext()` and `deactivateInputContext()`
  with focus changes. Do not send the preedit to the daemon.

## Integration

P7.1's `TerminalView` owns drawing. Put it in `TerminalInputView` as
`contentView`; the host stays first responder and forwards key events, so the
drawing view needs no edit. Set `caretRectProvider` from the cursor cell and
connect `sink` to the client. A view that cannot be wrapped embeds a
`TerminalInputController` and forwards the same three methods. Nothing in
this directory edits `macos/Package.swift`; the parent manifest belongs to
P0.3, so the tests compile with `swiftc`, including P7.1's view when present.

## Test

```sh
macos/Sources/Input/run-tests.sh
```

The runner covers key mapping, modifier sides, Option-as-Alt by side, repeat
and release, dead-key-style composition, marked text and candidate geometry,
the interpret path through `NSTextInputContext`, and commits for Japanese,
Chinese, Korean, Vietnamese and emoji. The system input menu cannot be driven
from CI, so the manual matrix is:

1. Add each of Japanese, Chinese, Korean, Vietnamese, US International and
   Emoji in System Settings → Keyboard → Input Sources.
2. In a terminal pane, type a composition, move through candidates, commit
   with Space/Return, cancel with Escape and verify the candidate window
   follows the cursor.
3. With US International, type Option-e then e and verify `é` arrives once.
4. Switch Option-as-Alt between none, left, right and both and verify the
   matching Option key reaches the program as Alt while the other composes.
