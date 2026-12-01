# Product

## Purpose

A fast, general-purpose terminal multiplexer that feels native to macOS.

## Core features

- Persistent terminal sessions: detach and reattach without stopping programs.
- Workspaces, tabs, and horizontal/vertical splits; resize, move, zoom and rename.
- Scrollback, search, selection, themes and configurable shortcuts.
- Multiple windows viewing the same session.
- A CLI for creating, listing, attaching to and controlling sessions.
- Browser panes beside terminals, in the same tabs and splits.

## Browser panes

A pane is either `terminal` or `browser`. **Split → Browser** creates a web pane with address field, back, forward, reload, find, downloads and developer inspection. Links open externally by default; opening in a browser pane is an explicit action or preference.

Normal panes share a persistent daVinci website profile; a private pane uses a nonpersistent one. URLs and layout restore, but forms, scripts and page memory may not survive app exit. V1 excludes bookmark sync, importing another browser's data, extensions and automated page control.

## Required experience

| Situation | Expected result |
|---|---|
| Quit or crash the app | Programs continue; reopening restores every pane |
| Reattach during heavy output | Screen appears quickly; live output remains ordered; history fills in |
| Two windows show one pane | Both mirror it; one explicitly owns its size and input focus does not silently steal size |
| Resize a full-screen program | One coherent redraw; no mixed-size stream |
| Huge output | Input in other panes remains responsive; memory is bounded |
| Large paste | No truncation; bounded, cancellable queue |
| Program exits | Final output and status remain visible until closed |
| Display sleeps or pane is hidden | No hidden GPU drawing; program continues |
| App quits with a browser pane | URL and layout restore; the live page ends |
| Browser page crashes | Only that pane shows an error and Reload |
| Daemon stops | App says sessions ended, then restores layout with new shells |
| Version mismatch | Clear update choice; never a corrupt screen or silent session kill |

## Scope

**V1:** local macOS sessions, tabs, splits, scrollback, search, selection, IME, themes, shortcuts, CLI, saved layouts, browser panes.

**Later:** SSH to another Mac, daemon live-upgrade, extensions as separate processes.

**Not planned:** other desktop platforms, a custom browser engine or web-rendered terminal, built-in model provider, cloud account, telemetry by default, or a general IDE.

## Defaults

- Closing a pane with a running foreground program asks first.
- Quitting the app detaches; stopping all sessions is a separate, named action.
- Keyboard-first, with every core action available in menus, accessibility and the CLI.
- Existing macOS conventions win over custom controls.
