# Closing and restoring layout

P4.3 keeps a detached layout record for 30 seconds. Close events remove
layout from view while the daemon continues to own and drain the same PTY.
Undo reuses pane IDs and content. Expiry and stop hand pane IDs to the daemon
for orderly termination. The model owns the detached layout allocations
until restore, expiry or stop. The daemon owns the process and master
descriptor until the termination path finishes draining and reaping.

Retention is bounded by scope kind: a window, a tab and a pane each have one
inline slot, so the model never grows a closing list. Closing again in the
same scope destroys the older record, reports its terminal IDs through
`State.releasedTerminals` for immediate termination, and keeps the new
record. Undo selects the unexpired record with the highest close revision, or
the record named by `closed_id`, and clears its slot. Records of different
kinds coexist so nested closes restore in reverse order.

A restore that cannot keep the original position reattaches inside the
nearest live window or tab. A failure to allocate during restore leaves the
record, the layout and the revision unchanged.

Closing records exist only in memory. The model receives monotonic time from
its caller, so the grace period and its exact deadline can be tested with a
synthetic clock. A record expires when `deadline <= now`; expiry changes no
live layout, so it does not advance the revision.
