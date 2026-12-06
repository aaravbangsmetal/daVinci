# Testing

## Required layers

| Layer | Must prove |
|---|---|
| Unit | Split tree, IDs, limits, queue accounting, protocol codec, migrations |
| PTY integration | spawn, controlling TTY, resize, signals, partial I/O, descendants, exit/drain |
| Engine differential | snapshot at every boundary class; live tail; ordered resize; history restore; images; modes |
| Protocol | malformed/partial frames, reconnect, gap, slow client, mismatch, golden vectors |
| Failure | kill app/client, disk full, permission failure, daemon termination, stale socket/lock |
| Browser | navigation, permissions, popup/auth/TLS errors, crash, private data, downloads, two windows, restore |
| Remote | delay, loss, bandwidth, disconnect at any byte, host-key change, hostile daemon, version mismatch, guest account, sleep |
| App | keyboard layouts, IME, paste, selection, mouse, VoiceOver, display/scale changes |
| Visual | Unicode width, ligatures, emoji, box drawing, theme, cursor, selection, light/dark |
| Endurance | 24 hours, 100 panes, output flood, repeated attach, sleep/wake |

Fuzz protocol decode, persistence decode and event/snapshot sequences. Use generated terminal data; never commit a real terminal recording containing private data. Expected mirror state is canonicalized by decode and re-encode. The published synthetic corpus is in [tests/fuzz/corpus](../tests/fuzz/corpus/README.md); `zig build test` replays it.

## Pre-release budgets

Targets on an 8 GB M2, release build, 120×40 panes. P0.6 published the harness
and P15.1 turned the recorded results into gates: `scripts/check` runs
[`tests/budgets`](../tests/budgets/README.md) on every change. A target without
a harness yet is listed here and remains a release-checklist measurement.

| Measure | Target |
|---|---:|
| Daemon input queue to PTY, p99 under normal load | < 1 ms |
| PTY output receipt to client queue, p99 | < 5 ms |
| Local attach to first frame, 10 MB history, p95 | < 100 ms |
| Key to mirror update with nine flooding panes, p99 | < 5 ms |
| Cold app launch to first frame, p95 | < 400 ms |
| Visible output at 60 Hz, p99 frame work | < 8 ms |
| Ten idle panes, app + daemon CPU | < 0.5% average of one core |
| Hidden app GPU work | no recurring frames |
| Slow client | memory stays below configured limit; other panes pass budgets |

Also report energy impact, wakeups, physical footprint and process count. Set a footprint budget after a real ten-pane baseline. Do not weaken a target in the same PR that misses it.

The CI profile keeps median frame work at the target and gives only the p99 a
5× allowance for scheduling spikes on a shared hosted runner; the release
profile uses the target for both. Idle pacing's immediate-present path and the
sample counts are structural and are never scaled. The recorded ten-page
memory budget is 640 MiB; energy, CPU and memory stay release-checklist runs
because CI has no battery and no reproducible ten-pane session. The exact
commands, report formats and baseline-change rules are in
[budgets](../tests/budgets/README.md).

## Protocol model

Generate sequences of output, resize, input, attach, disconnect, slow-read, exit and reset. Check:

- no output or terminal side effect appears twice;
- no client advances across a sequence gap;
- only one terminal answers a query;
- every accepted input byte is written once in order or the operation is reported incomplete;
- bounded queues stay bounded;
- final output precedes exit.

## Visual verification

For a UI change:

1. `scripts/design-lint` passes. `scripts/check` runs it.
2. Launch the dev build and check light and dark, Increase Contrast, Reduce Motion, 1× and 2×, VoiceOver role, label, value and focus order, full screen and split screen.
3. Attach light and dark 2× captures, with before/after when chrome changes.

Planned and not yet available: `scripts/design-shot` for repeatable captures, a `davinci-app-test --design` render test that draws the tab strip, pane card and palette offscreen at 2× and asserts the pixel rules in [design](design.md), and an SDK check for D34. Until they exist, say so in the PR.

## Handoff

Report toolchain, commands, pass/fail, unrun checks and platform. A build alone is not app verification; launch and exercise it.
