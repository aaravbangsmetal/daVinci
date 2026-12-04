# Endurance soak

P15.3 checks that a long-running daemon with 100 panes does not grow a
footprint without bound and that its descriptors return to baseline after the
panes close. The harness creates real PTYs through the real event loop and the
per-pane terminal pipeline, floods output, attaches and detaches a mirror,
changes display sizes and suspends the process once to model sleep and wake.

It is a measurement tool. It is not part of the daemon, adds no runtime
dependency, and never prints terminal contents, input, environment values or
tokens.

## Run

Build and run the deterministic checks:

```sh
tests/endurance/run --self-test
```

Run the default one-minute soak (100 panes, 8 floods):

```sh
tests/endurance/run
```

Run the release acceptance length (72 hours):

```sh
tests/endurance/run --hours 72 --sample 60 --resize 600 --attach 900 \
    --sleep-at 21600 --sleep 30
```

Options:

| Option | Meaning |
|---|---|
| `--panes <n>` | Terminal panes to create, default 100 (maximum 256). |
| `--floods <n>` | Panes running `/usr/bin/yes`, default 8. The rest run `/bin/cat` and stay idle. |
| `--duration <secs>` | Soak length, default 60. |
| `--hours <n>` | Set the soak length in whole hours. |
| `--sample <secs>` | Footprint and descriptor sampling interval, default 5. |
| `--resize <secs>` | Display-size change interval, default 10. Each pass cycles 100×30, 160×50 and 120×40. |
| `--attach <secs>` | Attach/detach interval, default 15. |
| `--sleep-at <secs>` | Suspend the process once at this offset. Default is one third of a run of 12 seconds or longer. |
| `--sleep <secs>` | Suspension length, default 2. |
| `--growth-limit <mb>` | Allowed steady-state footprint growth, default 32 MiB. |
| `--no-fail` | Report a result above a limit but exit zero. |
| `--verbose` | Print every sample. |
| `--self-test` | Run the arithmetic, parser, descriptor and two-pane lifecycle checks. |

## What is real

- Each pane is a real PTY with a real child process and a controlling terminal,
  adopted by the daemon's `EventLoop`.
- Output goes through `panes.Pane`: the authoritative libghostty-vt terminal,
  its bounded reply FIFO, sequenced events and the subscriber table.
- Attach encodes a real snapshot, restores a real `terminal.Mirror`, subscribes
  to live output and detaches again.
- Display changes call the real PTY resize and terminal authority resize paths.
- The process suspends itself with `SIGSTOP`; a small `/bin/sh` helper sends
  `SIGCONT`. The PTY children keep running through the suspension, so the
  resumed loop must drain the backlog.
- Footprint comes from `proc_pid_rusage(RUSAGE_INFO_V6).ri_phys_footprint`.
  Descriptors are counted with `fcntl(F_GETFD)` over the current descriptor
  table. Both describe this process only.

## What is simulated or absent

- The app, AppKit, WebKit, WindowServer and the GPU are absent. This measures
  the daemon pane pipeline, not a visible window.
- The service's control API does not yet dispatch window and pane methods on
  `main`; the harness drives the same event loop and pane runtime directly
  rather than going through the CLI.
- A sleep is a process suspension, not the macOS power-management transition;
  the display change is a grid and cell-size resize, not a real monitor move.
- The floods are generated terminal data (`yes` output), never a recording.

## Pass condition

A run passes when:

- the final descriptor count equals the count before the event loop opened;
- footprint growth from the first sample after the warm-up window to the last
  sample is at most `--growth-limit`;
- no pane reported an error and no child exited before the explicit close;
- at least one attach, resize and sleep happened when each was enabled;
- at least two samples were taken.

`min` and `max` in the report include attach, snapshot and resize buffers. The
pass uses the first-to-last trend, so a bounded transient is reported but does
not look like a leak. A trend that keeps rising, or a final descriptor count
above the baseline, fails the run.

The recorded shortened run and its numbers are in
[`docs/evidence.md`](../../docs/evidence.md#p153-endurance).
