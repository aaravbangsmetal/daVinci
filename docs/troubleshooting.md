# Troubleshooting

Start with the exact error text. The CLI writes diagnostics to standard error
and uses `2` for usage errors, `3` for a missing target and `4` for a timeout;
see the [CLI reference](cli.md#conventions).

If you are still stuck, reproduce the problem on the current `main`, then read
[testing](testing.md) and open an issue with the command, its output and the
result of `scripts/check`. Never paste terminal contents, paths containing
secrets or environment values into an issue. Use the private process in
[SECURITY.md](../SECURITY.md) for a vulnerability.

## Build and toolchain

| Symptom | Cause and fix |
|---|---|
| `zig: command not found` | Install Zig and put it on `PATH`. |
| `zig build` rejects the version | Use the exact version in [.zig-version](../.zig-version), currently 0.17.1. Check with `zig version`. |
| `zig build` fails while fetching the engine | The first build downloads the pinned libghostty-vt archive and needs network access. Re-run once the network is back; do not clone a different engine. |
| `no module named ...` during `zig build` | The module graph in `build.zig` rejected an import. This is a code error, not a setup error; see [architecture](architecture.md). |
| `swift build` cannot find `libdavinci_client.a` | Run `zig build` first. SwiftPM links the archive that build installs in `zig-out/lib/`. |
| `scripts/dev` says `macos/Package.swift is missing` | The checkout is incomplete. Fetch the whole repository, not only `src/`. |
| `scripts/dev` fails to sign or launch | Install Apple Command Line Tools with `xcode-select --install`. The dev bundle is ad hoc signed and needs no Developer ID. |
| `scripts/check` fails in `link-check` or `forbidden-symbols` | Run it on macOS with `otool` and `nm` available. The daemon must link only plain `/usr/lib` libraries. |
| `scripts/package` says it needs `--identity` | A release build must use Developer ID. For a local packaging check use `--unsigned`, or `--identity - --no-notarize` for an ad hoc hardened-runtime signature. |
| `scripts/package` cannot notarize | Store a notarytool profile first; an ad hoc identity cannot be notarized. See [release packaging](release.md). |

## Daemon and connection

| Symptom | Cause and fix |
|---|---|
| `could not start the daemon` | The CLI could not find or execute `davincid`. Keep `davinci` and `davincid` in the same directory, put `davincid` on `PATH`, or set `DAVINCI_DAEMON` to its path. |
| `could not connect to the daemon` or `timed out waiting for the daemon` | Nothing is listening on the socket and autostart did not finish. Run `davinci status`; if it also fails, check that `davincid` starts by hand and that `~/Library/Application Support/daVinci/run/` is writable by your account. |
| `the daemon rejected the handshake` | The CLI and daemon are different builds. Stop the old daemon (`davinci stop`), rebuild both with `zig build`, then retry. A daemon from another checkout may still be running. |
| `the daemon closed the connection` | The daemon stopped or crashed. Programs it owned ended. Check `davincid.log` and `davincid.status.json` beside the socket, then start again. |
| Two daemons fight over one account | Only one daemon may own a runtime directory. `davinci status` reports the live one; a lock file prevents a second. Stop the old daemon rather than deleting files. |
| A dev or test profile sees the account daemon | Check that `DAVINCI_SOCKET` names the profile's own `run/davincid.sock`. `davincid` binds exactly that path; a profile with no `DAVINCI_SOCKET` uses the account default. |

The socket is a local Unix socket. The daemon opens no network port, so a
firewall setting is never the cause.

## Sessions and IDs

| Symptom | Cause and fix |
|---|---|
| `no matching target` | The ID is not live or the prefix is wrong. Run `davinci ls` and copy an ID. For `close`, the target kind must match: use `--tab` or `--window` with a tab or window ID. |
| `the ID prefix matches more than one target` | Use a longer prefix. IDs are 32 hexadecimal digits; `ls` prints the first eight. |
| `close` is rejected after `ls` | The layout changed between `ls` and `close`, so the expected revision no longer matches. Run `ls` again and repeat. This protects the wrong pane from closing. |
| `undo <id>` is rejected | A specific undo takes the full 32-digit pane ID. With no ID, `undo` restores the most recent close. |
| A closed program is gone before undo | The undo window is 30 seconds. After it expires the program is terminated. |
| `wait timed out` (exit `4`) | The condition did not occur before the deadline. Increase `--timeout`, check the pane with `davinci read`, or use `--timeout 0` to test once and return immediately. |
| `read` says the text was truncated | `--limit` capped the output. Raise it, read `--history` instead of the screen, or use `--json` and inspect `truncated`. |
| `send` appears to do nothing | `send` types into the program already in the pane; it does not launch a command. Make sure the pane's shell is at a prompt and the text ends with a newline where needed. |

## Attach

- Detach with **Control** + **backslash** then **d**. If another multiplexer is
  running in the same terminal, its own prefix may consume the chord; use one
  layer at a time.
- The attach view draws the daemon's mirror, not the program's raw bytes, so a
  program query is answered once. If the screen looks wrong, detach and attach
  again to request a fresh snapshot.
- For logs, scripts or assistive tools, prefer `davinci read`. It returns plain
  text and never changes terminal state.

## App and dev loop

- An empty app window is expected while the terminal pane is being wired in
  (P7–P13). Use the CLI for sessions today.
- `scripts/dev --no-launch` builds and bundles without launching, which is
  useful when a window server or a signing identity is not available.
- App-only edits rebuild and relaunch only the app. Edits under `src/`,
  `include/`, `third_party/` or the Zig build files rebuild the daemon too and
  therefore end that daemon's sessions.
- Delete `zig-out/` only when the build is genuinely stale; it is generated and
  safe to rebuild, but it is not your session state.

## Install and uninstall

- Install from the published cask with `brew install --cask davinci`. The cask
  puts `davinci` on `PATH`; the bundled CLI starts the bundled daemon.
- `brew uninstall --cask davinci` removes the app and CLI link but keeps user
  state. Use `--zap` to remove `~/Library/Application Support/daVinci`,
  preferences, caches, WebKit data and logs too.
- For a manual `/Applications` install, run `scripts/uninstall` to remove the
  same paths. It refuses `/` as a home directory and leaves the `daVinci Dev`
  profile alone.
- A locally built unsigned app is not a downloaded release. Gatekeeper will
  reject it as a quarantine download; launch it from the build directory or
  use `scripts/dev` instead.

## Where the state and logs are

The daemon uses `~/Library/Application Support/daVinci/`:

| Path | Holds |
|---|---|
| `run/davincid.sock` | Local control socket |
| `run/davincid.log` | Bounded structured log |
| `run/davincid.status.json` | Small status and crash marker |
| `state.json` | Saved layout |
| `history/` | Saved terminal text per pane, when enabled |

Logs contain event names, levels, IDs and numeric fields. They never contain
terminal contents, input, environment values or tokens. See [privacy](privacy.md).

When you need to share this state, run `davinci doctor --bundle`. It writes a
bounded tar plus a `.sha256` sidecar with the version, OS, a redacted
`config.toml`, the daemon status and the recent non-content log lines. Review
the archive before attaching it; nothing is uploaded automatically.

To remove saved local data safely, stop the daemon first (`davinci stop`), then
delete the `state.json` and `history/` entries. A running daemon may recreate
them. Do not delete `run/davincid.lock` to work around a stuck start; find and
stop the process that owns it.
