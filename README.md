# daVinci

A native macOS terminal multiplexer with tabs, splits and built-in browser panes.

Your programs run in a background daemon, so they keep running when a window closes or the app quits. A native app shows them, and a CLI can control the same sessions.

> **Status: design stage.** There is no usable build yet. See the [phases](docs/phases.md).

## How it works

```text
daVinci.app ──┐                      ┌── PTY ── zsh
              ├── Unix socket ── davincid ── PTY ── editor
davinci CLI ──┘                      └── PTY ── build
```

- `davincid` (Zig) owns PTYs, sessions and the authoritative terminal state.
- `daVinci.app` (Swift, AppKit, Metal) keeps a synchronized copy of each visible terminal and draws it. It also hosts browser panes using WebKit.
- Windows can live on another Mac, over SSH.
- `davinci` (Zig) exposes the same API to people and scripts.

Terminal emulation is provided by [libghostty-vt](https://lib.ghostty.org/), an MIT-licensed library.

## What survives

| Event | Running terminal programs | Layout and saved history |
|---|---|---|
| Window closed, app quit or app crash | Survive | Survive |
| Mac sleeps | Pause, then continue | Survive |
| Daemon crash, logout or reboot | End | Restored with new shells |

Browser panes restore their URL; live page state ends with the app. These are design requirements, not shipped features.

## Documentation

| Read | For |
|---|---|
| [Product](docs/product.md) | Scope, users and what we will not build |
| [Architecture](docs/architecture.md) | Components, ownership, invariants |
| [Protocol](docs/protocol.md) | Daemon/client contract |
| [Remote](docs/remote.md) | Using another Mac over SSH |
| [macOS](docs/macos.md) | App, rendering, lifecycle, permissions |
| [Testing](docs/testing.md) | Required tests and performance budgets |
| [Evidence](docs/evidence.md) | What we measured, and what is unproven |
| [Decisions](docs/decisions.md) | Why the design is this way |
| [Phases](docs/phases.md) | What to build, in what order, and what is done |
| [Coordination](docs/coordination.md) | Running many contributors or agents at once |

Contributing: [CONTRIBUTING.md](CONTRIBUTING.md). Coding agents: [AGENTS.md](AGENTS.md). Security: [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Dependency licenses: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
