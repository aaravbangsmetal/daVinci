# Many-machine client simulation

P17.10 connects one Mac to sixty-four machines, each with four panes. The
acceptance target is that idle cost stays bounded, a shared link return does
not produce a reconnect storm, and one failed machine never delays the others.

```sh
tests/many-machines/run --self-test
tests/many-machines/run --duration 5
```

The self-test drives the real `App` and `Connection` code in virtual time. The
budget run starts the real client I/O thread with sixty-four in-memory daemons
and measures this process's CPU, physical footprint and wakeups over an idle
window.

The budget report is one JSON line:

```json
{"schema":"davinci.many-machines.v1","machines":64,"panes_per_machine":4,"panes":256,"attached":64,"elapsed_ms":5003,"cpu_percent":0.001,"footprint_mib":4.6,"wakeups":92,"wakeups_per_second":18.4,"cpu_budget_percent":5.0,"footprint_budget_mib":128.0,"wakeup_budget_per_second":120.0,"pass":true}
```

The self-test prints the storm evidence:

```text
ok: simulated machines 64 with 4 panes each (256 panes)
ok: all 64 machines attached before the outage
ok: all 64 machines detached for the shared outage
ok: link return spread 64 retries over 978 ms, peak 3 in 10 ms
ok: one failing machine retried 6 times without delaying 63 healthy machines
```

## What is real

- The real `src/client/backoff.zig` phase arithmetic, `Connection` deadlines,
  `networkRestored` retry scheduling and `App` poll aggregation.
- The real client I/O thread and one `Connection` per machine.
- The real protocol handshake, attach response and snapshot decode for every
  machine; all sixty-four mirrors reach READY.
- `proc_pid_rusage(RUSAGE_INFO_V6)` supplies CPU, physical footprint and
  package/interrupt wakeups for this process only.

## What is simulated or absent

- Each daemon is an in-memory peer. No SSH process, second Mac, PTY or
  renderer runs here; P17.8 owns the real two-Mac proof.
- Each simulated daemon models four panes, but the client attaches the active
  pane for a window. The other three panes stay daemon-side, matching the one
  machine per window decision (D19).
- The link return is a generation change on the in-memory network, not a real
  Wi-Fi or SSH transition.
- The wakeup count includes the harness's own 50 ms poll cadence. It is a
  bound on idle work, not a claim about AppKit or WindowServer.

## Budgets and pass condition

A budget run passes when all sixty-four machines are attached and:

| Measure | Budget |
|---|---:|
| Client CPU | 5% of one core |
| Client physical footprint | 128 MiB |
| Idle wakeups | 120 per second |

The recorded run is in [evidence](../../docs/evidence.md#p1710-many-machines).
One fixed poll tick covers the whole fleet: a connected idle machine schedules
no timer of its own, so idle wakeups do not grow with the machine count.
