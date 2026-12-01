---
name: terminal-engine
description: Integrate or update libghostty-vt, snapshots, terminal effects, rendering state or mirror synchronization.
---

# Terminal engine

Use the headers from the exact pinned release; similarly named APIs changed between releases. Calls stay in `src/terminal/`.

1. Check each result, handle lifetime, allocator and borrowed pointer.
2. Enable continuation tracking before input. Set the decoder limit and retain continuation.
3. Daemon terminal: install reply/effect callbacks. Copy borrowed data and enqueue it; do not re-enter or block.
4. Mirror terminal: leave reply/effect callbacks unset.
5. Disable image file, temporary-file and shared-memory media. Bound direct images and scrollback.
6. On attach: apply the view's size, snapshot, subscribe, in one turn. A resize before history FINISH loses history: request a fresh snapshot once resizing settles. Couple snapshot sequence N to subscription starting at N+1.
7. Treat snapshots as untrusted and engine-build-specific. Never compare raw snapshots.
8. Serialize terminal mutation; render from copied state.

Differential test: feed A to a random byte; snapshot A to B; feed the same output/resizes to both; decode and re-encode both; compare. Include split UTF-8, control sequences, alternate screen, reflow, history restore and images. Update the pin only with notices, API diff, differential tests and benchmarks.
