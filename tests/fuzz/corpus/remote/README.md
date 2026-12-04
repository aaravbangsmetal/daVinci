# Remote-daemon corpus

Each file is a synthetic frame stream a hostile remote daemon could send to a
client. Every byte is generated from the frame layout in
[protocol](../../../../docs/protocol.md); nothing is recorded from a real
machine, terminal, clipboard or SSH session.

The replay test in [`../../protocol.zig`](../../protocol.zig) decodes each
stream both contiguously and split and requires the same allocation and leak
invariants. The client-level behavior those streams must not cause is checked
in [`src/client/hostile-test.zig`](../../../../src/client/hostile-test.zig),
which feeds hostile frames through the connection, snapshot restore and mirror
paths.

| File | What it covers |
|---|---|
| `welcome.hex` | WELCOME with every advertised limit at an extreme |
| `attach-response.hex` | RESPONSE with an out-of-range stream, epoch and window |
| `snapshot-begin.hex` | SNAPSHOT_BEGIN with both flags and an impossible length |
| `snapshot-chunk.hex` | SNAPSHOT_CHUNK bytes that are not a terminal snapshot |
| `output-effects.hex` | bell, title, cwd, clipboard, hyperlink and image escapes |
| `event.hex` | an EVENT that looks like a local clipboard or notification request |
| `resize.hex` | RESIZE with an invalid zero grid |
| `exit.hex` | EXIT with an unknown kind and the smallest signed code |
| `resync.hex` | RESYNC naming no known reason |
| `oversized.hex` | a declared payload above the fixed frame limit |

Add a seed only when it is generated from the protocol layout. Never add a
captured session.
