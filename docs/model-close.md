# Closing and restoring layout

P4.3 keeps a detached layout record for 30 seconds. Close events remove
layout from view while the daemon continues to own and drain the same PTY.
Undo reuses pane IDs and content. Expiry and stop hand pane IDs to the daemon
for orderly termination. The model owns the detached layout allocations
until restore, expiry or stop. The daemon owns the process and master
descriptor until the termination path finishes draining and reaping.

Closing records exist only in memory. The model receives monotonic time from
its caller, so the grace period and its exact deadline can be tested with a
synthetic clock.
