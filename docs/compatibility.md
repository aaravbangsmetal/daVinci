# Compatibility

Last measured 4 Dec 2026. This page records what has been exercised and every
known gap. A **Gap** row means nobody has verified that case on this build; it
does not mean the case is known to fail.

| Mark | Means |
|---|---|
| **Exercised** | Ran on the host recorded in [evidence](evidence.md#p155-compatibility-probes), or in the repository test suite, and matched the expected result. |
| **Partial** | Part of the case ran; the rest is listed as a gap. |
| **Gap** | Not exercised. Do not assume it works. |
| **Unsupported** | This build rejects the operation or does not contain the feature. |

## The largest gap: panes are not exposed yet

The daemon in this build implements only `server.status` and `server.stop`.
`davinci new` and `davinci ls` exit `1` with `davinci: unsupported: The daemon
does not implement this method yet.` Pane creation, listing, attach and input
are not wired to the control API.

Rows marked **Exercised** below were measured at the libghostty-vt boundary: a
program ran in a real PTY at 100×30, its raw output was fed to the pinned
libghostty-vt 1.0.2 through its public C API, and the plain-text screen was
checked. They show the engine handles the program's output. They do not show a
daVinci pane, the app renderer, the input path or the resize path. Until those
control methods land, every program is still a gap end to end.

## Editors

| Program | Status | Exercised | Known gap |
|---|---|---|---|
| vim 9.1 | **Exercised** | Opened, inserted text, wrote and quit with `:wq`; saved file matched; alternate screen entered; mouse reporting enabled. | No visible pane or app redraw; no real key, click or resize; colors, swap files and plugins not checked. |
| nano | **Exercised** | Opened, inserted text, wrote out and exited; saved file matched. | No visible pane or app redraw; no real key, click or resize. |
| vi | **Gap** | `vi` resolves to vim 9.1 on this host but was not driven separately. | Same as vim plus any behavior specific to the `vi` invocation. |
| Neovim, Emacs, Helix | **Gap** | Not installed and not run. | Startup, TUI, mouse, clipboard and plugin behavior all unverified. |

## Pagers

| Program | Status | Exercised | Known gap |
|---|---|---|---|
| less | **Exercised** | First screen rendered; `/` search reached a later line; `q` exited. | Paging, horizontal scroll, follow mode, colors and resize not exercised. |
| more | **Exercised** | First screen rendered; `q` exited. | Scrolling and prompts not exercised. |
| man (through less) | **Exercised** | Formatted `less(1)` rendered and exited on `q`. | Other pages, `MANPAGER` variants and wide tables not exercised. |
| bat, most, delta | **Gap** | Not installed and not run. | All behavior. |

## Prompts and shells

| Case | Status | Exercised | Known gap |
|---|---|---|---|
| POSIX `sh` prompt and `read` | **Exercised** | Prompt text rendered; a replied line was echoed back by the program. | No shell integration or prompt marker from daVinci. |
| zsh or bash login shell with prompt integration | **Gap** | Nothing. | `davinci wait --prompt`, prompt marks, command start and exit reporting all need pane control and are unverified. |
| fzf, starship, Powerlevel10k and similar prompt tools | **Gap** | Not installed and not run. | All behavior, including narrow-width fallback and redraw. |
| Large paste and bracketed paste | **Gap** | Nothing. | No input path through a pane; multiline, cancel and bounded-queue behavior unverified. |

## Full-screen programs

| Program | Status | Exercised | Known gap |
|---|---|---|---|
| top (one-shot) | **Exercised** | `top -l 1` header and process columns rendered. | Live interactive updates and resize not exercised. |
| GNU screen | **Partial** | Alternate screen was entered. | Detach and reattach, nested terminals, status line and clean exit not exercised. |
| tmux, htop, ncurses forms and other TUIs | **Gap** | Not installed and not run. | All behavior. |
| Full-screen redraw during resize | **Gap** | Nothing. | No pane resize path exists yet; no mixed-size output was measured. |

## Agents

| Agent | Status | Exercised | Known gap |
|---|---|---|---|
| Claude Code, Codex CLI, Gemini CLI, Cursor Agent | **Gap** | The executables exist on the host but were not run. A paid or authenticated agent session is outside this task's scope. | Trust prompts, alternate screen, progress UI, paste, mouse and long output are unverified. |

## SSH and remote

| Case | Status | Exercised | Known gap |
|---|---|---|---|
| OpenSSH client | **Exercised** | `ssh -V` reported `OpenSSH_10.2p1, LibreSSL 3.3.6`. | Version only; no connection was made. |
| SSH session inside a pane | **Gap** | Nothing. | No pane control path; password and host-key prompts, resize and reconnect unverified. |
| daemon on another Mac over SSH | **Gap** | The P17.1 SSH transport, P17.2 remote install and P17.3 machine plumbing are on `main` and covered by their unit tests, but no two-Mac run was recorded and this host runs no `sshd`. | End to end is unverified: pane attach is not wired to the control API in this build and no real second Mac was used. Host-key change, latency, loss and reconnection need the [two-Mac run](remote.md#proof). |

## Container shells

| Case | Status | Exercised | Known gap |
|---|---|---|---|
| Docker, Podman or Apple `container` | **Gap** | No container runtime is installed on the host. | Runtime startup, socket forwarding and resource limits unverified. |
| Interactive shell inside a container | **Gap** | Nothing. | TTY forwarding, resize, colors, paste and exit status unverified. |

## Terminal conformance

| Case | Status | Exercised | Known gap |
|---|---|---|---|
| Smoke sequences through the engine | **Exercised** | Cursor addressing, erase in line, tab stops, wide CJK, combining marks and alternate-screen restore produced the expected text. | A smoke probe, not a conformance suite. |
| vttest, esctest or another published conformance suite | **Gap** | Not installed and not run. | Full cursor, edit, mode, charset and boundary coverage missing. |
| `xterm-256color` terminfo | **Partial** | The host has the entry, and the daemon sets `TERM=xterm-256color`, `COLORTERM=truecolor` and `TERM_PROGRAM=daVinci` in source. | Not confirmed through a live pane; `infocmp` capability-by-capability checks not run. |
| Mouse reporting (P9.2) | **Gap here** | The P9.2 tests pass on `main`; this probe only saw vim enable mouse reporting in its output. | No real click, drag, momentum scroll or alternate-screen scroll was injected through a pane. |
| Graphics, undercurl, hyperlinks and synchronized output | **Gap** | Engine tests cover parts of this, but no program-level run was recorded. | Kitty and Sixel images, undercurl, OSC 8, synchronized output and image limits are unverified in a pane. |
| IME, dead keys and secure input | **Gap** | Nothing. | All app input behavior; this task did not exercise the Swift input path. |

## Platforms and architectures

The build targets macOS 14 or later. The measured host is one machine, so a
supported version below is not a claim about every Mac.

| Platform | Build | Run | Status |
|---|---|---|---|
| macOS 26.5.1 (25F80), arm64 | Native Zig 0.17.1 build | Mac14,2 with Apple M2, program probes and `zig build test` | **Exercised** |
| macOS 14, 15 and 16 | Deployment target is macOS 14 | Not run | **Gap**; older systems are untested. |
| arm64 | `zig build` | Native probes and tests | **Exercised** |
| x86_64 | `zig build -Dtarget=x86_64-macos` produced `x86_64` binaries | No Intel hardware; cross tests under Rosetta 2 were 138/139 | **Partial**; the build is exercised, but native Intel runtime is a gap. |

The universal release bundle is built and checked by the packaging work in
[release](release.md); that is a build result, not a runtime compatibility test.

## Recording a gap

When a program fails or looks wrong, record the exact program version, terminal
size, the sequence that triggered it, and whether the daemon or the app was
involved. Do not paste terminal contents that may contain secrets. Start with
[troubleshooting](troubleshooting.md) and open an issue with the reproduction.
