# Budget gates

P15.1 turns the targets in [testing](../../docs/testing.md) and the baselines
recorded in [evidence](../../docs/evidence.md) into checks that fail a change
instead of leaving the numbers to be read by hand. `scripts/check` runs
[`run`](run), so the hosted `check` workflow blocks a regression on every pull
request.

The gate only compares a harness report with [`baselines.json`](baselines.json).
It does not measure anything itself, so a report has to be produced by the
harness named below.

## Gates

| Measure | Limit | Harness | Profile |
|---|---|---|---|
| Idle pacing wait, p99 | 1,000 µs (the fast path, not a frame wait) | [`tests/pacing`](../pacing/README.md) | ci and release |
| Visible frame work, p50 | 8,000 µs | [`tests/pacing`](../pacing/README.md) | ci: 2×, release: strict |
| Visible frame work, p99 | 8,000 µs | [`tests/pacing`](../pacing/README.md) | ci: 6×, release: strict |
| Parse latency, p99 | 3× the worst recorded baseline | [`tests/bench`](../bench/README.md) | ci and release |
| Snapshot encode, p99 | 3× the worst recorded baseline | [`tests/bench`](../bench/README.md) | ci and release |
| Snapshot decode, p99 | 3× the worst recorded baseline | [`tests/bench`](../bench/README.md) | ci and release |
| Socket round trip, p99 | 3× the worst recorded baseline | [`tests/bench`](../bench/README.md) | ci and release |
| Idle energy, projected day | 1% of design capacity | [`tests/power`](../power/README.md) | release |
| Idle app + daemon CPU | 0.5% of one core | [`tests/power`](../power/README.md) | release |
| Ten pages + ten terminals | 640 MiB | browser memory probe | release |

The CI profile gives the median frame work a 2× allowance and the p99 a
6× allowance for scheduling spikes on a shared hosted runner; the release
profile uses the target for both. The wider CI allowance follows the
measurements in issue #354: the same commit passed on its pull request and
then measured 12.2–13.5 ms p50 and 40.6–41.6 ms p99 on the hosted runners.
The release targets are unchanged. The structural idle-pacing check and every
sample-count requirement are never scaled. The release profile uses the target itself. The terminal limits use a
3× allowance over the worst of the three recorded runs because those runs were
taken under high host load; they catch order-of-magnitude regressions rather
than normal variation.

Every pacing case must present at least 500 frames. The harness presents 600
frames idle, about 700 saturated and about 810 mixed, so the nearest-rank p99
is one of the six or seven worst frames. The gate also runs the pacing harness
three times and checks the median of each case's p50 and p99 across the runs,
so one loaded or stalled run cannot fail it. This follows issue #390: with the
old 50-frame minimum the saturated p99 was the single worst frame, and one
175 ms scheduler stall failed the gate while the same commit passed on a
re-run. After the sample bump a hosted run still measured 48,001.6 µs on
120 Hz idle against the 48,000 µs limit, while the three other hosted runs of
the same code measured 9.3, 17.7 and 22.5 ms on that case. Every run still has
to meet the sample counts and the idle fast path.

The parser also requires the expected schema and sample counts, so an empty,
truncated or wrong report fails instead of passing.

## Commands

Run the gate the way CI does:

```sh
tests/budgets/run
```

Run only the checker's own success and failure cases:

```sh
tests/budgets/run --self-test
```

Check reports produced elsewhere:

```sh
tests/budgets/run --pacing pacing-1.json --pacing pacing-2.json \
  --pacing pacing-3.json --terminal terminal.json
tests/budgets/run --profile release --power power.json
tests/budgets/run --profile release --memory memory.json
```

Pass `--pacing` once to check a single report against the release target; pass
it three times to check the median the same way CI does.

`--profile release` applies the strict pacing target. The default is `ci`
because the hosted workflow is a shared machine.

## Release checklist

CI runs the pacing, terminal and power-threshold checks. Two gates need
hardware a hosted runner cannot supply, so the release checklist runs them on
the release Mac and checks the saved report:

1. **Idle power.** On battery with Low Power Mode off, start the daemon and
   app, then run the probe with the real PIDs:

   ```sh
   tests/power/run --require-battery --duration 120 \
     --pid daemon=<pid> --pid app=<pid> > power.json
   tests/budgets/run --profile release --power power.json
   ```

   A projection of 1% or more fails, as does a non-battery or charging run.

2. **Browser memory.** Follow the method in
   [evidence](../../docs/evidence.md#p127-browser-memory-baseline): ten browser
   pages plus ten terminal panes, app physical footprint plus the WebKit
   content RSS. Save only the sum, never page content:

   ```sh
   cat > memory.json <<'JSON'
   {"schema": "davinci.memory.v1", "total_mib": 322}
   JSON
   tests/budgets/run --profile release --memory memory.json
   ```

   The recorded budget is 640 MiB. A change that needs more is a product
   decision with a new measurement, not a quiet limit bump.

## Changing a baseline

A baseline moves only with a recorded measurement on the stated hardware and
power state. Put the new numbers in [evidence](../../docs/evidence.md), update
[`baselines.json`](baselines.json) and explain why in the PR. Never weaken a
target in the same change that misses it. A harness fix that changes what is
measured also updates the method note before the numbers.

## Limits

- Timing gates use real clocks on a shared machine. They catch a structural
  regression, not a 10% drift; compare controlled runs when the difference
  matters.
- The pacing report is frame-request-to-present on a virtual clock. It does not
  measure compositor scanout or a real keyboard event.
- The terminal report has no attached client, renderer or remote link.
- Power and memory remain release checks because CI has no battery and no
  reproducible ten-pane session. The report files make the result reviewable
  without logging terminal contents, input, environment values or tokens.
