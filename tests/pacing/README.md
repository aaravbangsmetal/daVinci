# Pacing benchmark

P8.4 records frame-request-to-present latency at 60 and 120 Hz and compares two
and three drawables with direct and transaction presentation. The harness is a
standalone Swift tool built with the same toolchain as the view. It adds no
runtime dependency and uses only synthetic terminal text.

## Run

```sh
tests/pacing/run
```

The command compiles `PacingBenchmark.swift`, the `TerminalView` sources and the
`Renderer` sources into a temporary directory with `swiftc -O`, runs one JSON
report to stdout, then removes the temporary directory. Build and failure
messages go to stderr.

## Pacing model

The model builds a real `CoreTextTerminalRenderer`, a 120x40 `TerminalFrame`
and a bitmap context. It then drives the real `TerminalPacingDriver` with a
virtual display link:

- **idle** separates each state change by four to eight frame intervals. The
  link has already stopped, so the pacer must take its immediate-present path.
- **saturated** sends jittered changes faster than the panel so most requests
  coalesce to the latest state at the next tick.
- **mixed** chooses a short or long gap deterministically.

"Wait" is virtual time from the state change to the present callback. "Present"
is the measured CoreText draw inside that callback. "Input to present" is their
sum. The virtual clock measures the pacer's contribution; it does not measure
compositor scanout or a real keyboard event. The jitter is deliberate: without
it, synthetic events line up with tick boundaries and most waits collapse to
zero.

The report has `schema: davinci.pacing.v1`, the machine and OS strings, and a
`cases` array with `hz`, `scenario`, `wait`, `present` and `inputToPresent`
summaries. Each summary carries `samples`, `min`, `mean`, `p50`, `p95`, `p99`
and `max` in microseconds. Percentiles are nearest-rank on the sorted samples.

## Drawable comparison

When a Metal device is available, the tool also runs 1,000 frames for each of
two and three drawables with `presentsWithTransaction` off and on. It records
drawable acquisition and the presentation call separately. The layer is
offscreen: it shows the presentation API and display scheduling cost, not the
backpressure of an attached display. The report includes a `drawableNote` and
marks the section absent when no device can be opened.

## Results

The recorded run, hardware, method and limits are in
[`docs/evidence.md`](../../docs/evidence.md#p84-pacing). Re-run on the same
machine and power setting before comparing, and treat the drawable comparison
as machine-specific rather than a universal rule.
