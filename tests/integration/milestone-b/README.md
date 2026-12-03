# Milestone B

Automated test for P7.6: kill the app during a build and during a full-screen
editor, reopen it, and require the current live screen with a first frame under
150 ms after the window appears.

```sh
tests/integration/milestone-b/run-tests.sh
```

Default is 10 reopens per scenario and a 150 ms budget. Flags:
`--iterations N`, `--budget-ms M`, `--scenario build|editor`.

## What is real

- Each "app" is a separate process. The parent sends `SIGKILL`, then starts a
  fresh process for the reopen.
- The child creates an AppKit window, runs P7.4's `RestoreCoordinator`, and
  draws P7.1's `TerminalView` with the CoreText renderer.
- The timing starts in `onShowWindows`, immediately before
  `makeKeyAndOrderFront`, and ends after the first `TerminalView.draw`. It is
  the window-appears-to-first-frame latency, not process launch.
- The parent compares a hash of the resolved visible rows and the screen mode.
  The build must show the current primary screen with history behind it; the
  editor must show the current alternate screen. A stale or history-only frame
  fails.

## What is scripted

P6.2's client C ABI and the app's real socket wiring are not on `main` yet.
`MilestoneAuthority` therefore generates the build and editor frames
deterministically instead of acquiring them from a live mirror. The restore
coordinator, renderer, window, kill and timing are the real app path. When
P6.2 lands, replace `MilestoneAuthority` with the client's acquired frames; the
parent, kill loop and assertions do not change.

## Interpreting a failure

- `drew the wrong live screen`: the reopened view showed a stale screen or
  restored history instead of the live rows.
- `exceeded 150 ms`: the first frame after the window appeared missed the P7.6
  budget on this machine. Check host load before treating it as a regression.
- `produced no first frame`: the child crashed or never drew; its remaining
  output is printed.
