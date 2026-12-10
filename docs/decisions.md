# Decisions

Append; do not rewrite accepted history. Use: status, decision, reason, consequence, revisit condition.

## D1 — Mirroring client/server

**Accepted.** The daemon and each client use a terminal engine; clients receive snapshot plus ordered events. This gives persistence and native scroll/search without a terminal nested in a terminal. It costs duplicate terminal state and strict ordering. Revisit only if differential tests cannot be made reliable.

## D2 — Public libghostty-vt C API, pinned to 1.0.2

**Accepted.** It supplies tested terminal behavior and snapshots under MIT. One wrapper owns all calls. We own fonts and rendering. Updates require differential, snapshot and performance tests. Do not depend on application internals.

To update the pin, verify the publisher signature on `SHA256SUMS` and the archive SHA-256, use `zig fetch` on the verified XCFramework to get the content hash for `build.zig.zon`, then refresh the licenses and notices from the matching source release.

## D3 — Zig core, Swift/AppKit app, CoreText/Metal renderer

**Accepted.** Zig suits the PTY/daemon core and C ABI; native Swift APIs suit macOS UI. We avoid maintaining Objective-C bridges for the entire app. See D11 for tooling.

## D4 — One per-user daemon, one state-owning thread

**Accepted for v1.** It simplifies ordering and the trust boundary. Measured parsing leaves headroom, but one crash affects all sessions. Keep third-party extension code out. Revisit one process per window if fault injection or profiles justify its complexity.

## D5 — launchd through SMAppService

**Accepted for v1, narrowed by P0.7.** The app should not parent user work, so a release app registers its bundled daemon as a per-user agent in the `Aqua` session. The agent runs with `ProcessType=Interactive`, starts at login, and restarts only after a failed exit with a throttle. The plist is packaging input: the app validates it before registering and re-registers when the app moves or the daemon file changes. Environment comes from P1.5, never from an agent plist. Until P14.3 ships a stable Developer ID identity, an update may leave launchd's recorded code requirement stale; an update must boot the job out and re-register rather than assume `unregister()` repairs it. Revisit if signing, privacy identity or environment tests fail.

## D6 — Explicit resync instead of unlimited buffering

**Accepted.** A slow client must not slow a program or exhaust memory. Snapshot bandwidth is the cost.

## D7 — No network listener in v1

**Accepted.** Local peer checks and SSH are smaller security surfaces than inventing authentication. Extended by D18.

## D8 — MIT and original implementation

**Accepted.** Keep the existing MIT license. Third-party use is API-level with notices. Contributions follow the originality rules.

## D9 — Equal engine builds for terminal attachment

**Accepted.** The snapshot format has no cross-version ABI promise. Control operations remain version-negotiated, and plain-text read remains available during mismatch.

## D10 — General multiplexer with browser panes

**Accepted.** V1 focuses on normal sessions, tabs and splits. It does not include an attention inbox, notes or research captures. Browser is a second pane type using the system's WebKit in the app. This avoids bundling a browser engine, but web pages do not survive app exit and engine compatibility is limited. Revisit only if required sites fail in WebKit.

## D11 — SwiftPM and Command Line Tools; Xcode optional

**Accepted.** The app builds with SwiftPM and a script assembles the bundle, so there is no Xcode project to maintain. Metal shaders compile at run time, the icon is a plain `.icns`, and Swift tests use a small runner until a tested alternative exists. Xcode is needed only for tools it alone provides. Revisit if startup shader cost or a required SDK demands a full Xcode build.

## D12 — Windows, tabs and panes only

**Accepted.** Users see no workspace, session or ownership concept. Supersedes the workspace level in earlier documents. The active view sets size. Revisit only if daily use shows a real gap.

## D13 — Daemon encodes input

**Accepted.** Encoding needs authoritative terminal modes; client mirrors can lag. Costs a wider input protocol and makes CLI key input identical to the app's.

## D14 — Undo instead of confirmation

**Accepted.** Closing hides a live program for 30 seconds before terminating it. Costs a short-lived process and a closing state. Only Stop Everything and irreversible data loss confirm.

## D15 — Size, snapshot, subscribe

**Accepted.** Attach applies size before snapshot in one loop turn, because a resize during history restore lost history in every probe. Later resizes during restore trigger a new snapshot.

## D16 — CLI attach draws from its mirror

**Accepted.** Passing program bytes to an outer terminal would produce duplicate query replies. Costs a small screen-diff renderer.

## D17 — History restores as text into a fresh terminal

**Accepted.** Saved engine snapshots carry modes and have no cross-version promise. Costs exact visual state after a reboot, not after an app restart.

## D18 — Remote Macs over SSH, in the first public release

**Accepted.** Use system SSH and a byte bridge to a per-user daemon on the other Mac; no listener, account or relay. Users arrange reachability. The protocol is transport-neutral and windowed from the start. A remote daemon is untrusted. Costs P0.8, flow control and a version bridge. Revisit only for non-Mac hosts.

## D19 — One machine per window

**Accepted.** One daemon owns a whole layout, so reconnect and persistence stay simple and it is always clear where a command runs. Revisit if daily use needs mixed splits.

## D20 — PR labels from file paths

**Accepted.** Use GitHub's [PR Labeler](https://github.com/actions/labeler/tree/v7.0.0) to route reviews by changed paths. Pin the action by commit. It reads configuration from the base branch and can apply existing labels to fork PRs without executing their code. Labels aid triage and carry no merge requirements. Revisit if the labels stop helping maintainers find relevant PRs.

The hosted action uses the [MIT license](https://github.com/actions/labeler/blob/v7.0.0/LICENSE). It runs on GitHub Actions and is neither vendored nor distributed with daVinci.

## D21 — Acquire the controlling terminal in the spawned process

**Accepted.** Darwin requires the session leader to call `TIOCSCTTY`. The daemon uses `posix_spawn` to start its own executable in a fresh session with the slave on fd 0–2. Its internal launcher acquires the controlling terminal and calls `execve` in the same PID.

The launcher starts with an empty environment. A private socketpair passes the target environment and reports setup and exec failures. The launcher endpoint closes on exec. The daemon bounds the exchange to two seconds and reaps the child on failure. This costs one extra image load per pane and keeps the target's environment out of the launcher’s startup.

## D22 — Bounded negotiated control JSON

**Accepted for v0.** The [control contract](protocol.md#control-json) uses the negotiated version, typed request and response objects, stable errors and revision guards for destructive operations. Both peers can validate the same grammar before dispatch or use. Window listings page over shallow summaries so the model's split depth and escaped titles fit the control limits. Request IDs correlate replies within a connection. Recovery after interrupted mutations needs a fresh state read. Revisit the schema at version negotiation if independent endpoints cannot preserve the bounds or require an incompatible result shape.

## D23 — Opt-in output credit per subscription

**Accepted for v0.** The [flow-control contract](protocol.md#flow-control) grants bounded credit to each opted-in subscription and returns it through cumulative acknowledgments. An explicit attach response field lets older peers keep their existing behavior. Consecutive IDs separated by parity let a receiver recognize acknowledgments in flight after resynchronization without keeping ended subscriptions. A screen-only snapshot uses the same attach sequence; a later full attach establishes a new boundary for history.

## D24 — Bound handshake and frame receive time

**Accepted for v0.** Use a version-independent, two-frame bootstrap. A common
control version permits connection-level requests even when the engine IDs
differ. Only a matching engine can open a terminal stream. Endpoints use
absolute monotonic deadlines for the whole handshake and for each partial
incoming frame so silence and incremental progress cannot hold a connection
indefinitely. No extra protocol response is required to close a failed
handshake. Revisit timing with remote latency evidence, and engine compatibility
only with independently tested snapshot restore across builds.

## D25 — Versioned, atomic saved layout

**Accepted for v1.** Use a [bounded JSON file](persistence.md) with explicit
layout fields, a serialized disk worker and same-directory atomic replacement.
The layout is cheap to inspect and can evolve by forward migration. An
interrupted save preserves one complete layout. Keep unknown versions on
disk so older binaries do not discard newer state. Revisit if measured
layout size or save time makes full replacement impractical.

## D26 — Saved history is bounded styled text

**Accepted for v1.** Save each terminal pane's active screen and scrollback as
styled VT text with no extras, at most 2 MiB of text per pane, in a private
`history/` directory beside `state.json`. A short version header lets a later
binary reject an incompatible file instead of feeding it to a shell. Saves use
the same-directory atomic replacement as the layout and repeat at most
every 30 seconds after output changes and on a clean stop. A private window and
a disabled global or per-window switch never write history and remove an
older file. Restore writes the text into a fresh terminal before the new shell
starts, so saved modes and cursor state can never reach a new program. This
costs styled history after a restart but not exact visual state or process
resumption. Revisit the encoding if measured history size or replay time makes
text files impractical.

## D27 — Daemon replacement waits for zero sessions

**Accepted.** App updates ship a matching daemon, but replacing the running one
must not end a session by itself. The app compares the bundled daemon with the
running image and keeps the old daemon while any session remains. When the last
session ends, the bundled daemon may start because no work is left to lose. The
same rule applies when the running daemon is newer than the app, so neither an
upgrade nor a downgrade ends a session silently. Ending sessions early is a
separate, named, destructive choice. Launch-agent repair uses the same gate,
because `unregister()` stops the running job. The daemon protocol still carries
no release version; the app derives it from the shipping release and the
on-disk image identity. Revisit if P14.6 live handoff makes an in-place upgrade
safe.
## D28 — Bounded, non-adopting handoff journal

**Accepted for the P14.6 experiment.** An in-place `exec` may replace the
daemon image without ending sessions, but only through a bounded journal. The
writer serializes generation, PID, each pane identity, inherited master
descriptor, size, sequence, partial input and an opaque snapshot payload to a
same-directory temporary file, syncs it, decodes it back, then atomically
renames it and syncs the directory. The new image validates the same record
and the descriptor identity before adoption, restores close-on-exec, and
removes the journal. Any missing, truncated, oversized, corrupt or
unknown-version record is not adopted; the caller continues without the
inherited panes instead of guessing. The journal is private to one `exec`, is
not the saved-layout format, and does not add a protocol message. This costs
one file write and fsync per handoff. Revisit when the public terminal API can
restore an authoritative pane from a snapshot and the P14.5 update gate wires
the handoff into `davincid`.

## D29 — Signed, user-initiated app updates without an updater dependency

**Accepted for v1.** Use a small in-repo updater instead of adding Sparkle or another update framework. The feed is a bounded JSON envelope whose Ed25519 signature covers the exact payload bytes; the payload names the bundle, version, build, HTTPS artifact URL, SHA-256 and size. The app verifies the feed key before reading any field, downloads only after the user chooses an available release, checks the archive size and digest, extracts with the system `ditto`, validates the extracted bundle's identity and code signature with the Security framework, and atomically replaces only the app bundle. Packaging supplies the feed URL and public key, so a development build without them has updates disabled and does no network work.

An app update has no daemon, PTY or session interface and never signals or restarts a daemon, so a build in a pane keeps running while the app bundle is replaced; the new app image is used at the next launch. Daemon replacement follows D27/P14.5. This costs a small amount of security-sensitive parsing and installation code to maintain. Revisit if maintaining the verifier becomes riskier than adopting a framework with an auditable, pinned release.

## D30 — Keep the working name daVinci with a release rename gate

**Accepted for pre-release.** Keep `daVinci` and adopt the original split-pane
V icon and the static site recorded in [brand](brand.md). The 2026-12-04 search
found live software-class word marks for `DA VINCI` and `DAVINCI`, including
Blackmagic Design's Class 9 film/video family, Vector Informatik's Classes
9/35/42 software-development marks, Ping Identity's Class 42 SaaS mark, Da Vinci
Media's Class 9 streaming mark, and others. The historical name itself is in the
public domain, but the spellings are identical and the classes overlap. The
project therefore uses a distinct one-word spelling and its own copy, icon and
site; it never uses `Resolve`, film/video language, a Leonardo likeness or
another owner's visual identity, and it claims no trademark rights. That is
enough for a pre-release repository, not for a public product, so the first
public release (P16.4) is gated on a written clearance opinion or a rename. A
rename must update the product name and prose, `com.davinci.app`,
`davincid`/`davinci`, `DAVINCI_` and every state path, the icon and the site.
Revisit on a credible objection (rename immediately), before P16.4, or when a
registrable name is chosen.


## D31 — Adaptive windows and gzip snapshot transfers for slow links

**Accepted for v0.** A windowed subscription starts at the 64 KiB minimum and grows only toward the bandwidth-delay product measured from cumulative acknowledgments, stopping at the granted 4 MiB ceiling. A local round trip or a stalled sample takes the fast path: local links use the full grant, and a stall returns to the minimum instead of waiting for an overflow. The daemon continues to enforce the existing byte accounting; adaptation only lowers the effective window, so overflow, RESYNC and screen-only catch-up are unchanged.

Snapshot transfers may gzip their chunks when the attach subscription asks for compression. Bit 1 of `SNAPSHOT_BEGIN` marks a compressed transfer and the declared length remains the decompressed size; a transfer that does not shrink is sent plain with the bit clear. The codec is Zig's standard-library flate implementation, so there is no new library dependency and the daemon's link set is unchanged. Clients bound decompression by the declared snapshot ceiling and reject corrupt or oversized output. History is fetched by a later full attach, never by appending to a READY-only boundary. Revisit the codec only with measured compression and CPU data on a real slow link.

## D32 — Keep the previous mirror engine bundled in isolation

**Accepted for v0.** Attachment still requires an equal engine build identifier, because the snapshot format has no cross-version ABI promise. Instead of proving cross-version snapshot decoding, the app ships the current mirror engine and retains the previous supported engine as a separate library image with its own isolation key. After `WELCOME`, an exact match to either build opens a terminal stream; a match to the previous build loads that image in isolation. The host validates the loaded handle's build and isolation key before use, so a snapshot is never decoded by another engine.

A daemon that matches neither bundled build is not disconnected. Connection-level control and plain-text `pane.read` remain available, and the window offers two named choices: keep plain text, which changes nothing on that machine, or install this app's matching daemon, which may restart that daemon and end its sessions. A version mismatch never ends a session by itself. A recorded snapshot fixture pins the decoder across future engine updates; if a new engine cannot restore it, the previous engine stays bundled. This costs one extra library image and its tests. Revisit only with independently tested cross-version snapshot restore.

## D33 — Pane program names come from daemon process facts, derived in the client

**Accepted for v0.** Pane title lines show the running program's display name, not a full path. The daemon already samples the foreground process group leader for fallback metadata; `pane.info` exposes that sample (name, executable path, cwd) and the latest program-set title on request. It does no file reads beyond the process lookup and keeps no new state per pane except the last title. The client derives a display name: for a local machine it walks up from the executable to an app bundle (its display name) or a package manifest (its display name or name), and otherwise shows the process name unchanged, so shells read as `zsh`. A program-set title is used only when the name is unknown. Nothing is hardcoded per program, and a remote machine's paths are never read locally. Polling is the client's choice and is bounded to focus changes and a slow timer; revisit if a pushed event is needed.

## D34 — Build the app with Xcode 26 or later and its macOS SDK

**Accepted.** The target look is the system's current design, which macOS applies only to binaries that declare a linked SDK of 26 or later. The app therefore builds with Xcode 26 or later — currently Xcode 27.2 and SDK 27.2 — which supersedes the "Xcode optional" part of D11; SwiftPM and the bundle script stay.

SwiftPM 6.4 records the deployment target in `LC_BUILD_VERSION` instead of the SDK, so `scripts/bundle` rewrites that field with `vtool` to the SDK that actually compiled the app, before signing. Without it the app declares SDK 14 and macOS keeps the legacy design even though the code was built against 27. `macos/Sources/CDavinci/target.c` gives the headers-only C target the object SwiftPM now expects.

`NSGlassEffectView` sits behind an availability check, so macOS 14–15 still runs the app with `NSVisualEffectView`. Revisit the minimum OS when the fallback cost outweighs the reach.

## D35 — Design tokens are the only source of UI constants

**Accepted.** Every font size, spacing, radius, height, alpha, colour and duration in app chrome comes from `DesignTokens.swift` and is documented in [design](design.md). Custom drawing is limited to surfaces AppKit does not provide: the tab strip's geometry, the daemon-owned split geometry and the terminal grid. Everything else uses system controls and materials. `scripts/design-lint` enforces the banned patterns against a shrinking baseline. This costs some freedom in one-off views. Revisit if a required surface cannot be built from system controls.

## D36 — AppKit owns the window frame; chrome follows the system

**Accepted.**
- The app runs on the AppKit lifecycle and `MainMenuBuilder` owns the whole menu bar. Settings is an `NSWindowController` that hosts SwiftUI, because the SwiftUI `Settings` scene replaced the menu bar and forced the preference toolbar.
- The standard window buttons stay in AppKit's title bar and the first pane header lines up with them, instead of moving the buttons into the header. Moving them broke clicks, full screen and accessibility, and depended on a private class name. Method: keep the standard title bar and no toolbar. The top row stays at the window's top edge and its header content row follows the buttons' measured centre line; the leading header starts `Space.afterWindowButtons` after the zoom button. A unified toolbar was spiked first and rejected because clicks on the top row's controls under the toolbar band did not reliably reach the controls. The measured values are in design.md section 3.
- The window base is a system material, panes are the terminal paper, separation comes from that contrast rather than hairlines, and hover uses the system fills.
- Focus is always visible: inactive panes dim (on by default, 20 %) and unfocused cursors are hollow. The cursor uses the text colour by default.
- Liquid Glass is the functional layer only, with `NSVisualEffectView` below macOS 26. Translucent panes are an option, off by default.
- There is one appearance control, in Settings.
- New SDK API sits behind `#if compiler` and `#available` guards, so the deployment target stays macOS 14.

This gives up exact pixel control of the buttons. The header follows AppKit's measured geometry, which can shift by a point between releases. Dimming lowers text contrast in inactive panes, so it is a setting. Revisit if AppKit adds public button placement, or if users want undimmed panes by default. This supersedes D35's mention of the tab strip.

## D37 — Native chrome contract v2

**Accepted.** [Design](design.md) is the contract for the native chrome:

- **Pane material.** Panes are paper over the window material. Glass is the
  default: the terminal paper is drawn at `Surface.paneGlassAlpha` (0.82) over
  a system material, and text stays opaque. Paper is the opaque alternative.
  Reduce Transparency falls back to paper. No hand-drawn gradient, rim,
  highlight or shadow.
- **Tone.** The dark appearance sits one step deeper than the system surfaces:
  `Tone.darkModeScale` (0.9) darkens the window and pane paper, the terminal
  paper, its selection and its ANSI palette. Light, the accent and the system
  label colours do not move, and the dark ANSI palette keeps the 4.5:1 AA
  floor. The scale lives in `TerminalTheme.swift` because the terminal module
  cannot see the chrome tokens.
- **Focus.** The focused pane has its own paper, `Surface.paneFocused`, built
  from `textBackgroundColor` and `labelColor`, so it reads as a raised sheet.
  Inactive panes draw `Focus.veil` at `Focus.inactiveDim` (0.2) when two or
  more are visible and Dim inactive panes is on. A single pane and the focused
  pane never dim. Focus stays visible in light, dark and Increase Contrast.
- **Header controls.** Split Right, Split Down, Close and More, each
  `Height.paneControl` (26), in one rounded capsule with `Fill.headerControl`,
  `Fill.headerControlHover` and `Fill.headerControlPressed`. The capsule is a
  normal control surface, not glass. Symbols use `Icon.paneControl` (13),
  `textSecondary` at rest and `textPrimary` on hover. The cluster is visible on
  the focused pane and on hover.
- **Window inset.** The top, side and bottom pane insets are equal:
  `Space.paneInset` and `Space.windowTopInset` (8). The standard window buttons
  stay AppKit's own views. The first pane header lays its content around their
  measured frames with `Space.windowButtonClearance` (10), using public API
  only. If a public method cannot put the buttons inside the pane header while
  keeping them clickable, a thin standard title band above the panes is the
  fallback and is recorded in the implementing PR. The buttons are never
  moved, hidden or re-parented.
- **Settings shell.** The window is at least `Size.settingsWindow` (900 × 620),
  with a `Size.settingsSidebar` (240) sidebar, a search field at the top, and
  back and forward in the detail header. Rows carry a `Size.settingsTile` (28)
  colored symbol tile; the selected row is `Color.settingsSelection`
  (`unemphasizedSelectedContentBackgroundColor`), never accent blue. Content
  is grouped cards with `Radius.settingsCard` (10), `Height.settingsRow` (38),
  `Space.settingsCard` (16), section titles outside the card and a footnote
  under it. It reads as a native macOS settings window, not a web form.
- **Settings content.** Panes are General, Interface, Themes, Terminal,
  Shortcuts, Notifications, Remote Hosts, Developer and the local Server/status
  pane. There is no Integrations, iOS/iPadOS, Tailscale, device pairing or web
  client. A control appears only when it reads and writes a real config key;
  appearance is one control, in Themes.
- **Remote.** Add Remote Host is a compact quick-connect popover with one
  search field (`user@host`, `ssh://user@host` or a saved host), a Connect row,
  Return to connect and Escape to dismiss; no form sheet. A native titlebar
  device control shows the current device and its sessions, with connect and
  disconnect. It is a public trailing `NSTitlebarAccessoryViewController`
  holding a pull-down button; its menu is rebuilt when it opens, marks the
  current session and never polls. It never moves the standard window buttons.
- **Terminal.** The default face is SF Mono (`terminal.font.family = ""`); an
  installed fixed-pitch family the user chose wins. 256-colour, truecolour,
  reverse-video and default-background cells paint the full cell box behind the
  text. The terminal paper follows the pane focus rules.
- **Pane title.** The title resolves in order: explicit rename, the daemon's
  program name, the working directory name, then a neutral starting state.
  Never `Terminal`; never a hardcoded shell name. The subtitle is the working
  directory when it is not the title.
- **Shortcuts.** Every real command has a menu item and a catalogue entry, with
  at least 80 actions across App, Window, Sessions, Panes, View, Terminal,
  Settings, Remote and Help. Defaults are unique. A recorded binding wins and
  the menu shows the live chord; an unbound action shows None. No action is
  created without a handler.
- **Motion and materials.** D34–D36 stay. New hover and pressed states use
  system fills and `Motion.hover`; Reduce Motion disables them. Liquid Glass
  remains only `GlassSurface` / `NSGlassEffectView`; the header capsule is not
  glass.

Focus needs a raised paper because one flat fill left every pane looking
alike. Controls should read as AppKit chrome, so the header capsule uses the
standard control fills rather than glass. Settings follows the native
grouped-card shell so it does not read as a web form; its colored sidebar tiles
use semantic system tints, not fixed values. The window buttons stay AppKit's
because moving them broke clicks, full screen and accessibility (D36).

This gives up exact pixel control of the first header around the buttons, and
lands some tokens before their implementing tasks. Revisit if Glass panes hurt
legibility, if the Settings shell cannot be built from system views, or if
AppKit adds public window-button placement.

## D38 — Inset glass panes with the window buttons in the first pane

**Accepted.** The owner asked for the five-pane window to read as inset glass
cards, with AppKit's standard window buttons inside the first card rather than
above it. Apple HIG reasons: Liquid Glass is the platform's functional-surface
material, concentric shapes make the inset cards sit inside the window, and a
unified toolbar is where macOS places window controls.

- **Frame.** One gap token, `Space.paneInset` (6), on the sides and bottom, and
  `Space.paneGap` equal to it between cards and at dividers. The top inset is
  derived from the measured window buttons instead of a second constant. Full
  screen keeps the gap; only the button logic switches off.
- **Glass.** A pane card is `NSGlassEffectView` on macOS 26 and later, with its
  header and body as the `contentView` and the pane paper as
  `tintColor` at `Surface.paneGlassTint` (0.84). Below macOS 26 it is an
  `NSVisualEffectView` with `.underWindowBackground`, blending
  `.behindWindow`, and the same tint. The tint is measured: the default text
  stays at 7:1 over the darkest and brightest test backdrops. Reduce
  Transparency and Increase Contrast use opaque Paper. Glass panes are the one
  content-layer exception; floating chrome still follows D37.
- **Window buttons.** An empty `NSToolbar` with `toolbarStyle = .unified` lets
  AppKit place its standard buttons inside the first pane. The measured
  `.unified` frame gives a 13 pt inset in the current 6 pt pane; `.unifiedCompact`
  gives 6 pt, so `.unified` is used. The top-row top, every header centre and
  the first title offset are derived from `WindowChrome.buttonsFrame(in:)`;
  no button is moved, hidden or re-parented.
- **One header row.** Every pane header has the same height: the kind mark
  (`>_` for a terminal, `globe` for a browser), the title, the folder, then
  Split Right, Split Down, Zoom and Close. There is no capsule and no More
  button; Zoom and New Window live in the View and File menus and the header's
  context menu.
- **Focus.** Both focus states draw `Surface.pane`. Unfocused panes carry the
  window base tone at `Focus.inactiveDim` (0.2), so they read slightly lighter
  and greyer in dark and greyer in light, and the focused pane is the subtly
  darker, crisper one. Never black.

This gives up the raised focused paper and the header capsule from D37. It
costs one extra system material per pane and a toolbar row in the title bar.
Revisit if glass panes hurt legibility, if an OS release stops placing the
buttons this way while keeping them clickable, or if AppKit adds a public
window-button layout guide.

## D39 — No custom app icon

**Accepted.** The app ships the system's generic application icon. The owner
asked for the generic icon, so `scripts/bundle` writes no `CFBundleIconName` or
`CFBundleIconFile` and copies no `Assets.car` or `.icns`, and `brand/` carries
no icon artwork. In-app uses of `NSApp.applicationIconImage` therefore show the
generic icon. This supersedes the icon part of D34 and the icon statements in
D30 and [brand](brand.md). A release that needs a store icon makes a new
decision. Revisit only if the system's generic icon is not acceptable for a
signed distribution.
)

## D40 — Panes start from an allowlisted environment

**Accepted.** A pane's environment is built from an allowlist, not copied from
the daemon and filtered. The daemon may be started from a terminal, an agent's
shell or the app, and its environment can hold another tool's configuration
JSON, session ids, provider keys, a stale `PATH`, `NODE_OPTIONS`, `DYLD_*` or
nested-terminal markers (`TMUX`, `INSIDE_EMACS`, `VSCODE_*`). Copying that into
every pane made a coding-agent CLI reject its own configuration and gave every
program secrets it never asked for (AGENTS.md rules 8–9).

- daVinci sets `TERM`, `COLORTERM`, `TERM_PROGRAM`, `DAVINCI_PANE` and
  `DAVINCI_SOCKET`.
- `HOME`, `USER`, `LOGNAME` and `SHELL` come from the account record, never
  from the environment.
- `PATH` is launchd's default user path. `/etc/zprofile` and the user's rc
  files build the rest, as in any login shell.
- `LANG`, `LC_ALL`, every `LC_*`, `TZ`, and absolute `TMPDIR` and
  `SSH_AUTH_SOCK` pass through when present and well-formed.
- `LANG=en_US.UTF-8` is the fallback when none of `LANG`, `LC_ALL` or
  `LC_CTYPE` arrived, because a UTF-8 locale keeps character width and input
  correct.

The CLI auto-start and the app start the daemon with the same allowlist plus
`DAVINCI_SOCKET`, so the daemon's own environment is clean before panes copy
from it. A user who needs a variable sets it in their shell rc files: every
pane runs the login shell, so the variable arrives the same way it would in
Terminal. A configurable `terminal.environment` table is a separate change: it
needs a protocol change to carry the table to the daemon, so it is not part of
this decision.

## D41 — One pane size authority; Menlo 12 default

**Accepted.** The owner asked for full-width programs and Menlo 12 as the
default.

- **One size authority.** A pane's grid is derived in the pane view from the
  renderer's exact, device-pixel-snapped cell advance and line height and the
  surface's drawable bounds:
  `cols = floor(drawableWidth / cellWidth)`,
  `rows = floor(drawableHeight / cellHeight)`, with the existing clamps. The
  workspace no longer rounds the cell up to a whole point and divides by that
  larger number, which dropped about a tenth of the columns. The split host
  still coalesces layout changes, and the session is the single writer of
  `pane.attach`; it drops an unchanged size and sends at most one per settled
  value. A resize that arrives while an attach is in flight waits for the
  reply and then applies the newest size, so a drag cannot build a queue of
  subscriptions or ping-pong between two grids.
- **Font.** `terminal.font.family` defaults to `"Menlo"` at
  `terminal.font.size = 12` and `terminal.font.weight = "regular"`. This
  supersedes batch14's SF Mono default. The system monospaced face stays
  selectable as "SF Mono" (the empty family). "Line height 0%" means the
  cell height is the face's own ascent + descent + leading, rounded to the
  nearest device pixel, with nothing added; the old cap on leading is removed.
  There is no line-spacing setting in this batch.

This gives up the workspace's independent grid arithmetic. The cost is that
the session must compare sizes it already has; the benefit is that the program
always sees the columns the renderer draws.

## D42 — Lighter glass panes, one gap, inactive parity

**Accepted.** The owner asked for panes that read as lightly tinted glass, a
window that keeps their tone in the background, a focused pane only a hair
darker, and one even gap at every edge and during divider drags.

- **Tone.** The pane paper and the terminal paper are the system text
  background in both appearances. The dark step on the paper from D37/D38 is
  removed; it superseded the owner's reading of the dark surfaces as about a
  tenth too deep. The focused paper is the same paper shaded toward black by
  `Focus.shadeDark` (0.12) or `Focus.shadeLight` (0.075), resolved inside the
  appearance. The rendered body is 4–6 levels darker than the unfocused body
  in dark and 8–13 in light. The terminal's own selection and ANSI palette
  keep `Tone.darkModeScale`, so program colours and their AA floor are
  unchanged; only the paper moves. `Tone.panePaper` is the one source the
  chrome, the terminal and the `theme.set` reply read.
- **Window base.** The gap is the system's behind-window tone: the under-page
  background in dark (`#282828`, lum 40), and in light the selected-content
  grey lifted 22% toward the system paper (`#E4E4E4`, lum 228 here and 232 on
  macOS 26). The raw window background is 251 on macOS 26 and 236 on 27, so it
  cannot keep one band; the lifted grey does. Cards measure within 1 level of
  the contract and at least 6 levels from the gap in both appearances.
- **Glass.** The pane tint drops from 0.84 to 0.80. Measured over a black and
  a white backdrop, the default text keeps 13.2:1 and 7.1:1 in dark and 9.2:1
  and 13.8:1 in light, so the system rim and backdrop shift stay visible
  without hand-drawing them.
- **Inactive parity.** Pane surfaces and the window base are `.active`, not
  `.followsWindowActiveState`, so the content keeps one tone when the window
  resigns key. AppKit's own window buttons and title treatment still dim.
  `NSGlassEffectView` has no state property; its paper tint carries the tone.
- **Gaps.** One `Space.paneGap` on every edge: the outer inset, the split
  divider and the space between cards. Each card frame is checked at rest and
  at three divider positions on both axes, within one device pixel at 1× and
  2×. During a drag AppKit owns the frames; the split is not repositioned from
  the model inside the resize callback, which removes the inconsistent-state
  warnings and the gap jitter.

This gives up the extra-dark paper from D37/D38 and the 5% white lift on the
dark gap. It costs one more system material state per pane and a tint alpha
that is measured rather than chosen. Revisit if the system glass changes how
much its inactive state shifts the paper, or if a future SDK exposes a glass
state property.

- **Motion.** A split or close is one structural spring:
  `CASpringAnimation(perceptualDuration: Motion.structural.duration, bounce: 0)`
  moves each card layer from its presented frame to the new one; the new card
  grows from a zero-width or zero-height rect on the shared edge and fades in;
  the closing card contracts to `Motion.cardCloseScale` and fades while its
  sibling expands. Cards keep their final layout from the first frame, so the
  terminal never reflows and the PTY gets one resize. Reduce Motion is a cross
  fade with no frame motion. This supersedes rule 10's ban on springs for
  structural changes; the HIG asks for restrained, purposeful motion, and a
  zero-bounce spring at 0.24 s is the system's own smooth feel.

## D43 — The program owns the pane header

**Accepted.** The pane header reports the foreground program instead of a
daVinci mark or an output heuristic.

- **No mark.** The leading slot shows the program's own progress, then its
  application-bundle icon from `NSWorkspace`, then a browser's globe, then
  nothing. A bare executable gets no invented glyph; a program that wants one
  puts it in its title. The `>_` mark and its font are gone.
- **Title.** A user rename wins, then the current foreground program's OSC 0/2
  title (cleaned and bounded), then its display name with the working
  directory as the subtitle, then the directory, then an empty title. There is
  no `Starting…` placeholder. An empty or failed `pane.info` answer keeps the
  last known facts; only a real answer replaces them, so a set-user-ID program
  on an older daemon cannot blank the header.
- **Progress.** Only OSC 9;4 report progress. `indeterminate` is a small
  native spinner; `normal` with a percent is a small circular determinate
  indicator; `paused` dims it; `error` adds an accessible description and no
  new colour. A pane that reports progress is polled at 0.5 s until it stops.
  The output-rate heuristic (`PaneActivityState`, `isBusy`, `onBusyChange`)
  is removed, so a redrawing program such as `top` never looks busy.
- **Controls.** Each header control is a 22 pt circle (`height / 2`), with no
  fill at rest. Hover and press blend the card's live paper toward
  `labelColor` by 6% and 10% (stronger with Increase Contrast), so the fill
  follows light, dark, themes and the tone change without a fixed colour. The
  pointer is re-read after layout, key-window changes and actions, so a
  relayout cannot leave a stuck fill. On a window's only pane, Close stays
  visible but disabled and dimmed.

This gives up the header's daVinci identity mark and the "something is
running" heuristic. Revisit if programs commonly report progress that needs a
different shape, or if AppKit gains a public circular determinate control.

## D44 — Failures are toasts; an empty window closes

**Accepted.** The owner asked for failures to read as notifications instead of
covering the window, and for the last pane to end its window. Apple HIG prefers
a non-modal indicator with an action over an alert for a connection problem,
and a document window closes when its document closes.

- Every window-level connecting, disconnect, failure and control-error state
  is a toast in the content's bottom trailing corner. The pane area always
  shows the panes.
- The toast grows with its text between `Toast.minWidth` (320) and
  `Toast.maxWidth` (480), so a real host name is not cut; the full text stays
  in the tooltip and VoiceOver.
- One toast per cause per window, stacked upward. A control failure stays until
  closed or the next success. Reconnect runs the existing start path.
- Closing the last session closes the window; the app keeps running with no
  window and a Dock click opens a new one. There is no empty-session page.

This gives up the full-window failure page as a target surface. A failure can
be missed when the user is looking elsewhere; the announcement and the machine
state carry it. Revisit if a failure needs a decision that a toast cannot hold.

**About and menu.** The owner asked for a clean About window and one Settings
item. The About window is a small native window with the generic icon, the
name, the bundle version, the daemon's version when it reports one, and one
`Star on GitHub` button that opens `AppLinks.repository`; the marketing
paragraph, licence line and copy action are gone. Apple HIG places Settings…
with Command-comma directly after About and Check for Updates, so the app menu
carries one plain item and the per-pane Settings commands stay in the shortcut
catalogue. The quick-connect panel keeps the system overlay material and a
native search field, with one reserved row for the hint so its height cannot
change on the first keystroke. Starring needs a signed-in GitHub session, so
the button opens the repository page rather than claiming a one-click star.

## D45 — One pane gap on every edge and between panes

**Accepted.** The owner asked for the gap between stacked panes to match the gap between side-by-side panes, and for both to match the gap between a pane and the window border.

- **One value.** `Space.paneGap` (6) is the gap from the window edge to a pane card on all four sides and the gap between two cards. `Space.paneInset` aliases it. The split view's `dividerThickness` is the only source of an internal gap; the card fills its slot on internal edges, so no second inset is reserved there.
- **Top edge.** The top-row card top is the token, not a value derived from AppKit's window buttons. The header row is still measured from the buttons: its centre is `B.midY − Space.paneGap` and its height follows. The buttons keep their AppKit placement and stay inside the first card; the header grows or shrinks around their measured centre instead of moving the outer gap. The offscreen non-key fixture that used to make a 42 pt header now resolves to the token's 40 pt, while the live window keeps its 40 pt header.
- **Fractional drags.** A divider position snaps to the backing pixel, so a pointer drag or a window resize in view points renders the 6 pt gap as 6 device pixels at 1× and 12 at 2×. The model ratio follows the snapped divider.
- **Evidence.** A design render check measures the four window edges and both divider directions from the bitmap for the 1-, 2- and 4-pane windows in light and dark at 1× and 2×, and fails an edge that differs from `Space.paneGap` by more than 0.5 pt.

This gives up the old equal button inset inside the first card when AppKit's frame resolves one point above the token; the window edge is the standard, and the buttons remain fully inside the header row. Revisit if AppKit exposes a public window-button layout guide that can keep both the gap and equal inner insets.

## D47 — Pane cards use a controlled behind-window material

**Accepted.** The owner asked for one card edge on every side, real
translucency, and a pane tone that stays the same when the window is not key.
The system glass could not meet all three: its specular edge appears on the top
and bottom edges only, two bright lines make a stacked gap read wider than a
side-by-side one, and its paper washes toward white when the window resigns
key. Panes therefore use `NSVisualEffectView` with
`Glass.paneFallbackMaterial` (`.underWindowBackground`), blending
`.behindWindow` and state `.active`, on every macOS release. The card paints one
paper layer at `Surface.paneGlassTint` above it. This is the pre-26 fallback
promoted to the one pane material; floating overlays still use
`NSGlassEffectView` through `GlassSurface`.

- **Edges.** The material draws no rim, so the first pixel inside the card has
  the one paper tone on all four sides. The gap stays `Space.paneGap` (6), the
  card frame and `Radius.pane` are unchanged.
- **Translucency.** The tint returns from the 0.72 used with system glass to
  the measured 0.80, and the 14% dark step on the pane paper is removed. The
  paper is `Tone.panePaper` again, so the terminal, the colour query and the
  card report one tone. Over a black and a white test backdrop the default text
  keeps 13.2:1 and 7.1:1 in dark and 9.2:1 and 13.8:1 in light; the fills shift
  by about 51 levels, so the backdrop shows through.
- **Key state.** The material and the window base are pinned `.active`.
  `NSVisualEffectView` itself measures 58 against 40 in a non-key dark render
  and 228 against 240 in light when its state follows the window; pinning the
  material active keeps the card tone steady. No colour is hardcoded and no
  white is forced.
- **Focus.** `Focus.inactiveDim` returns to 0.2, so the unfocused pane still
  carries the veil and the focused pane remains the quieter, darker one. The
  light and dark steps are unchanged from D42.

This gives up the system glass's dynamic edge on pane cards and spends one
behind-window material per card. Revisit if AppKit exposes a glass state that
keeps one uniform edge and one inactive tone, or if the material's cost shows
up in a budget.
