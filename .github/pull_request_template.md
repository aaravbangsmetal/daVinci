## Summary

<!-- What changed, why, and any tradeoffs? For phase work, include the task ID, base commit, owned paths, and any shared contract changes. Use `type(scope): summary (PX.Y)` as the PR title for phase work. -->

## Agent

<!-- Which coding agent and model wrote this change, e.g. `Claude Code, Claude Opus 5.5`. Write `none` if you wrote it by hand. -->

## Related issue

<!-- Use `Fixes #123` or `Closes #123` here if this PR completes the issue and targets main. Use `Refs #123` for partial work. Link any follow-up issues. -->

## Testing

<!-- List the commands and results, including `scripts/check` when available, or `zig build fmt-check`, `zig build`, and `zig build test`. Include manual verification and any skipped checks with reasons. -->

## Checklist

- [ ] Followed `AGENTS.md` and `CONTRIBUTING.md`, including ownership and architecture rules
- [ ] I read the whole diff and can answer questions about it
- [ ] Tests cover failure or boundary behavior
- [ ] Contracts, docs and notices updated if needed
- [ ] No secrets, terminal contents or unapproved third-party material
- [ ] UI evidence or performance numbers included where relevant

## UI evidence (delete if not UI)

- [ ] Light and dark captures (2×)
- [ ] Reduce Motion and Increase Contrast checked
- [ ] `scripts/design-lint` passes
- [ ] `scripts/design-shot` before/after attached when chrome changed
- [ ] New tokens documented in docs/design.md
