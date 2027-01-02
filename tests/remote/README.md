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

## What this proves

Proved here:

- the adaptive window stays at or near the bandwidth-delay product instead of
  filling a multi-megabyte tail;
- a second pane's echo is not starved by a flooding pane sharing the link;
- an interactive event on the flooding pane remains bounded by the link model;
- the acknowledgment accounting survives a long run without a gap or overflow.

Not proved here: SSH, askpass/host-key UI, real process scheduling, a PTY on a
second Mac, snapshot restore cost, renderer cost, or sleep/wake. P17.8 owns the
real two-Mac proof. P17.1 owns the SSH transport.

## Random disconnect proof

P17.8's automated half lives in the client suite, not in this directory:

```sh
zig build test
```

The test `1,000 seeded random disconnects recover the screen and never replay
input` in `src/client/connection-test.zig` cuts the transport during the
handshake, attach response, snapshot, live output and a queued input frame. It
then reconnects and requires READY with the expected screen. Input queued on a
dead connection is reported incomplete and must not appear on the next one.
The run is seeded, so a failure reproduces. The manual two-Mac guest-account
run is in [`docs/remote.md`](../../docs/remote.md#proof).

## Live bridge disconnect

```sh
tests/remote/reconnect
```

This starts a private daemon and real terminal pane on one Mac. The client uses
its usual remote subprocess and pipe handling, with a test shim that runs
`davincid bridge` locally in place of SSH. The test stops that bridge, keeps
its replacement waiting and confirms that a second viewer can still use the
pane. The original client then reconnects through the replacement bridge. Its
existing pane handle must show the output generated during the outage, accept
new input once and omit the input queued while disconnected.

The existing seeded client test covers interruptions at arbitrary frame
boundaries. This run covers one complete bridge outage against live processes.
The two-Mac SSH, sleep and network-change check is still in
[the manual proof procedure](../../docs/remote.md#proof).
