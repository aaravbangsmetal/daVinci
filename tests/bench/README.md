# Terminal baselines

P0.6 measures three serial workloads on macOS using deterministic input. Each
reported operation has independent p50, p95 and p99 latency in nanoseconds.

Run from the repository root on macOS 14 or later with the Zig version in
`.zig-version` and Apple's Command Line Tools.

```sh
tests/bench/run > baseline.json
```

The runner fetches the engine pin through the existing Zig manifest, then
builds a temporary native benchmark with Apple Clang `-O3`. One JSON report
goes to stdout. Build and failure messages go to stderr. The report includes
the engine's own build mode and samples the machine's power source and
macOS Low Power Mode setting at startup. Use the same power settings and
minimize other work on the host when comparing runs.

- **Parse:** 512 generated lines with ANSI color and Unicode into a fresh
  120×40 terminal, in writes of up to 4 KiB. Timing covers all writes,
  including grid and scrollback updates. Terminal setup, row validation and
  teardown are outside the timed interval.
- **Snapshot:** 8,192 lines of the same fixture in a 120×40 terminal with a
  10 MiB scrollback cap. Encode into a reused buffer. Full decode includes
  decoder setup and restoring through FINISH with uncompressed history.
  Validation and teardown are outside the timed intervals.
- **Socket:** 64 bytes each way over a connected `AF_UNIX` stream socket
  pair with a dedicated echo thread, default socket buffer sizes and one
  outstanding request. The round trip includes thread scheduling.

Each sample times one operation with the monotonic uptime clock. The JSON
lists the sample and warmup counts per metric. Warmups are excluded from
nearest-rank percentiles. The runner checks history row counts, snapshot
bytes consumed and echoed payloads. Timing has no pass/fail thresholds.
