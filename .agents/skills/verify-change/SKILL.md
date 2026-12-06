---
name: verify-change
description: Verify a daVinci change before review, handoff or release.
---

# Verify

1. Review the full diff against the task and `docs/architecture.md`; confirm paths and contracts are owned.
2. Run documented format, build, unit and affected integration checks. If commands do not exist, say so.
3. Exercise failure paths, not only success. For app work, launch the app.
4. Run differential/fuzz tests for engine or protocol changes; budgets for hot paths; signed checks for lifecycle/privacy.
5. Check bounds, partial cleanup, ordering, untrusted input, logs, secrets and duplicate effects.
6. Check new material's origin and licenses; update `THIRD_PARTY_NOTICES.md` for dependencies.
7. For UI changes: run `scripts/design-lint`; check light/dark, 1×/2×, Reduce Motion and Increase Contrast; run the render pixel assertions and SDK check from `docs/testing.md` when they exist, and say so when they do not.
8. Update affected docs. Use the handoff form in `docs/coordination.md`; list unrun checks.

Return failures precisely. Do not hide them by weakening a test or budget.
