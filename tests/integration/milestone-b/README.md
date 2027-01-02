# Milestone B

Run on macOS with a graphical session, Command Line Tools and the Zig version
in `.zig-version`. The runner builds the daemon and client with `zig build`,
then starts a private daemon in a temporary directory. It leaves the account
and development sessions alone.

```sh
tests/integration/milestone-b/run-tests.sh
```

The default is 10 reopens each for a build and a full-screen editor, with a
150 ms first-frame budget. Use `--scenario build|editor`, `--iterations N` or
`--budget-ms M` to narrow a run.

## What the test checks

1. The parent creates a real terminal pane and attaches the app's
   `DavinciClient`. Each input makes Make compile one C unit or Vim update a
   line. The parent waits for that specific change in a frame acquired through
   `davinci_client_acquire_frame`. The app bridge copies the rows before
   releasing the C frame.
2. The C frame contains visible cells only. The test first verifies a known
   line in primary scrollback via `pane.read`. The build must retain that
   history. Vim must switch to a screen with empty history and display the
   edited line. These checks distinguish the two modes for these workloads.
3. The parent streams frames to a disposable AppKit host, sends it `SIGKILL`
   with an update outstanding, then advances the program again. A fresh
   client attaches to the same pane to supply the reopened host's snapshot.
   Its visible rows and screen mode must hash to the same value as the
   continuously attached client. A stale screen fails even if it draws quickly.
4. Each host runs `RestoreCoordinator` and draws `TerminalView` with CoreText.
   Timing starts in `onShowWindows`, immediately before `makeKeyAndOrderFront`,
   and ends after the first display. The measurement excludes process launch
   and the parent's snapshot acquisition. This exercises the standalone host,
   not a relaunch of the packaged application.

## Interpreting a failure

- `frameTimeout` means the client never showed the expected program update.
- `missingHistory` or `wrongScreen` means the scrollback check failed.
- `drew the wrong live screen` means the reopened view differs from the
  continuously attached client.
- `exceeded 150 ms` means the first frame missed the P7.6 budget on this
  machine. Check host load before treating it as a regression.
- `produced no first frame` means the child crashed or never reported a draw.
