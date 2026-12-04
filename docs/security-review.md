# Security review

P15.4 reviews the tree against [SECURITY](../SECURITY.md). This pass covers
the local app, daemon, protocol, persistence and browser-boundary code at
`21133c5`, and the remote design in [remote](remote.md). No remote
implementation is on `main` yet, so the remote row records the documented
contract and the acceptance checks that P17.7 (hostile-daemon fuzzing and
threat-model review) and P17.9 (remote files) must satisfy when they land.
Those tasks own the implementation review; this pass owns the contract and the
checks that make the absence visible.

No high-severity issue was found in the code that ships today. Four lower
findings are recorded below; the two containing `latent` apply to browser code
that is built but not yet reachable from the shipping app.

## Method

1. Read `SECURITY.md`, [architecture](architecture.md), [remote](remote.md),
   [protocol](protocol.md), [testing](testing.md) and the P12/P14/P15/P17 task
   text.
2. Trace every `SECURITY.md` requirement to the code that enforces it and to
   the test that would fail if the enforcement disappeared.
3. Run the local checks in the final section, including the seeded protocol
   and mirror fuzzers.
4. Record what is present, what is latent, and what is not in this tree yet.
   A requirement is not marked verified because a doc says so; the code path
   must exist on `main`, and a later task must name the check it still owes.

Severity means impact if the code path is reachable: **High** loses the
user's data, crosses a trust boundary or grants native capability to a page
or remote peer; **Medium** weakens a boundary but needs another gap to matter;
**Low** is defense in depth or a missing test. `latent` means the code is not
wired into the shipping app yet.

## Trust boundaries

| Input | Trust | Boundary on `main` |
|---|---|---|
| Programs and their output | Untrusted | PTY bytes are parsed by the authoritative terminal; mirrors have no reply sink |
| Web pages | Untrusted | WebKit runs out of process; the P12.3 isolation pieces exist, but the P12.1 page is not wired to the app (SR-1) |
| Remote daemons | Untrusted | Not implemented on `main` (SR-2) |
| Local socket frames and snapshots | Untrusted until validated | Bounded frame decoder, handshake deadlines, per-peer queues, snapshot validation |
| Same-UID processes | Can act as the user | Accepted by `SECURITY.md`; not a sandbox |
| Other local users | Must be denied | Runtime path checks and `getpeereid` at accept |

The daemon has no network listener. Every `socket`/`bind`/`listen` call in
`src/daemon/` and `src/cli/` uses `AF_UNIX`; the only bind is the private
runtime socket, and its test helper is in the bridge.

## Requirement review

| Requirement | Enforcement | Evidence | Result |
|---|---|---|---|
| Web pages have no native bridge and cannot control terminals | Empty `WKUserContentController`; no handler names; no user scripts; automatic windows off | `BrowserIsolation.makeConfiguration`, `BrowserNativeMessageBoundary`; hostile-page checks in `BrowserIsolationChecks` | Pass for the isolation configuration; see SR-1 for the unwired page |
| Certificate errors and permissions are never silently accepted | Server-trust challenges use WebKit default handling; media requests start denied and are granted per origin and session; external schemes need a user click | `BrowserPage.didReceive challenge`, `BrowserIsolationUIDelegate`, `BrowserExternalSchemeGate`; `BrowserIsolationChecks` | Pass, with SR-1/SR-4 latent wiring gaps |
| Private browser URLs and data are never persisted | Nonpersistent store for private panes; browser URL capture is opt-in per pane; private URL becomes `null` | `BrowserDataStoreFactory`, `persist/snapshot.zig` `SaveBrowserUrl`, `decode-test` private-URL test | Pass in the persistence path; see SR-1 |
| Runtime and state directories are `0700`, sockets and files `0600` | Runtime, history and log directories are owned and private; lock, socket, state, history, log, status and handoff files are checked or created `0600` | `daemon/socket.zig`, `persist/store.zig`, `persist/history.zig`, `daemon/log.zig`, `daemon/lifecycle.zig`, `daemon/handoff.zig`; mode assertions in their tests | Pass |
| Verify every peer's user ID with `getpeereid` | Accept closes any peer whose effective UID differs | `socket.Listener.accept`; test "listener creates a private runtime, accepts an owned peer and unlinks on close" | Pass |
| Reject symlinked or foreign-owned runtime paths | Home components, product directories, lock, socket and stale-socket replacement are checked for owner, mode, type and link count; `NOFOLLOW` is used throughout | `socket.openHome`, `ensureOwnedDir`, `acquireLock`, `removeStaleSocket`; tests "an unsafe runtime mode is rejected" and "the lock admits one listener and a stale socket is replaced" | Pass |
| No network listener; remote uses the system SSH client only | Daemon and CLI create only `AF_UNIX` sockets | Source audit of `socket`, `bind`, `listen`, `NWListener`, `TCP` and `UDP`; `docs/remote.md` | Pass locally; remote implementation absent (SR-2) |
| Validate every length before allocation; bound nesting, sessions, queues, snapshots and images | Header length is checked before allocation; control JSON has size and depth limits; model, client, snapshot and handoff decoders validate counts and lengths; queues and images are bounded | `protocol/decoder.zig`, `protocol/frame.zig`, `protocol/limits.zig`, `protocol/control-json.zig`, `client/session.zig`, `daemon/handoff.zig`, `terminal/root.zig`; seeded protocol and mirror fuzzers | Pass; corpus published in [tests/fuzz/corpus](../tests/fuzz/corpus/README.md) |
| Clipboard reads are denied by default | The terminal registers no clipboard-read callback, so legacy and Kitty reads are denied | `terminal/effect-callbacks.zig` (`GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ` is null); test "only authority emits callbacks and mirror state agrees at every stream split" | Pass |
| Multiline or control-character paste is confirmed or bracketed | Risk assessment previews raw newlines and controls; bracketed paste leaves interpretation to the program; the daemon owns the final wrapping decision | `Interaction/PasteSafety.swift`, `Interaction/Paste.swift`; paste checks in `InteractionChecks` | Pass |
| Links open only after user action and only for approved schemes | HTTP, HTTPS and mailto are approved; control and bidi characters are rejected; file links open only through the user's link action | `TerminalView/Links.swift` `LinkResolver` and `WorkspaceLinkOpener`; link checks in `InteractionChecks` | Pass |
| Terminal image file, temporary-file and shared-memory loading is disabled | All three Kitty image media are set to null; only bounded direct image data remains | `terminal/root.zig` authority setup; test "direct image storage evicts the older image at the per-screen limit" | Pass |
| Never restore an arbitrary command automatically | Saved panes store kind, title, directory and an optional browser URL only; a new shell is started. The live handoff journal carries descriptors and opaque pane bytes, never a command, and is fully verified before adoption | `persist/snapshot.zig`, `persist/decode.zig`, `daemon/handoff.zig`; `decode-test` round-trip and migration tests, `handoff-test` corruption and flood tests | Pass |
| App updates are user-controlled and signature-verified | The feed is Ed25519-signed before any field is trusted; the artifact must be HTTPS, match its declared size and SHA-256, carry the same bundle identity and team signature, and is replaced atomically with rollback. The updater never calls the daemon or session API | `Updates/UpdateFeed.swift`, `Updates/UpdateArtifact.swift`, `Updates/UpdateInstaller.swift`, `Updates/UpdateController.swift`; `UpdatesChecks` | Pass |
| Logs contain IDs and error codes, never terminal content, input, environment or tokens | The logger exposes only integer and boolean fields and a restricted event-name alphabet; no string-value API exists | `daemon/log.zig`; tests "records are JSON lines with no string values" and "unsafe event and field names are not copied into the line" | Pass |
| Automation access can type as the user and is not a sandbox | Accepted product boundary; no token is treated as isolation | `SECURITY.md` trust model, `docs/remote.md` | Accepted risk |

## Findings

| ID | Severity | Status | Summary |
|---|---|---|---|
| SR-1 | Medium, latent | Open | The P12.1 `WebKitBrowserPage` does not use the P12.3 isolation configuration, delegates or permission store |
| SR-2 | Medium | Deferred | The remote implementation is absent; P17.7 and P17.9 own its security review and the published acceptance checks |
| SR-3 | Low | Open | Persistence decode has adversarial tests but no seeded random fuzz target in the published harness set |
| SR-4 | Low, latent | Open | The P12.1 page's server-trust challenge uses default handling and does not consult the loopback trust decision |

### SR-1: browser isolation is not adopted by the browser page

`BrowserIsolation.makeConfiguration` builds the only configuration a pane
should use, and the hostile-page checks load a page through
`BrowserIsolationUIDelegate` and `BrowserIsolationNavigationDelegate`. The
production `WebKitBrowserPage`, however, defaults to a plain
`WKWebViewConfiguration()` and installs its own delegates
(`macos/Sources/BrowserPane/BrowserPage.swift`). That configuration uses
WebKit's default website data store, and its navigation decision only chooses
download versus allow, so `file:`, `javascript:` and `data:` are not rejected
by `BrowserIsolationPolicy`. `BrowserPane` is currently linked only by the
test executable, not by `DaVinciKit` or the app, so no hostile page is
reachable from the shipping shell today. This is why the finding is latent
rather than high.

Before browser panes are wired into the app, the pane must be built from the
isolation configuration and delegates, or those primitives must move into the
`BrowserPane` target so it can use them. The hostile-page check should then
run against the real page, not only against a hand-built `WKWebView`.

### SR-2: remote implementation security is owned by P17.7 and P17.9

`SECURITY.md` treats remote daemons, their snapshots and received file names
as untrusted. `docs/remote.md` states the required outcomes: a remote cannot
open local URLs or files, run local commands, read the clipboard, reach
another machine's daemon, or stop a host key change. None of P17.1–P17.5,
P17.7 or P17.9 is on `main`; the `src/client/ssh*`, remote-file and remote UI
paths do not exist, so there is no remote code to attack in this tree.

This review fixes the contract and publishes the acceptance checks below.
When P17.7 and P17.9 land they must fuzz every client decoder and effect with
hostile-daemon input and prove that an interrupted SFTP transfer leaves no
partial file under the final name and a hostile server cannot write outside
the chosen folder. Reopen this review if either task finds a high-severity
gap.

### SR-3: no seeded persistence-decode fuzz target

`persist/decode-test.zig` covers malformed envelopes, oversized input, token
counts and allocation failure, but it does not mutate accepted layouts with a
seeded random generator the way the protocol and mirror suites do
(`docs/testing.md` asks for persistence decode fuzzing). The protocol and
mirror corpora are published in `tests/fuzz/corpus/`; persistence has no
equivalent target. This is a test gap, not a known decoder defect.

### SR-4: loopback certificate consent is not on the page path

`BrowserLoadingPolicy` defines `BrowserCertificateTrust` with a
session-only, loopback-only consent decision. The production page's
`didReceive challenge` returns `performDefaultHandling` for every non-HTTP-auth
challenge, so the consent helper is not consulted. Default handling still
fails closed and never silently accepts a bad certificate, but the intended
explicit loopback flow is inert until the page is wired to the app. This
shares SR-1's fix.

## Fuzz corpus

[tests/fuzz/corpus](../tests/fuzz/corpus/README.md) publishes ten protocol
frame streams and nine synthetic terminal scripts as hexadecimal text. Every
byte is generated from the documented frame layout or a synthetic escape
sequence; no recording, clipboard contents, environment value or private path
is included. Two tests replay the corpus on every `zig build test`:
`published protocol corpus stays within the decoder invariants` and
`published terminal corpus survives a snapshot restore`.

## Verification

Run on the reviewed tree:

| Command | Result |
|---|---|
| `scripts/check` | all six steps passed (format, build, test, forbidden symbols, link check, package tests) |
| `zig build fuzz-protocol -Dfuzz-protocol-seconds=5` | passed, 32,768 iterations in 5 s, seed `0x444156494e434931` |
| `git diff --check` | no whitespace errors |

App checks are not part of `scripts/check`; the Swift test executable was not
run for this documentation-and-corpus change. The PR records the same commands
against the pushed head.

## Remote acceptance checklist for a later pass

- Every client decoder rejects a hostile daemon's malformed frame, length,
  sequence, snapshot and effect without allocating past its bound.
- No remote input can open a local URL or file, run a local process, read the
  clipboard, notify without the pane's active window, or reach another
  machine.
- SFTP names are sanitized to the chosen folder; interrupted transfers never
  leave a partial file under the final name; nothing opens automatically.
- A changed host key stops the connection with no bypass.
