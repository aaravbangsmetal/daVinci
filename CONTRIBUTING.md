# Contributing

## Start

1. Read the [architecture](docs/architecture.md).
2. Choose a ready task in [phases](docs/phases.md).
3. Find or open its issue and say you are taking it. For a new feature, agree on scope first.
4. Branch from `main`, keep the change focused and open a draft PR early.

Requirements: macOS on Apple silicon or Intel, Zig 0.17.x and Apple's Command Line Tools. Full Xcode is optional, for GPU profiling, Instruments and UI tests. P0 will pin exact versions and add build commands.

## A change is ready when

- It meets the task's **Done when** conditions and flips its checkbox.
- Tests cover success, failure and boundary cases. Bug fixes include a regression test.
- Relevant checks in [testing](docs/testing.md) pass.
- Affected docs change in the same PR.
- The PR states what was run and what was not.

UI changes need screenshots in light and dark mode and an accessibility check. Performance claims need before/after numbers, hardware and method.

## Design changes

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

- **Branch:** `<type>/<task-id>-<slug>`, e.g. `feat/p1.1-pty-spawn`.
- **Commits on a branch:** many small Conventional Commits, e.g. `feat(pty): open master nonblocking`, `test(pty): cover exit drain`.
- **PR title** (becomes the squash commit on `main`): Conventional Commit plus task ID, e.g. `feat(pty): spawn shells in PTYs (P1.1)`.
- Breaking change: `!` after the type and a `BREAKING CHANGE:` footer.

## Merging

Commit freely on your branch. Keep PRs small, squash merge into `main`, and never reuse a merged branch.

## Review

Reviewers check correctness, ownership, bounds, failure cleanup, compatibility and tests, in that order. Protocol, security and persistence changes need maintainer approval.

Be respectful; see the [code of conduct](CODE_OF_CONDUCT.md). Report vulnerabilities through [SECURITY.md](SECURITY.md), never a public issue.
