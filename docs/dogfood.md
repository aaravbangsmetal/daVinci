# Milestone C dogfood

P11.6 is a usage milestone, not a code milestone: five developers use daVinci
as their primary terminal for two weeks, every "went back to another terminal
because X" reason becomes an issue, and every blocker is fixed. This page
defines the build, the observation protocol, the report path, the log format
and the exact conditions for closing P11.6.

> **Status: P11.6 stays open.** This page records the procedure and the build
> check, not two weeks of usage. It must not be read as evidence that the
> milestone passed. See [phases](phases.md#p11--shell-integration) and the
> tracking issue.

## Readiness

Start only when all of these are true:

- P8.4, P9.4, P9.7, P10.5 and P11.5 are checked on `origin/main`.
- A clean `main` builds with the steps below and `scripts/check` passes.
- `davinci new` creates a pane and the app opens a shell, tabs, splits, a
  browser pane and a remote session. On a build where the daemon answers
  `unsupported` for pane methods, the app cannot be daily driven; that is a
  blocker, not a dogfood result.
- Five participants have agreed to the period and can run macOS 14 or later
  with Zig 0.17.1 and Apple Command Line Tools.
- The team has frozen a commit for the period. The same commit is used unless
  a blocker fix lands; record every change in the log.

Record the starting commit before the first session:

```sh
git fetch origin main
git switch main
git pull --ff-only
git rev-parse HEAD
```

## Install the daily-driver build

The daily driver is the development profile: a `daVinci Dev.app` bundle with
its own bundle identifier `com.davinci.app.dev`, its own state directory
`~/Library/Application Support/daVinci Dev`, and its own socket. It is ad hoc
signed, so no Developer ID is needed and it cannot be distributed. It never
attaches to an installed release daemon or reads release state.

From a clean checkout:

```sh
git clone https://github.com/aaravbangsmetal/daVinci.git
cd daVinci
git checkout <frozen-commit>
zig build
swift build --package-path macos
scripts/dev --no-launch
codesign --verify --deep --strict --verbose=2 "zig-out/dev/daVinci Dev.app"
open "zig-out/dev/daVinci Dev.app"
```

`scripts/dev --no-launch` builds both languages, assembles and ad hoc signs
`zig-out/dev/daVinci Dev.app`, and exits. `open` launches it through
LaunchServices, which reads the bundle's `LSEnvironment`: the dev profile,
state directory and socket are set without exporting anything in the shell.
A direct execution of `Contents/MacOS/daVinci` misses those values, so prefer
`open` or `scripts/dev`.

For the first run, or when logs matter, use:

```sh
scripts/dev --once
```

That builds, bundles, launches and streams `zig-out/dev/dev.log` until you stop
it with Control-C. It is the easiest way to confirm the app starts the bundled
daemon directly. Plain `scripts/dev` watches `macos/`, `src/`, `include/`,
`third_party/` and the Zig build files, rebuilding and relaunching on save. Do
not leave the watcher running during the two-week period unless you intend to
test live rebuilds: a daemon rebuild ends that daemon's sessions. Use
`--no-launch` plus `open` for a stable daily build.

To rebuild at a checkpoint, quit the app with Command-Q first, run
`scripts/dev --no-launch`, then `open` the bundle again. Quitting detaches; the
dev daemon and its programs keep running. If the daemon itself is replaced,
observe and log the update behavior below.

### Where the dev profile lives

| Path | Holds |
|---|---|
| `zig-out/dev/daVinci Dev.app` | Ad hoc signed app, daemon and CLI |
| `zig-out/dev/dev.log` | App and script output |
| `~/Library/Application Support/daVinci Dev/run/davincid.sock` | Dev control socket |
| `~/Library/Application Support/daVinci Dev/run/davincid.log` | Bounded daemon log |
| `~/Library/Application Support/daVinci Dev/state.json` | Dev saved layout |
| `~/Library/Application Support/daVinci Dev/config.toml` | Dev settings |

To stop dev sessions without touching a release install:

```sh
DAVINCI_PROFILE=dev \
DAVINCI_STATE_DIR="$HOME/Library/Application Support/daVinci Dev" \
DAVINCI_SOCKET="$HOME/Library/Application Support/daVinci Dev/run/davincid.sock" \
zig-out/bin/davinci stop
```

Removing the dev state directory after that is safe. Never remove
`~/Library/Application Support/daVinci/`, which belongs to an installed
release. Ad hoc signing has no stable identity, so a rebuilt app can trigger
privacy or notification prompts again. If that interruption sends you back to
another terminal, file it as a dogfood reason.

## What to watch

Exercise each row during normal work, not as a one-off demo. Record a log line
for the event and file an issue for every failure or reason to leave.

| Area | Exercise | Expected | Record |
|---|---|---|---|
| Attach and reattach | Quit with Command-Q during a build, reopen; detach and reattach a CLI viewer | Same live screen and programs, first frame at the daemon's snapshot, no duplicate output | Time to first frame, whether the screen matched, any lost program |
| Resize during restore | Reopen a window with large scrollback and resize before history fills | Screen keeps drawing, then a fresh snapshot settles it; no permanent mixed size or lost history | Approximate scrollback size, when the resize happened, final screen |
| Daemon update with live sessions | Replace the bundled daemon while sessions run, then start the app | The running daemon and sessions stay; the new one is pending until the last session ends; only the explicit "Update now and end sessions" stops work | What the app said, whether any session ended, what was pending |
| Browser pane memory | Open ten pages and ten terminals, hide the browser panes, leave them hidden | Hidden pages stop drawing and are suspended under pressure; footprint stays near the recorded 640 MiB budget; URL returns when reopened; unsaved form input is never discarded silently | Pages, terminals, physical footprint, hidden time, form state |
| Remote sessions | Work on a remote window, then sleep, pull the network, and reconnect | Last exact screen stays marked reconnecting; keys typed while down are dropped, never replayed; reattach uses the same view size and a whole snapshot | Disconnect point, last screen, any replayed input, reconnect time |
| Shell integration | Use zsh, fish and bash; prompts, multi-line commands, directories, exit status and the finished notice | Prompt marks and directory survive prompts and `exec`; new tabs open in the directory; a long hidden command notifies once and focuses the exact pane | Shell and prompt framework, nested shell or `exec`, notification result |
| Links and keyboard | Command-hover a link, Command-click a loopback URL; use selection, find and the keyboard-only path | The real target is shown; loopback opens beside the terminal; every mouse selection has a keyboard path | Target shown versus opened, focus and announcement behavior |
| Sleep and display changes | Sleep the Mac with visible and hidden panes, change scale and refresh rate | Programs continue; no hidden frames; redraw is coherent after wake | Wake duration, frame or cursor problems, prompts |
| Failure paths | Kill the app, quit the daemon, fill a small disk, use a pane whose program exits | No blank pane; final output stays; sessions-ended and restore states are clear; a disk failure keeps live sessions | State shown, what survived, action taken |

Accessibility is part of the bar, not a separate audit: at least one
participant should use VoiceOver for a full day and log command execution,
output reading and pane movement.

## Log one line per event

Keep a local text file per participant and day. One event is one line. Use
tab-separated fields so the file stays parseable, and start each day with a
header line:

```text
# timestamp	participant	commit	area	result	duration	detail	issue
2026-12-08T09:05:00Z	alice	9f0892d	start	pass	-	day started, ten panes restored	-
2026-12-08T09:14:00Z	alice	9f0892d	attach	pass	1.4s	reopen after quit, screen matched	-
2026-12-08T11:02:00Z	alice	9f0892d	resize	fail	-	history missing after resize during restore	#251
2026-12-08T14:20:00Z	alice	9f0892d	went-back	went-back	38m	editor paste lost bracketed mode, opened another terminal	#252
2026-12-08T18:30:00Z	alice	9f0892d	end	pass	-	day ended, daemon still alive	-
```

Fields:

| Field | Meaning |
|---|---|
| `timestamp` | ISO 8601 UTC, seconds precision |
| `participant` | Short handle, no email address |
| `commit` | First 12 hexadecimal digits of the build |
| `area` | `start`, `end`, `attach`, `resize`, `update`, `browser`, `remote`, `shell`, `sleep`, `crash`, `accessibility`, `other` |
| `result` | `pass`, `fail`, or `went-back` |
| `duration` | How long the event took or cost, or `-` |
| `detail` | Short ASCII fact. Name the command, pane role or URL origin, never its output |
| `issue` | `-` or the issue number filed for that event |

Rules:

- Log the start and end of every day, every failed expectation, and every
  moment you opened another terminal. A reason that is not written down cannot
  be fixed.
- File the issue the same day and put its number in the log line.
- Never put terminal contents, command output, input, environment values,
  tokens, cookies or private paths in the log. Use pane IDs or roles.
- Do not rewrite history. Append a correcting line if a log entry was wrong.
- Keep the raw log local and post the summary to the tracking issue. A text
  attachment is fine; a screenshot of a terminal is not.

## Report a "went back to another terminal because X"

Use the [dogfood report](../.github/ISSUE_TEMPLATE/dogfood_report.yml) issue
template. Title it `[dogfood] <short reason>`. One issue per distinct reason,
even if several people hit it; add each participant's log line as a comment.

The report must contain:

- The commit, macOS version, Mac architecture and build method (`scripts/dev`
  bundle, `zig build` CLI, or remote).
- The smallest sequence that showed the problem, the expected result and the
  actual result.
- Whether work stopped, and the workaround and its cost.
- The date, duration and log line, without terminal contents.

Triage within one working day:

| Severity | Examples | Handling |
|---|---|---|
| Blocker | Session or data loss, cannot attach or type, corrupt or wrong screen, an update ends live sessions, a security or privacy failure, a core workflow is impossible without another terminal | Fix before P11.6 closes; the reporter re-tests and records a pass |
| Serious | A workaround exists but costs meaningful time every day or hides output | Fix before P11.6 closes, or record a maintainer decision to defer with the reason on the issue |
| Friction | Cosmetic, preference or a rare case with an easy workaround | Triage, label and schedule; it does not block the milestone unless it becomes the reason to leave |
| Duplicate | Same reason already tracked | Link to the original and add the log line there |

Label by kind as well as severity: `bug` for a defect, `enhancement` for a
missing capability, `accessibility` when it blocks assistive use, and
`documentation` when the product works but this page or another does not say
so. A blocker is fixed only when the reporter used the fix in a real session
and logged a `pass`. Closing an issue because the code compiled does not meet
that bar.

## Close P11.6 only with this evidence

All of the following must be true. If one is not, the checkbox stays open.

- [ ] P8.4, P9.4, P9.7, P10.5 and P11.5 are on `origin/main` before the period.
- [ ] Five named participants used daVinci as their primary terminal for ten
      consecutive working days (two calendar weeks). Each used it for at least
      six hours on at least nine of the ten days.
- [ ] The logs cover at least 50 participant-days, with a start and end line
      for each day and an event line for each area in "What to watch" that the
      participant exercised.
- [ ] Every "went back to another terminal because X" event has an issue filed
      the same day, linked from the log line, with reproduction or a clear
      account of the missing capability.
- [ ] Every issue triaged as a blocker is fixed, re-tested by its reporter and
      closed.
- [ ] Every serious issue is fixed or has a maintainer decision to defer,
      recorded on the issue, and no deferral is itself a reason to leave.
- [ ] No open session-loss, data-loss, security, privacy or accessibility
      blocker remains.
- [ ] A final clean `main` build runs the documented install steps and
      `scripts/check`, with the command results in the closing comment.
- [ ] The evidence summary, participant table and issue counts are on the
      P11.6 tracking issue and the result is reflected in
      [phases](phases.md#p11--shell-integration).

The closing comment should state the dates, the five participants, the final
commit, the number of participant-days, the number of went-back events, the
blockers fixed and any deferrals with links. Do not mark the milestone passed
on the strength of a demo, a short trial or a single participant.

## Build check

The documented build path was checked on 4 Dec 2026 on an 8 GiB Apple M2
(`Mac14,2`), macOS 26.5.1 (25F80), arm64, from `main` at
`9f0892d7c67d8ddc9f2e07ac52f2c186fb4b6b90` with Zig 0.17.1 and Apple Swift
6.1.2 (Command Line Tools, not full Xcode).

| Command | Result |
|---|---|
| `zig build` | Exit 0, 33.3 s |
| `swift build --package-path macos` | Exit 0, 202.8 s, warnings only (unhandled README files and unused results) |
| `scripts/dev --no-launch` | Exit 0, 9.3 s, wrote `zig-out/dev/daVinci Dev.app` |
| `codesign --verify --deep --strict --verbose=2 "zig-out/dev/daVinci Dev.app"` | Exit 0, "valid on disk", "satisfies its Designated Requirement" |
| `codesign -dvv "zig-out/dev/daVinci Dev.app"` | `Identifier=com.davinci.app.dev`, `Signature=adhoc`, `TeamIdentifier=not set` |
| `"zig-out/dev/daVinci Dev.app/Contents/MacOS/daVinci" --smoke-test` | Exit 0, `daVinci: window opened with client version 0.0.0` |
| `swift run --package-path macos daVinci --smoke-test` | Exit 0, same message |
| `DAVINCI_STATE_DIR=<tmp> DAVINCI_SOCKET=<tmp>/run/davincid.sock DAVINCI_DAEMON=zig-out/bin/davincid zig-out/bin/davinci new` | Exit 1, `unsupported: The daemon does not implement this method yet.` |

The last row is the readiness gate, not a failed build step: the binary and
signed bundle work, but this `main` does not yet expose pane creation to the
CLI. Until it does, the daily-driver period cannot start, so P11.6 remains
open independently of the two weeks of human use.
