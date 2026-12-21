# macOS client and lifecycle

## Development build

Planned for P0.4: `scripts/dev` builds both languages, assembles and locally signs `daVinci Dev.app`, opens it, streams logs and rebuilds on save.

- The dev app has its own bundle ID, socket and state directory. It must never touch installed-app sessions.
- App-only changes relaunch the app and leave the dev daemon running. Daemon changes restart it, ending dev sessions.
- The dev app starts its daemon directly; launch-agent behavior is tested only with a signed installed build.

## Client boundary

Swift owns windows, commands, input translation, accessibility, CoreText, Metal and lifecycle. The Zig client library owns sockets, protocol validation, reconnect and mirror terminals. Its C ABI exposes opaque handles, versioned/sized structs and explicit free functions. No C callback runs AppKit work; callbacks signal the main actor, which requests one immutable frame.

Use AppKit for windows and terminal views. SwiftUI is limited to settings and simple secondary views.

## Rendering

```text
mirror VT → render state → shaped/cached rows → glyph atlas → Metal draw
```

- CoreText resolves and shapes text; glyphs enter bounded grayscale and color atlases.
- Metal draws backgrounds, glyphs, decorations, cursor, selection and images.
- Damage tracking rebuilds dirty rows. A resize, font, scale or theme change invalidates everything.
- Draw only after visible damage, cursor animation or synchronized-output release. Occluded views do not draw.
- Terminal mutation and frame acquisition are serialized; shaping and drawing use a copied frame.
- Use a display-linked, latest-state renderer. Never queue every parsed update as a frame.
- Enforce CPU glyph-cache and GPU-image budgets.

Build order: correct CoreText view, then Metal. Keep the CoreText path as a test/debug reference, not a second production feature path.

## UI construction

Chrome uses system controls (`NSButton`, `NSSearchField`, `NSTableView`, `NSToolbarItem`, SwiftUI `Form` and `List`), system materials (`NSVisualEffectView`, and system glass once D34's SDK is in use) and semantic colours. Every constant comes from `DesignTokens.swift`. Custom drawing is limited to the tab strip's geometry, split geometry and the terminal grid (D35). [Design](design.md) holds the recipes and the banned patterns that `scripts/design-lint` enforces.

## Input

Implement `NSTextInputClient` before declaring text input complete. Preserve physical key, produced text, modifiers, repeat and IME preedit. App shortcuts win; other keys go to the daemon as events and are encoded there. Use `@preconcurrency NSTextInputClient` in Swift 6 mode. Support secure keyboard entry, dead keys, Option behavior, bracketed paste, mouse modes, focus events, drag selection and VoiceOver.

A pane reports focus to the daemon when its card is focused, its window is key and its tab is showing. It reports changes only, and only after its stream has delivered a frame. The daemon passes a report on only while the program has enabled mode 1004.

## Remote

SSH runs as a child of the app's client, never of the daemon. See [remote](remote.md). `RemoteInstall` prepares a consent proposal, verifies the bundled signed universal daemon and its uploaded copy, installs it under the remote account's `Application Support` by version, and starts it through a `gui/$UID` LaunchAgent. No step uses `sudo` or writes under `/Applications`; a failed copy does not reach launchd.

⌘K offers **Connect to a Machine…**, and a typed `user@host` becomes a
connection row. A window belongs to one machine; its title names that machine,
and the Window menu groups hidden windows under their machine. While a
connection is down the last exact screen stays visible and is marked
reconnecting. Keys typed then are dropped, never queued or replayed. After app
quit, network loss or sleep the app reattaches the same pane at the same view
size and replaces the screen with the daemon's next snapshot as a whole.

## Browser panes

Use `WKWebView` for the page and AppKit for controls. Create it lazily; releasing a background page must preserve its URL.

- Use a dedicated `WKWebsiteDataStore`; private panes use a nonpersistent store.
- No native script bridge to the page. Pages cannot access the daemon socket, terminal or filesystem API.
- Accept HTTP(S) navigation, with plain HTTP allowed for web content only and labeled “Not secure”. Confirm external schemes and permissions; block arbitrary local-file navigation.
- Downloads need a visible destination. Camera, microphone and location need site-specific consent and matching usage descriptions.
- Handle popups, HTTP authentication, invalid certificates and web-process termination. Never silently bypass certificate errors.
- The focused web page receives text input; reserved app shortcuts remain available.
- WebKit is the system engine. Compatibility with another engine, its extensions or its saved passwords is not promised. Some services may reject embedded sign-in; offer **Open in default browser**.

## Daemon lifecycle

Bundle `davincid` and register a per-user `LaunchAgent` through `SMAppService`.
A release app bundle registers on launch; `scripts/dev`, `DAVINCI_PROFILE=dev`
and a `.dev` bundle skip registration so the development loop never creates a
login item. The packaged `Contents/Library/LaunchAgents/<bundle-id>.agent.plist`
is packaging input: the app validates it before calling launchd and treats a
malformed file as a hard failure.

- `ProcessType=Interactive` and `LimitLoadToSessionType=Aqua`; unset jobs can be
  resource-throttled, and the Aqua session supplies the GUI services a local
  daemon needs.
- `RunAtLoad` restores the agent after logout/login.
- `KeepAlive` with `SuccessfulExit=false` restarts an unexpected failure but not
  an intentional clean stop. The daemon exits nonzero only when it fails, so a
  `ThrottleInterval=10` keeps a crash loop from spinning.
- The app records the bundle path and the daemon's file identity. On launch it
  registers when launchd reports no item, and it unregisters then re-registers
  when the app moved, the recorded bundle disappeared, or the daemon was
  replaced in place. An uninstall removes the item and its record.
- Discover a healthy socket first. Use a lock to prevent two daemons.
- Start login shells with a deliberate environment. Never assume launchd supplied the user's terminal environment; P1.5 strips launchd variables and does not take an environment from the agent plist.
- Do not persist the complete environment.
- Write structured logs beside the socket. A record contains a level, static event name, PID, clocks and numeric or boolean fields; there is no string field, so terminal contents, input, environment values and tokens cannot enter a log. Rotate at a fixed size with a fixed number of backups, and drop rather than block when the disk is full.
- Keep a crash marker and a small `status.json` beside the socket. A marker left by a previous process is reported at the next start; a clean stop removes it and replaces the status atomically.
- A clean stop saves layout and history, terminates pane jobs and pending undo records, flushes logs and exits within ten seconds. SIGTERM and SIGINT enter the same bounded sequence. A save failure, including a full disk, is reported but never prevents termination.
- Deadline arithmetic uses the monotonic clock. A wall-clock jump or a sleep/wake gap is recorded once, and does not slide or replay the stop budget.

App quit closes its socket only. “Stop all sessions” calls `server.stop` after confirmation.

## Privacy and identity

macOS's responsible-process lookup is not documented well enough to assume behavior. In P0.7, test a signed, installed build in a clean VM or account: Files and Folders, Automation, Local Network, notifications, clipboard, Keychain and SSH agent. Record the prompting identity and behavior after update. Do not request Full Disk Access at launch.

The bundle declares camera, microphone, folder, volume and local-network usage descriptions. It does not declare location. `davinci doctor` checks the installed bundle's identifier, display name, usage descriptions, signature and bundled LaunchAgent without starting the daemon; use it before recording the prompt matrix. The clean-account rows in [evidence](evidence.md#p142-privacy-identity-and-prompt-matrix) remain open until a Developer ID-signed release is available.

## Release and install

`scripts/package` builds the same universal bundle for both architectures,
signs the daemon, CLI and app with Developer ID and the hardened runtime, then
notarizes and staples the app and disk image. It also writes a Homebrew cask
with a fixed checksum. The cask installs `daVinci.app` and links `davinci` into
Homebrew's bin; the bundled CLI finds its daemon through a relative link. A
manual install adds `Contents/Resources/bin` to `PATH` instead.

The release bundle has no development profile or override environment. State,
logs and the socket stay under `~/Library/Application Support/daVinci/`.
Complete removal is `brew uninstall --cask --zap davinci` or
`scripts/uninstall` for a manual install; both remove the app, release state,
preferences, caches, WebKit data and logs. The dev profile under `daVinci Dev`
is separate and untouched. See [release packaging](release.md).

Release builds use Developer ID, hardened runtime and notarization. App Sandbox
is not a v1 target because general shells need user-selected system access.

## Updates

The daemon updates after sessions end by default. The app compares the daemon
shipped in its bundle with the one launchd is running:

- A matching build does nothing. With no running daemon, the bundled one starts.
- A different build with no sessions is replaced immediately; there is no work
  to end.
- A different build with live sessions is kept. The bundled daemon is only
  pending, and it starts after the last session ends. This applies in both
  directions, so an older app never downgrades a newer daemon while it is busy.
- Only the named destructive choice, “Update now and end sessions,” stops a
  live daemon. Waiting and keeping the running daemon never end a session.
- The launch-agent repair uses the same gate. `unregister()` stops the running
  job, so an in-place daemon replacement, a moved app or a deleted old bundle
  must be deferred while sessions are live.

The daemon protocol still carries no release version. The app names each image
from the release that shipped it and uses the on-disk identity to detect a
replacement. The control protocol remains version-negotiated for attach.

In-place `exec` is a later option: serialize state, keep only selected PTY
descriptors, clear close-on-exec immediately before `exec`, rebuild `kqueue`,
adopt known children and verify state. A minimal PTY/child handoff worked in our
spike; a complete daemon upgrade is unproven.
