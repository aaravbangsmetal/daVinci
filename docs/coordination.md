# Coordination

GitHub issues and draft PRs are live status. This file contains the process, not a task board.

## Claim

1. Pick an unblocked package and its issue. If it has an owner, coordinate there.
2. Comment with the base commit, owned paths, dependencies and expected interface.
3. Create one branch/worktree for it. A second contributor may review, test or take a split issue with disjoint paths.

Don't rename branches or revert another contributor's work. Coordination messages are requests, not proof that a check passed.

## Shared contracts

`docs/protocol.md`, `include/`, build files, package ownership and persistence schema require a small contract PR before dependent implementations. One package owner lands it; others rebase. Generated files change only through their source.

Roles for a large parallel push:

| Role | Responsibility |
|---|---|
| Maintainer | Accepts contracts, resolves conflicts, merges |
| Package owner | Implements one package and tests it |
| Verifier | Reproduces on a clean checkout; does not implement the same change |
| Security reviewer | Required for protocol, clipboard, persistence, process or update changes |

## Handoff

```text
Package and base commit:
What changed:
Contract changes:
Checks run and results:
Checks not run:
Known risks:
Next dependent package:
```

Commit before handoff when authorized. Never place secrets, terminal output or local paths in handoffs.

## Conflicts

Stop when another active branch owns the needed path or when docs and code disagree. Put a concrete proposal in the package issue. Correctness and data safety decide first; then the smaller public contract; then a measured result.
