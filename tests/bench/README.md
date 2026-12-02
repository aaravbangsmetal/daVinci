# Terminal baselines

P0.6 measures three serial workloads on macOS using deterministic input. Each
reported operation has independent p50, p95 and p99 latency in nanoseconds.

- **Parse** measures feeding generated terminal output to the pinned VT engine.
- **Snapshot** measures encoding a populated terminal and restoring the full
  snapshot into a fresh terminal. Encoding and restoring are timed separately.
- **Socket** measures a request and reply over a local Unix stream socket pair.

The numbers describe these workloads. Performance budgets remain advisory
until there are three stable baselines.
