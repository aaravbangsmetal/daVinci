# Local protocol v0

Draft contract. It becomes v1 when two independently tested endpoints implement it. The protocol runs over any reliable byte stream; remote use carries it through SSH. Locally it is one user-only `AF_UNIX` stream at `~/Library/Application Support/daVinci/run/davincid.sock`. Reject a path that does not fit macOS's 104-byte address field.

## Frame

Little-endian, fixed 24-byte header:

| Offset | Type | Field |
|---:|---|---|
| 0 | `u32` | payload length |
| 4 | `u8` | type |
| 5 | `u8` | flags, zero in v0 |
| 6 | `u16` | reserved, zero |
| 8 | `u64` | stream ID, zero for control |
| 16 | `u64` | sequence, or zero |

Default maximum payload is 1 MiB. Decode field by field; never cast a packed struct from the wire. Unknown types, nonzero reserved fields and invalid lengths close the connection.

## Types

| ID | Name | Direction | Payload |
|---:|---|---|---|
| 1 | `HELLO` | C→D | JSON: versions, client kind, engine build ID |
| 2 | `WELCOME` | D→C | JSON: selected version, daemon ID, limits, engine build ID |
| 3 | `REQUEST` | C→D | JSON: request ID, method, parameters |
| 4 | `RESPONSE` | D→C | JSON: request ID, result or structured error |
| 5 | `EVENT` | D→C | JSON model event; own sequence |
| 16 | `SNAPSHOT_BEGIN` | D→C | size, snapshot byte length, pane epoch |
| 17 | `SNAPSHOT_CHUNK` | D→C | snapshot bytes |
| 18 | `SNAPSHOT_END` | D→C | empty |
| 19 | `OUTPUT` | D→C | raw bytes |
| 20 | `RESIZE` | D→C | columns, rows, cell pixel width and height |
| 21 | `RESET` | D→C | reset reason |
| 22 | `EXIT` | D→C | normalized exit code or signal |
| 23 | `RESYNC` | D→C | reason; current subscription ends |
| 25 | `INPUT_ACK` | D→C | last accepted input number |
| 32 | `INPUT` | C→D | committed text or raw bytes |
| 33–37 | `KEY`, `MOUSE`, `PASTE`, `FOCUS`, `VIEW_SIZE` | C→D | see P3.2 in [phases](phases.md) |

Integers inside binary payloads follow the same explicit little-endian rules. Payload tables are in P3.2 of [phases](phases.md).

`OUTPUT_ACK` (38, C→D) reports applied sequence and consumed bytes; see P3.5 in [phases](phases.md).

## Attach

```text
C → REQUEST pane.attach(pane_id, view_size)
D → RESPONSE(stream_id, epoch)
D → SNAPSHOT_BEGIN(sequence=N, epoch)
D → SNAPSHOT_CHUNK... → SNAPSHOT_END
D → OUTPUT/RESIZE(sequence=N+1...) 
```

Live events may be interleaved after `SNAPSHOT_BEGIN`, but apply only after the snapshot reaches its renderable point. The client buffers within a limit, checks contiguous sequences and reattaches on overflow or a gap. Epoch changes whenever pane history is reset or sequence continuity is lost.

Control work has priority over snapshot chunks; chunks from panes rotate fairly. `INPUT` has no automatic retry, so reconnecting cannot type a command twice.

## Compatibility

- Control API versions are negotiated.
- Terminal attachment requires equal engine build IDs. Snapshot format is not covered by the engine's ABI promise.
- On mismatch, the CLI may manage sessions and request plain text, but must not decode the snapshot.
- App updates ship a matching daemon. Ask before restarting a daemon with live sessions.
- V1 additions use new types or optional JSON fields. Never change an existing field's meaning.

## Initial methods

`server.status`, `window.list/create/rename/close`, `tab.create/close/move`, `pane.create/split/close/undo/resize/read/send/wait/attach/detach`, `browser.navigate` (updates the saved URL), `server.stop`.

Destructive requests state their target IDs and a precondition revision. Errors contain a stable code, safe message and optional retryability; callers do not parse messages.

## Limits

Publish these in `WELCOME`: frame size, clients, sessions, panes, request depth, queued bytes per stream/client, input bytes, snapshot bytes and image bytes. Check addition and multiplication before allocation. A slow handshake and a partial frame have deadlines.
