# Decisions

Append; do not rewrite accepted history. Use: status, decision, reason, consequence, revisit condition.

## D1 — Mirroring client/server

**Accepted.** The daemon and each client use a terminal engine; clients receive snapshot plus ordered events. This gives persistence and native scroll/search without a terminal nested in a terminal. It costs duplicate terminal state and strict ordering. Revisit only if differential tests cannot be made reliable.

## D2 — Public libghostty-vt C API, pinned to 1.0.2

**Accepted.** It supplies tested terminal behavior and snapshots under MIT. One wrapper owns all calls. We own fonts and rendering. Updates require differential, snapshot and performance tests. Do not depend on application internals.

## D3 — Zig core, Swift/AppKit app, CoreText/Metal renderer

**Accepted.** Zig suits the PTY/daemon core and C ABI; native Swift APIs suit macOS UI. We avoid maintaining Objective-C bridges for the entire app. See D11 for tooling.

## D4 — One per-user daemon, one state-owning thread

**Accepted for v1.** It simplifies ordering and the trust boundary. Measured parsing leaves headroom, but one crash affects all sessions. Keep third-party extension code out. Revisit process-per-workspace if fault injection or profiles justify its complexity.

## D5 — launchd through SMAppService

**Accepted pending signed-build spike.** The app should not parent user work. Revisit if privacy identity, environment or update tests fail.

## D6 — Explicit resync instead of unlimited buffering

**Accepted.** A slow client must not slow a program or exhaust memory. Snapshot bandwidth is the cost.

## D7 — No network listener in v1

**Accepted.** Local peer checks and SSH are smaller security surfaces than inventing authentication. Revisit for a separately reviewed remote design.

## D8 — MIT and original implementation

**Accepted.** Keep the existing MIT license. Third-party use is API-level with notices. Contributions follow the originality rules.

## D9 — Equal engine builds for terminal attachment

**Accepted.** The snapshot format has no cross-version ABI promise. Control operations remain version-negotiated, and plain-text read remains available during mismatch.

## D10 — General multiplexer with browser panes

**Accepted.** V1 focuses on normal sessions, tabs and splits. It does not include an attention inbox, notes or research captures. Browser is a second pane type using the system's WebKit in the app. This avoids bundling a browser engine, but web pages do not survive app exit and engine compatibility is limited. Revisit only if required sites fail in WebKit.

## D11 — SwiftPM and Command Line Tools; Xcode optional

**Accepted.** The app builds with SwiftPM and a script assembles the bundle, so there is no Xcode project to maintain. Metal shaders compile at run time, the icon is a plain `.icns`, and Swift tests use a small runner until a tested alternative exists. Xcode is needed only for tools it alone provides. Revisit if startup shader cost or a required SDK demands a full Xcode build.
