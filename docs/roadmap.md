# Roadmap

Packages are contracts, not dates. One issue owns each package. Interfaces land before parallel implementation.

| ID | Deliverable | Depends on | Owned paths | Accepted when |
|---|---|---|---|---|
| W1 | Build, formatting, CI, dependency pin, notices, bench harness, `scripts/dev`, empty native app window | — | build files, `.github/`, `third_party/`, `scripts/`, initial `macos/` | Clean Mac without Xcode reproduces build and checks; dev app opens and relaunches on save |
| W2 | Protocol codec, payload tables, limits, golden vectors | W1 | `src/protocol/`, protocol doc | Fuzzed decoder; vectors pass from two endpoints |
| W3 | PTY lifecycle and event-loop probe | W1 | `src/pty/`, its tests | Exit/drain, signal, resize and input matrix pass |
| W4 | Engine wrapper and differential suite | W1 | `src/terminal/`, its tests | Random cuts/resizes agree after canonicalization |
| W5 | Workspace model and persistence | W1 | `src/model/`, `src/persist/` | Migration, crash-write and tree tests pass |
| W6 | Daemon integration | W2–W5 | `src/daemon/` | Survives client death; slow client remains bounded |
| W7 | Client core and CLI | W2, W4, W6 | `src/client/`, `src/cli/`, `include/` | CLI persists a real session; C ABI tests pass |
| W8 | One-pane app, LaunchAgent and CoreText | W7 | `macos/` | App quit/reopen, IME, paste, privacy spike pass |
| W9 | Metal renderer and budgets | W8 | `macos/Sources/Renderer/` | Visual and rendering budgets pass |
| W10 | Tabs, splits, size ownership, accessibility | W8 | `macos/Sources/Workspace/` | Full local multiplexer workflow passes |
| W11 | Browser panes | W5, W7, W10 | `macos/Sources/BrowserPane/` | Split, navigate and restore pass; page cannot reach native privileges; crash stays in pane |
| W12 | Search, themes, shortcuts and settings | W8, W10 | `macos/Sources/Settings/` | Terminal find and preferences work across restart |
| W13 | Harden, sign, notarize, beta | W9–W12 | release paths | Testing matrix and security review pass |
| W14 | SSH and live upgrade | W13 | separate designs required | Separate threat and failure models accepted |

Parallel start after W1: W2, W3, W4, W5. W8 has an independent throwaway signed-agent spike that should run early; do not merge prototype code into the app.

## First usable milestone

W1–W7: create a shell, detach by killing the CLI, let a command continue and reattach with the exact screen and history. No GUI is required.

## Public beta gate

W1–W13, no known session-corruption bug, all safety bounds enabled, and recovery documented for daemon failure.
