# Contributing

## Find and claim work

1. Read the [architecture](docs/architecture.md).
2. Look for [`good first issue`](https://github.com/aaravbangsmetal/daVinci/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22good%20first%20issue%22) or [`help wanted`](https://github.com/aaravbangsmetal/daVinci/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22help%20wanted%22). For a phase task, check its dependencies and make sure nobody has an open PR for its task ID.
3. Use the existing issue and comment that you're taking it. If someone has already claimed it, pick another issue. If it has no issue, open one using the Task template. Agree on scope with a maintainer before starting a new feature.
4. Start a fresh branch from `main`. If you lack write access, push the branch to your fork and open the PR against daVinci's `main`. Open a draft PR early to record the claim.

A claim with no draft PR, commit or comment for 7 days lapses, and anyone can take the issue after saying so on it. Keep at most three open PRs at a time unless a maintainer asks for more.

Use the [issue chooser](https://github.com/aaravbangsmetal/daVinci/issues/new/choose) for bugs, feature ideas, and implementation tasks. Search for duplicates first. Use [private reporting](SECURITY.md) for vulnerabilities.

## Open and track a pull request

- Follow the [PR template](.github/pull_request_template.md). State what changed, why, and how you verified it. Include the phase task ID, base commit, owned paths and interface changes when applicable.
- Use `Fixes #123` or `Closes #123` in the PR description when merging to `main` should close the issue. Use `Refs #123` for partial work or a related issue that should stay open.
- Keep blockers and handoff notes on the linked issue or PR. If you stop working on it, say so there so someone else can claim it. Open follow-up issues for work left outside the PR and link them in the PR.
- Use [phases](docs/phases.md) to track completed phase tasks and open PRs to track work in progress. Follow [coordination](docs/coordination.md) for ownership and shared contracts.
- A maintainer approves CI for a first-time contributor's PR. Later PRs run CI on their own.

## Working with coding agents

Most changes here are written by coding agents. That is welcome, and the person who opens the PR is still its author.

- Point the agent at [AGENTS.md](AGENTS.md) and the skill for its area before it writes code.
- One agent, one issue, one branch, one PR. Don't let an agent bundle unrelated fixes, reformat untouched code or rewrite docs it wasn't asked to change.
- Read the whole diff before you open the PR, and be ready to answer review questions about it yourself.
- Name the agent and model in the PR template.
- Agents open and update their own PRs and comment on their own issues. They never merge, approve, enable auto-merge, close or edit other people's issues and PRs, or push to someone else's branch.
- Changes to `.github/`, `scripts/check`, build files, `include/`, `docs/protocol.md` or dependencies need a maintainer's agreement on the issue first.

## A change is ready when

- It meets the agreed acceptance criteria. For a phase task, check off only that task once its **Done when** conditions pass.
- Tests cover success, failure and boundary cases. Bug fixes include a regression test.
- Relevant checks in [testing](docs/testing.md) pass.
- Affected docs change in the same PR.
- The PR states what was run and what was not.

Use macOS 14 or later, the exact Zig version in [.zig-version](.zig-version), and Apple's Command Line Tools. Full Xcode is optional for GPU profiling, Instruments and UI tests.

Run `scripts/check` before marking a PR ready. It runs what CI runs. Record results and any checks that couldn't run. A maintainer reviews the PR and verifies the applicable checks before squash merging. `main` requires the `check` job to pass before anything merges.

UI changes follow [Design and UI changes](#design-and-ui-changes). Performance claims need before/after numbers, hardware and method.

## Design and UI changes

- Read [design](docs/design.md) before touching a view.
- Every new surface needs a recipe in `docs/design.md` and tokens in `DesignTokens.swift`; document new tokens in the same PR.
- `scripts/design-lint` passes. Remove baseline lines for violations you fix.
- Attach captures in light and dark at 2×, with before/after when chrome changes.
- Check the accessibility and appearance matrix in `docs/design.md`: Increase Contrast, Reduce Motion, 1× and 2×, VoiceOver, full screen and split screen.
- Implement Apple's platform patterns; do not copy another product's layout. See [originality](#originality).

## Architecture decisions

Add an entry to [decisions](docs/decisions.md) before implementing a change to process ownership, protocol, persistence format, a dependency or a security boundary.

## Originality

Studying published behavior and architecture is fine. Copying is not.

- Write implementations from our docs, operating-system documentation, protocol specifications and public library APIs.
- Do not paste or translate source from another terminal or multiplexer, including code with a permissive license.
- Do not copy names, icons, themes, text, layouts or other distinctive presentation.
- Use a dependency through its public API and retain its license notice. Name it only where necessary: imports, build metadata, attribution and technical integration docs.
- Do not describe daVinci as a version, clone or replacement of another product.
- Disclose the source and license of any third-party material.
- You are responsible for AI-generated code. Understand it, test it and confirm its origin is acceptable.

Contributions are licensed under the repository's [MIT license](LICENSE).

## Names

[Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary`, lowercase, imperative, no period.

| Type | For |
|---|---|
| `feat` | new behavior |
| `fix` | bug fix |
| `perf` | speed or memory |
| `refactor` | no behavior change |
| `test` | tests only |
| `docs` | documentation only |
| `build` | build system or dependencies |
| `ci` | CI configuration |
| `chore` | anything else |

Scopes: `pty`, `terminal`, `protocol`, `model`, `persist`, `daemon`, `client`, `cli`, `app`, `renderer`, `browser`, `remote`, `build`, `ci`.

- **Branch:** `<type>/<task-id>-<slug>`, e.g. `feat/p1.1-pty-spawn`. For maintenance outside a phase, use `<type>/issue-<number>-<slug>`.
- **Commits on a branch:** many small Conventional Commits, e.g. `feat(pty): open master nonblocking`, `test(pty): cover exit drain`.
- **PR title** (becomes the squash commit on `main`): Conventional Commit with the phase task ID when applicable, e.g. `feat(pty): spawn shells in PTYs (P1.1)`.
- Breaking change: `!` after the type and a `BREAKING CHANGE:` footer.

## Merging

Commit freely on your branch. Keep PRs small.

Only maintainers merge. A PR merges into `main` by squash once `check` passes and every review thread is resolved. Merged branches are kept; never reuse one.

## Review

Reviewers check correctness, ownership, bounds, failure cleanup, compatibility and tests, in that order. Protocol, security and persistence changes need maintainer approval.

Be respectful; see the [code of conduct](CODE_OF_CONDUCT.md). Report vulnerabilities through [SECURITY.md](SECURITY.md), never a public issue.
