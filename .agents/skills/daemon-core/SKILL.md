---
name: daemon-core
description: Implement or review daVinci PTY, child-process, kqueue, window-state or persistence code.
---

# Daemon core

Read `docs/architecture.md`, `docs/evidence.md` and the task in `docs/phases.md`.

1. Write down ownership and shutdown order for each descriptor and allocation.
2. Make PTYs/sockets nonblocking and close-on-exec. Handle `EINTR`, `EAGAIN`, EOF and partial writes.
3. Keep PTY draining independent of clients. Bound every queue and bytes processed per loop turn.
4. Spawn with `posix_spawn` as P1.1 specifies; raise `RLIMIT_NOFILE`. Children get a new session, controlling TTY, default signals and no unrelated descriptors.
5. On child exit, drain, then reap, then publish exit. Consider descendants that retain the PTY.
6. Register kqueue interest after state can safely receive events; remove it before freeing state.
7. Perform disk work on immutable data; commit atomically.

Test signal exit, immediate exit with output, descendants, full input queue, half-closed peer, stale events, flood fairness and injected allocation/I/O errors. Use public OS APIs, not another project's implementation.
