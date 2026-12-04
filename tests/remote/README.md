# Remote slow-link simulation

P17.4's acceptance target is measured on a link with 80 ms round trip and
5 Mbit/s while one pane floods. This harness models exactly that link in
virtual time and exercises the daemon's real window and acknowledgment code
(`src/daemon/subscriptions.zig`, including the adaptive limit in
`src/daemon/link-window.zig`).

```sh
tests/remote/run
```

The report is one JSON line:

```json
{"schema":"davinci.slow-link.v1","rtt_ms":80,"link_mbps":5,"ctrl_c_samples":199,"ctrl_c_p99_ms":48,"echo_samples":400,"echo_p99_ms":40,"flood_dropped":139937,"window_bytes":65536}
```

The control event is 48 bytes on the flooded pane, and the echo is 32 bytes on
a second pane. The harness fails when either p99 exceeds `rtt_ms + 100` (180 ms
here). A flooding pane produces far more bytes than the link can carry, so the
harness drops old flood output while preserving interactive events, matching
the daemon's catch-up behavior.

## What this proves and what it leaves to P17.8

Proved here:

- the adaptive window stays at or near the bandwidth-delay product instead of
  filling a multi-megabyte tail;
- a second pane's echo is not starved by a flooding pane sharing the link;
- an interactive event on the flooding pane remains bounded by the link model;
- the acknowledgment accounting survives a long run without a gap or overflow.

Not proved here: SSH, askpass/host-key UI, real process scheduling, a PTY on a
second Mac, snapshot restore cost, renderer cost, or sleep/wake. P17.8 owns the
real two-Mac proof and the 1,000 random disconnects. P17.1 owns the SSH
transport. Run this harness plus `scripts/check` before handing P17.4 off.
