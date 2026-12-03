# Idle power probe

P15.6 measures what an idle daemon and app cost on battery. The probe reads
`proc_pid_rusage(2)` before and after an idle window, reports the energy,
package and interrupt wakeup and CPU deltas as JSON, then projects the measured
energy over a full day against the battery's design capacity. A projection of
1% or more fails.

The probe is a standalone C tool. It is not part of the daemon or app, adds no
runtime dependency, and never logs terminal contents, input, environment values
or tokens.

## Run

Build and run the deterministic checks:

```sh
tests/power/run --self-test
```

Measure running processes. Repeat `--pid` for each role:

```sh
tests/power/run --duration 120 --pid daemon=<pid> --pid app=<pid>
```

Options:

| Option | Meaning |
|---|---|
| `--pid <role=pid>` | Role name and process to sample; up to 16. Roles use letters, digits, `.`, `_` and `-`. |
| `--duration <seconds>` | Sample window, default 120. |
| `--no-fail` | Report a projection over the limit but exit 0. |
| `--require-battery` | Exit nonzero when no battery can provide a design capacity. |
| `--self-test` | Run the arithmetic, parser and missing-process checks only. |

The JSON contains `schema: davinci.power.v1`, the measured duration, power
source, battery details, per-process deltas, the total, the projected
`projected_24h_percent` and `pass`. `projected_24h_percent` is `null` when there
is no battery to project against.

The probe warns when external power is connected. A valid battery baseline
needs `external_connected: false` and `charging: false`.

## Preparing the processes

Start the daemon and record the idle process:

```sh
zig build
zig-out/bin/davinci status
daemon_pid=$(pgrep -x davincid)
```

The daemon writes `run/davincid.status.json` under
`~/Library/Application Support/daVinci/`, which also carries its PID. Stop it
with `zig-out/bin/davinci stop` when the measurement is over.

Build and launch the app:

```sh
swift build --package-path macos
macos/.build/arm64-apple-macosx/debug/daVinci &
app_pid=$!
```

Both roles are optional but both must be supplied explicitly. The harness does
not discover PIDs, so it cannot accidentally sample an unrelated process.

## Method and limits

- Run on battery with Low Power Mode off, the display on and the host otherwise
  idle. Compare runs only on the same machine and power setting.
- The probe samples `ri_energy_nj`, `ri_pkg_idle_wkups`, `ri_interrupt_wkups`,
  `ri_user_time`, `ri_system_time` and `ri_phys_footprint`.
- Energy is summed across the requested processes. A process that exits during
  the window fails the run because its delta is no longer meaningful.
- The projection assumes the idle window repeats for 24 hours. It does not
  model sleep, display off, or user activity.
- `proc_pid_rusage` reports per-process energy after the process has run; a
  very idle process can legitimately report zero for a short window. Prefer
  120 seconds or more.
- The current daemon does not implement `window.create` yet, so the recordable
  baseline is a daemon with no panes. The app is an empty AppKit window until
  the terminal and P8.4 pacing integration land. Re-run this probe with a
  visible terminal after P8.4; that run must still show zero recurring frames
  and stay under 1% per day.

The recorded baseline and its numbers are in
[`docs/evidence.md`](../../docs/evidence.md).
