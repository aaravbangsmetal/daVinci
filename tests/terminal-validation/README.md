# Terminal verification

Fork-only validation for three independent changes against [506ca09](https://github.com/aaravbangsmetal/daVinci/commit/506ca09dee57d00548e9df1d9bc40608145ea184). The [workflow](../../.github/workflows/verify-terminal.yml) checks out each exact revision separately. This directory is outside the three upstream pull requests.

| Change | Revision | Check |
| --- | --- | --- |
| [#922](https://github.com/aaravbangsmetal/daVinci/pull/922) | `5fd527b` | Require separate INPUT frames for two keystrokes after rendering. Also run the test alone against the base implementation. |
| [#923](https://github.com/aaravbangsmetal/daVinci/pull/923) | `290256a` | Check stable viewport merges, duplicate IDs, interior changes and shared snapshots. |
| [#924](https://github.com/aaravbangsmetal/daVinci/pull/924) | `2a300ae` | Check indexed highlights, ordering and rewritten rows. |

## Reproduce the algorithm checks

Run from the verification branch root with Python 3 and assertions enabled.

```sh
python3 tests/terminal-validation/retained_model.py
python3 tests/terminal-validation/find_model.py
```

The retained model compares the shortcut to a reference merge across 465,124 exhaustive cases and 25,000 stateful steps (seed 284). The Find model checks 140,000 intermediate states and 700 finished searches (seed 284923). Both passed locally. They use synthetic data and do not execute the Swift or Zig code. The Find model uses single-character queries.

## Swift microbenchmarks

[Raw runner log](https://github.com/rishil0208/daVinci/actions/runs/53319547118/job/165124905076) · [All 30 measurements](linux-swift.csv)

The Linux job used Swift 6.4.3 with `-O` on Ubuntu 24.04 x86-64, Intel Xeon Platinum 8573C. It ran the Swift sources from each revision and removed the two macOS environment-report commands from temporary copies of the shell runners. All fixture assertions passed. Each median compares the same workload on one machine. Times are microseconds. Five full scans provide only a median. The other workloads discard ten warm-ups before collecting 100 prefix checks or 500 merge or projection samples.

At 20,000 retained rows, a one-row edit fell from 1,418.114 to 1.128 µs. With a shared snapshot the same edit fell from 1,239.605 to 205.428 µs. The dense Find projection fell from 20,862.013 to 8.228 µs. The rewrite from ERROR to OK left one stale hit on base and zero on the branch.

The index also has costs. Median dense scan time rose from 89,133 to 95,767 µs. Checking the unchanged dense prefix rose from 66.811 to 347.299 µs. Sparse results under frequent updates may gain little or regress. These isolated measurements exclude AppKit and end-to-end latency.

On macOS with Swift 6 and the base in Git history, run each benchmark in its corresponding PR checkout.

```sh
# In the #923 checkout
tests/bench/retained/run 506ca09dee57d00548e9df1d9bc40608145ea184
# In the #924 checkout
tests/bench/find/run 506ca09dee57d00548e9df1d9bc40608145ea184
```

## Interpreting macOS runs

The [unchanged macOS 26 baseline](https://github.com/rishil0208/daVinci/actions/runs/53317636816/job/165118772114) passed `scripts/check` and failed 19 checks in the separate full app suite. The PR jobs were cancelled while queued, including the [sequential macOS 26 attempt](https://github.com/rishil0208/daVinci/actions/runs/53319547118). No macOS PR pass is inferred from those runs.

The fork workflow retries on macOS 15 with SDK 26 and includes a fresh baseline on that runner. Compare exact failing check names on that same runner. The standard upstream macOS 26 check remains separate.
