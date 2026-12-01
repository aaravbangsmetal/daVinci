# Product

## Purpose

A fast, general-purpose terminal multiplexer that feels native to macOS. Free software, built by developers for developers.

> **Your work is always there, and the tool is never in your way.**

## Principles

1. **Nothing to learn on day one.** Launch gives a shell; no prefix key, setup or required config.
2. **Nothing gets lost.** Persistence is how the app works, not a feature to operate.
3. **You never wait.** Typing, switching and opening stay instant under load.
4. **One idea, everywhere.** Every pane splits, moves, zooms, closes and undoes the same way.
5. **Anything by hand can be scripted.** App and CLI share actions.
6. **It never lies.** If something cannot be restored, say so.
7. **Every mistake is cheap.** Prefer undo to confirmation.

The complexity belongs in the daemon. New features must pass the product bar in [phases](phases.md).

## Core features

- Persistent terminal sessions: detach and reattach without stopping programs.
- Windows, tabs, and horizontal/vertical splits; resize, move, zoom and rename.
- Scrollback, search, selection, themes and configurable shortcuts.
- Multiple windows viewing the same session.
- A CLI for creating, listing, attaching to and controlling sessions.
- Browser panes beside terminals, in the same tabs and splits.
- Remote machines: control terminals and transfer files on many other Macs over SSH. See [remote](remote.md).

## Browser panes

A pane is either `terminal` or `browser`. **Split → Browser** creates a web pane with address field, back, forward, reload, find, downloads and developer inspection. Loopback links open beside the terminal; other links open in the default browser.

Normal panes share a persistent daVinci website profile; a private pane uses a nonpersistent one. URLs and layout restore, but forms, scripts and page memory may not survive app exit. V1 excludes bookmark sync, importing another browser's data, extensions and automated page control.

## Required experience

| Situation | Expected result |
|---|---|
| Quit or crash the app | Programs continue; reopening restores every pane |
| Reattach during heavy output | Screen appears quickly; live output remains ordered; history fills in |
| Two windows show one pane | Both mirror it; the view you last typed, clicked or pasted in sets the size; focus alone does not |
| Resize a full-screen program | One coherent redraw; no mixed-size stream |
| Huge output | Input in other panes remains responsive; memory is bounded |
| Large paste | No truncation; bounded, cancellable queue |
| Program exits | Final output and status remain visible until closed |
| Display sleeps or pane is hidden | No hidden GPU drawing; program continues |
| App quits with a browser pane | URL and layout restore; the live page ends |
| Browser page crashes | Only that pane shows an error and Reload |
| Daemon stops | App says sessions ended, then restores layout with new shells |
| Network drops on a remote window | Last screen stays, marked Reconnecting; programs continue there; typed keys are never replayed |
| Version mismatch | Clear update choice; never a corrupt screen or silent session kill |

## Scope

**V1:** local macOS sessions, tabs, splits, scrollback, search, selection, undo close, shell integration, remote Macs over SSH, IME, themes, shortcuts, CLI, saved layouts, browser panes.

**Later:** daemon live-upgrade, extensions as separate processes.

**Not planned:** other desktop platforms, a custom browser engine or web-rendered terminal, built-in model provider, cloud account, telemetry by default, or a general IDE.

## Defaults

- Closing a pane is instant; ⌘Z restores it, still running, for 30 seconds.
- The red button hides a window; its programs keep running and it stays listed in the Window menu.
- Quitting the app detaches; stopping all sessions is a separate, named action.
- Keyboard-first, with every core action available in menus, accessibility and the CLI.
- Existing macOS conventions win over custom controls.
