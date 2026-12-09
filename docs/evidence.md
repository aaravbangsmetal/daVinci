# Evidence

Measured 1 Dec 2026 on an 8 GB Apple M2, macOS 26.5.1, battery power, using throwaway C probes and libghostty-vt 1.0.2. These are feasibility results, not release benchmarks.

| Question | Result | Design effect |
|---|---|---|
| Does snapshot + later bytes reproduce a terminal? | 1,000/1,000 randomized trials matched after decode/re-encode; cuts occurred at arbitrary bytes and included a later resize | Mirroring is viable |
| Are raw snapshots canonical? | No: 7/1,000 raw encodings differed; all 7 decoded/re-encoded equal | Never compare raw bytes |
| Must resize stay ordered? | Moving resize 300 bytes later changed 184/200 cases | Share one sequence |
| Snapshot cost, 12,800 lines | 1.3 MB input became 3.5 MB; encode 1.4–1.6 ms; full decode 4.3 ms | Chunk history; cap it |
| Renderable decode | 0.07–0.09 ms after bytes were available | Draw before history |
| Engine parsing | 566–624 MB/s on one synthetic stream | One daemon thread is a good starting point |
| PTY read size | 50 MB took 48,829 reads, max 1,024 bytes each; about 21 MB/s with that command | Coalesce reads; measure end to end |
| PTY input capacity | 1,022 bytes before `EAGAIN` with a non-reading raw-mode child | Nonblocking write queue |
| Exit without draining | Present at 400 ms; gone at 700 ms | Always drain promptly |
| Immediate exit, 2026-12-09 | Throwaway C probe, 50 trials per case: a child exiting after 10 bytes took about 612 ms to reap when the parent held no slave, and 3.9 ms when it held one. Reading after the unheld exit recovered 0/20; with a held slave it recovered 20/20. | Hold a slave until the exit drain |
| PTY + process events | `kqueue` reported both | Use `kqueue` |
| `exec` handoff | One shell and PTY remained usable; parent could still reap it | Upgrade path is possible |
| Toolchain, 2026-12-07 | macOS 27.2.1, Xcode 27.2, SDK 27.2. SwiftPM 6.4 wrote `sdk 14.0` into `LC_BUILD_VERSION`; `scripts/bundle` rewrote it to 27.2 with `vtool` before signing, and the app then used the current design (16 pt traffic lights, new settings search layout). The headers-only `CDavinci` target needed one empty translation unit under SwiftPM 6.4. | Verify the SDK field on the built bundle, not the compiler invocation |
| App work without full Xcode | With Command Line Tools: SwiftPM built; a test binary linked and ran AppKit, WebKit, Metal and ServiceManagement; runtime shader compilation and ad hoc signing worked. `xctest`, `actool` and `metal` were missing; SDK was 15.5 | Xcode is optional; see toolchain rows below |
| Single-thread daemon probe, nine flooding panes | Key→PTY→daemon→mirror p50 0.11, p99 0.23 ms; 1,000 keys; floods drained ~210 MB/s total at ~99% of one core | Keep one thread; per-turn budget of 4–64 KiB made little difference |
| Same probe, no flood | p50 0.04, p99 0.24, max 5.1 ms | Find the cause of rare outliers |
| Live output during history restore | 100/100 row counts matched | Draw at READY |
| Resize during history restore | 100/100 lost history | Size first, then snapshot; resnapshot after resize |
| `posix_spawn` into a PTY | The shell probe had a controlling TTY, Ctrl-C and SIGWINCH. Plain spawn averaged 0.12 ms in that probe. On macOS 26.5.1, direct children needed an explicit `TIOCSCTTY` to open `/dev/tty` and receive Ctrl-C. | Spawn a native launcher that acquires the controlling terminal before exec |
| Descriptor limit | launchd soft default 256 allowed 253 PTYs; raising it reached 508 in total (system cap 511) | Raise at startup; cap panes |
| Full 10 MiB scrollback at 120 columns | ~9,500 short colored rows; snapshot 2.0 MB in 1.6 ms; full compression 3.3 ms, 14→5 MB in one run | Compress when idle; byte limit is not a large line count |
| Full-history reflow, 120→80→120 | 2.9 and 1.1 ms | Reflow is affordable on the loop |
| Socket round trip | p50 3, p99 10 µs; default buffers 8 KiB | Set buffers explicitly |
| Zig 0.17.1 toolchain | Engine via translate-c, static library, test and executable built with Command Line Tools; first build 78 s, small rebuild 1–2 s | P0 is feasible |
| Zig 0.17.1 build, P0.1 (2 Dec 2026, same M2, macOS 26.5.1) | Clean clone, empty cache, Command Line Tools only: `zig build` 54 s, 11/11 tests passed. `-Dtarget=x86_64-macos` built both executables and the static library with `minos 14.0`; its tests passed under Rosetta 2 | Intel builds need no extra toolchain; not yet run on Intel hardware |
| Zig → Swift → signed bundle | SwiftPM app linked the Zig library and engine, ad hoc signed, ran; cold release 38 s, small debug rebuild ~1 s | Save-to-window loop can be seconds |
| Rendering, 120×40 | CoreText shape+draw 0.85 ms for simple text; Metal 4,800 quads 0.03 ms CPU, 0.41 ms GPU | CoreText first is viable |
| Cold startup costs | Runtime shader + pipeline 339 ms; spike window 345 ms after main | Do not block first frame on Metal |
| Screen-only snapshot prefix | READY reached after 7.5–113 KB in four cases, versus totals up to 1.95 MB; a truncated prefix alone decoded to READY; with full history the prefix gzipped to 4.8–20.6 KB | Screen-only catch-up for slow links |
| P17.4 slow-link simulation, 4 Dec 2026 | Virtual 80 ms RTT, 5 Mbit/s, flooding pane: Ctrl-C p99 48 ms over 199 samples, second-pane echo p99 40 ms over 400 samples, adaptive window held at 64 KiB. `tests/remote/run` (model, not SSH) | Windowed accounting keeps both under 180 ms |
| P17.10 many-machine simulation, 4 Dec 2026 | 64 in-memory daemons with 4 panes each: client CPU 0.001% of one core, footprint 4.6 MiB, 18.4 wakeups/s over 5 s. Link return spread 64 retries over 978 ms, peak 3 in any 10 ms; one failed machine retried 6 times while 63 recovered. `tests/many-machines/run` (real client scheduling, no SSH) | One poll tick covers the fleet; stable per-machine phases prevent a reconnect storm |
| WebKit SOCKS proxy | Routed `example.com`; made no proxy request for `localhost` or `127.0.0.1` | Remote loopback needs a port forward |
| WebKit loading | Loopback HTTP worked; remote HTTP failed with −1022 until web-content HTTP was allowed | Scope the exception to web content |
| Swift 6 text input | Plain `NSTextInputClient` conformance failed with SDK 15.5; `@preconcurrency` compiled | Use it |
| Toolchain, 6 Dec 2026 | macOS 26.5.1 with Command Line Tools only: SDK 15.5, no `actool`; `vtool` reports the app built with `sdk 15.5`, and it runs in the legacy appearance | An SDK-26 build is required for the system design (D34). Assumption: no pixels have been measured on an SDK-26 build yet |

## Limits of these tests

- The random input covered text, color, cursor, alternate screen, title, regions, Unicode, queries and one resize. It did not cover images, every terminal mode, overload or concurrent clients.
- PTY throughput includes the generating command and is not a macOS maximum.
- The exit threshold is observed behavior, not an API guarantee.
- Parsing input is synthetic. No complete daemon or renderer exists.
- The daemon probe had no protocol, persistence, attached flood viewers or real renderer. Rendering spikes used simple text, offscreen Metal, a 60 Hz display.
- Results from one Mac do not establish Intel, older-macOS or memory behavior.
- The P17.4 slow-link harness is a virtual-time model of the link and the
  daemon's window accounting. It does not include SSH, a real PTY or a renderer.
  P17.8's automated disconnect test covers the client side of that gap; the
  two-Mac run below is still the end-to-end proof.

## P17.8 remote disconnect proof

Measured 4 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, macOS 26.5.1,
arm64) with Zig 0.17.1. The automated half is the seeded client test
`1,000 seeded random disconnects recover the screen and never replay input` in
`src/client/connection-test.zig`; it runs as part of `zig build test`.

| Check | Result |
|---|---|
| Seeded random disconnects | 1,000/1,000 reconnected and reached READY with the expected screen |
| Cut points | handshake, attach response, snapshot, live output and a queued input frame, including mid-frame offsets |
| Input replay | 0 input frames on any post-disconnect connection; a new key after reattach arrived exactly once |
| Failure path | a queued input frame cut before it was written was reported incomplete and discarded |
| Allocations | the client suite's allocation checks passed; the seeded loop runs under `std.testing.allocator` with no leak |
| `scripts/check` | passed after retrying an unrelated SSH fixture timeout (`ssh-test.test.a password comes from askpass...`) |

Not run: the real two-Mac guest-account run. This host has one logged-in
account, no second Mac and no root to create a guest account or enable Remote
Login. The procedure is recorded in
[remote](remote.md#proof). P17.8 stays open until that run is recorded.

## P0.6 terminal baselines

Measured 2 Dec 2026 on a Mac14,2 (Apple M2, 8 GiB, native arm64), macOS
26.5.1 (25F80), on AC power with `pmset` Low Power Mode set to 1. Run
[`tests/bench/run`](../tests/bench/README.md) from the repository root with
Zig 0.17.1 and Apple Clang 17.0.0 (clang-1700.0.13.5). The runner used
`-O3` and linked the pinned libghostty-vt 1.0.2 `ReleaseFast` archive.

Each run measured parser writes, snapshot encode, full snapshot decode
and socket round trips in sequence. The terminal was 120×40 with a 10 MiB
scrollback cap and 1 MiB parser continuation limit. Parse fed 38,912 bytes
in writes of up to 4 KiB. Snapshot used 622,592 input bytes, retained
8,153 history rows and encoded 2,060,989 bytes. Socket round trips echoed
64 bytes over an in-process Unix socket pair with an echo thread and
8,192-byte send and receive buffers.

Each cell lists p50 / p95 / p99 in **nanoseconds**, with warmups excluded.

| Workload | Samples / warmups per run | Run 1 | Run 2 | Run 3 |
|---|---:|---:|---:|---:|
| Parse | 500 / 20 | 268,500 / 842,958 / 13,872,167 | 279,750 / 1,363,208 / 8,495,209 | 265,208 / 522,167 / 6,370,708 |
| Snapshot encode | 300 / 20 | 1,713,250 / 22,637,875 / 50,689,250 | 1,648,292 / 4,971,708 / 12,472,500 | 1,589,875 / 12,077,834 / 19,882,709 |
| Snapshot full decode | 300 / 20 | 9,390,791 / 94,592,000 / 131,323,583 | 7,220,792 / 44,268,375 / 93,004,041 | 8,065,334 / 72,178,916 / 162,697,958 |
| Socket round trip | 4,000 / 200 | 8,500 / 83,250 / 556,208 | 8,208 / 77,041 / 338,792 | 6,625 / 36,542 / 201,750 |

The shared host's one-minute load averages before the three runs were
44.00, 51.92 and 57.28. The tail latencies varied substantially. These
measurements cover the VT engine and socket transport in isolation.
Repeat under controlled host load before deriving performance gates.

## P0.7 signed-agent spike

Measured 3 Dec 2026 on the same Mac (macOS 26.5.1, 25F80, arm64), in the
logged-in user's GUI session, with a throwaway app bundle built for this
probe. The host had no Apple-issued code-signing identity
(`security find-identity -v -p codesigning` returned 0) and no
noninteractive admin access, so neither a clean account nor a Developer ID
build was available. I made local self-signed code-signing certificates in
temporary keychains instead. `codesign` accepted them and `SMAppService`
accepted the app, but `spctl` rejected it as not notarized. The
clean-account and privacy-identity rows below are therefore not
measurements of a properly signed release build; they are limits this
spike could not close.

The app bundle contained `Contents/Library/LaunchAgents/<label>.plist`
with `Label`, `BundleProgram=Contents/MacOS/<agent>` and `RunAtLoad`, and
called `SMAppService.agent(plistName:).register()`. A minimal plist and
`ProcessType=Interactive` plus `AssociatedBundleIdentifiers` both
registered; a plist missing its closing `</plist>` failed with
`SMAppServiceErrorDomain Code=109 "plist content is invalid"`. The agent
started immediately after registration. `launchctl print` reported the
parent bundle identifier and version, `state = running`, and PID 1 as the
parent. The bundle ran from a temporary directory, so an SMAppService
agent did not need `/Applications`.

| Probe | Observed | Design effect |
|---|---|---|
| Environment | 11 variables. `HOME`, `TMPDIR`, `SHELL`, `USER`, `LOGNAME`, `PATH`, `SSH_AUTH_SOCK` and `XPC_*` were present; `LANG`, `LC_ALL`, `TERM`, `TERM_PROGRAM`, `SSH_AGENT_PID` and the dev profile variable were absent. `PATH` was launchd's default, not the user's login `PATH`. Working directory was `/`. | Apply P1.5 rules; never inherit the launchd environment as the user's shell environment. |
| Shell spawn | `/bin/zsh -lc` exited 0 with no controlling terminal. | Interactive shells must get their PTY from the daemon, not from launchd. |
| SSH agent | `SSH_AUTH_SOCK` was present but belonged to launchd; `SSH_AGENT_PID` was absent; `ssh-add -l` exited 1 and found no identities. | Pass the user's agent socket from the app. Do not treat launchd's inherited variable as a working agent. |
| Keychain | Adding, reading and deleting a generic-password test item all exited 0 without a prompt; the login keychain was already unlocked. | Works in this session. Locked-keychain and clean-account prompts remain unmeasured. |
| Notifications | `UNUserNotificationCenter.requestAuthorization` returned granted=false with `UNErrorDomain Code=1`; `osascript display notification` exited 0 but is attributed to `osascript`, not daVinci. | Notification identity needs a bundled, LaunchServices-registered, properly signed app; unverified here. |
| Clipboard | `pbcopy` then `pbpaste` round-tripped a sentinel, and the original clipboard was restored, without a prompt. | Works in this session. Paste consent from another app was not tested. |
| Folder privacy | Access to `Documents`, `Desktop` and `Downloads` created TCC rows with `auth_value=2` (allowed) and no dialog appeared in System Events polling; one first `Documents` access timed out at 8 s. The account was not clean. | Prompt text, identity and clean-account behavior remain unverified; P14.2 must measure them. |
| Binary update | Replacing the registered agent executable changed its signature. The job then reported `last exit reason = OS_REASON_CODESIGNING`, `job state = spawn failed`, `properties = ... needs LWCR update`, and `last exit code = 78: EX_CONFIG`. `SMAppService.unregister()` plus `register()` did not repair it. `launchctl bootout gui/$UID/<label>` followed by re-registration repaired one attempt; a repeat under a fresh label failed again. The throwaway certificate has `TeamIdentifier=not set`, so launchd pins the exact code hash. | Developer ID team signing is the production fix. Without it, every update needs an explicit bootout/re-register and stale-job handling. |

**D5 outcome: replaced.** D5 is not confirmed as written. Launch through
`SMAppService` works, and environment, Keychain, clipboard and shells are
usable with the P1.5 rules. But update behavior failed for every identity
available to this spike, and privacy identity could not be measured in a
clean account. For v1, depend on D5 only in this narrower form:

- P14.1 registers the agent from the app bundle and treats the plist as
  packaging input; a malformed plist is a hard registration error.
- P14.3 must produce a Developer ID-signed, notarized app before P14.1 and
  P14.5 rely on in-place helper updates. Until then, an update must boot
  the job out and re-register it, and must handle the stale
  `needs LWCR update` / `OS_REASON_CODESIGNING` state without assuming
  `unregister()` alone repairs it.
- P14.2 must record the clean-account prompt matrix on a Developer ID
  build. It remains unverified here, including notification identity.
- The daemon must receive the user's SSH agent and shell environment from
  the app; launchd's inherited `SSH_AUTH_SOCK` is not enough.

If P14.3 cannot guarantee Developer ID signing, replace `SMAppService` with
a start method whose update path does not depend on launchd's recorded code
requirement. The matching `docs/decisions.md` edit is outside this task's
owned path; carry it with P14.1.

## P0.8 remote-session spike

Measured 3 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, macOS 26.5.1), without
root and without a second Mac or a VM. The probe was a shell script, not
`davincid`. Two throwaway `/usr/sbin/sshd` listeners ran on loopback high ports:
one started from the logged-in Aqua shell with `UsePAM no`, one with `UsePAM yes`
so `pam_launchd` created the login session the way Remote Login does. A probe
wrote a heartbeat, `launchctl managername` and a `pbcopy` result every two
seconds. LaunchAgents were bootstrapped into `gui/$(id -u)` either from the Aqua
shell or from an SSH session.

| Question | Result | Design effect |
|---|---|---|
| What session does an SSH command get? | With PAM, `launchctl managername` was `System`, not `Aqua`. `pbcopy` returned 1 and left the Aqua clipboard unchanged. `screencapture` failed with `could not create image from display`. `open -a TextEdit` returned 0 but no app appeared. | SSH commands cannot rely on the GUI session's clipboard, screen or LaunchServices. |
| Does an SSH-started foreground process survive disconnect? | Without a TTY it kept beating for 15 s after the client was killed; it stopped only on an explicit `SIGTERM`. With `ssh -tt` it died as soon as the client was killed. | SSH survival is inconsistent; do not depend on it. |
| Can the daemon be loaded into Aqua from SSH? | `launchctl bootstrap gui/$(id -u) …` succeeded from the SSH `System` session. The job ran with `managername=Aqua`, PPID 1 and `pbcopy` round-tripping, and kept beating after that SSH connection closed. A later session could still see and boot it out. | One startup method works from both local and remote. |
| What can an Aqua LaunchAgent do without a signed identity? | `open -a TextEdit` launched a visible app and `pbcopy`/`pbpaste` round-tripped. A bounded Apple Events query to System Events timed out after 4 s with no output, consistent with a pending TCC authorization prompt. `screencapture` still failed with `could not create image from display`. | The Aqua domain supplies GUI services, but privacy prompts need a real signed identity (P0.7, P14.2). |
| Keychain while logged in | `security` read the login keychain from both the Aqua agent and the SSH `System` session, because login had unlocked it. | Unlocked-login access is not the hard case; locked and nobody-logged-in cases are unmeasured. |

Decision basis: use one per-user LaunchAgent in the `gui/$UID` (Aqua) domain for
local and remote. Locally the app registers it (`SMAppService`, D5); remotely the
SSH bridge installs the same plist and runs `launchctl bootstrap gui/$UID`. The
job gets the GUI session's Keychain, clipboard and privacy identity, and launchd
owns it so an SSH disconnect cannot kill it.

The documented difference: this method requires an active GUI login on that
machine. Logout tears down `gui/$UID`, and with nobody logged in there is no Aqua
domain to bootstrap into, so remote sessions cannot start then. V1 should state
that limit rather than promise headless remote start. If headless start is
required later, it needs a second `LimitLoadToSessionType Background` agent and a
separate answer for Keychain, clipboard and prompts; that is a decision for P5.8
and P14.1, not this spike.

Not measured:

- A real second Mac over a network, host keys, agent forwarding and latency.
  Those belong to P17.
- GUI logout, nobody logged in and sleep. Each would end or suspend this shared
  host's console session; no VM is available and there is no root. A sleeping
  Mac is unreachable and launchd jobs resume with the kernel, and logout destroys
  `gui/$UID` jobs; both are expected launchd behavior, not measurements here.
- A locked keychain, and privacy prompts from a signed app identity (P0.7).
- The real daemon: the probe was a shell script.

## P14.2 privacy identity and prompt matrix

Measured 4 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, macOS 26.5.1,
25F80, arm64). The account is a normal administrator account, **not** a fresh
account. `security find-identity -v -p codesigning` returned `0 valid
identities found`, and this host has no noninteractive admin access, so a
Developer ID build and a second clean account could not be created. That is the
same limit recorded in P0.7; the rows below separate what this host measured
from what still needs a clean account and a signed release build.

The bundle was built with `scripts/dev --no-launch`, which runs `zig build`,
`swift build` and `scripts/bundle` to produce
`zig-out/dev/daVinci Dev.app` (ad hoc signed, `com.davinci.app.dev`, no
LaunchAgent because the dev loop starts the daemon directly). The command under
test was:

```sh
zig-out/bin/davinci doctor --bundle "zig-out/dev/daVinci Dev.app"
```

It exited `0` with `0 failure(s), 2 warning(s)`:

| Check | Result |
|---|---|
| identity | ok: `com.davinci.app.dev (daVinci Dev) 0.0.0` |
| usage | ok: camera, microphone, folders and local network descriptions are present |
| signature | warning: ad-hoc signature; a development rebuild changes the prompt identity |
| launch-agent | warning: no bundled LaunchAgent; the development app starts the daemon directly |
| location | ok: location stays unavailable and is not declared |

After P14.1 merged, the same app bundled with
`scripts/bundle --launch-agent` reported:

```sh
zig-out/bin/davinci doctor --bundle /tmp/p142-bundle/daVinci Dev.app
# [ok] launch-agent: com.davinci.app.dev.agent -> Contents/MacOS/davincid
# doctor: 0 failure(s), 1 warning(s)
```

The remaining warning is the ad hoc signature. The bundled agent matches the
P14.1 template: `ProcessType=Interactive`, an
`AssociatedBundleIdentifiers` entry for the app, and `KeepAlive` with
`SuccessfulExit=false`.

After P14.3 merged, a release-profile bundle built with
`scripts/bundle --profile release --version 0.1.0 --build 7 --sign adhoc
--launch-agent` carried every usage description with the release identity and
agent:

```sh
zig-out/bin/davinci doctor --bundle /tmp/p142-release/daVinci.app
# [ok] identity: com.davinci.app (daVinci) 0.1.0
# [ok] usage: camera, microphone, folders and local network descriptions are present
# [FAIL] signature: a release bundle needs a Developer ID Application signature
# [ok] launch-agent: com.davinci.app.agent -> Contents/MacOS/davincid
# [ok] location: location stays unavailable and is not declared
```

The one failure is the unsigned release signature this host cannot provide, not
a bundle-shape regression.

The same command with `--json` printed the same five checks and `"ok":true`. A
missing bundle (`--bundle /nonexistent/daVinci.app`) exited `1` with
`davinci: doctor: BundleNotFound`.

The identity and description fields in the bundled `Info.plist` are:

| Field | Value |
|---|---|
| `CFBundleIdentifier` | `com.davinci.app.dev` (release: `com.davinci.app`) |
| `CFBundleDisplayName` | `daVinci Dev` (release: `daVinci`) |
| `CFBundleExecutable` | `daVinci` |
| `NSCameraUsageDescription` | present, names a browser-pane site |
| `NSMicrophoneUsageDescription` | present, names a browser-pane site |
| `NSDesktopFolderUsageDescription` | present, names folder access |
| `NSDocumentsFolderUsageDescription` | present, names folder access |
| `NSDownloadsFolderUsageDescription` | present, names folder access |
| `NSRemovableVolumesUsageDescription` | present, names folder access |
| `NSNetworkVolumesUsageDescription` | present, names folder access |
| `NSLocalNetworkUsageDescription` | present, names an SSH host the person chose |
| location keys | absent on purpose |

### Prompt matrix

"Launch" is whether the app asks when it starts. Code inspection of
`macos/Sources` finds no capture, location or TCC request on the startup path;
the only media callback is
`BrowserIsolationUIDelegate.webView(_:requestMediaCapturePermissionFor:...)`,
which WebKit calls after a site asks for a device.

| Capability | When it can be requested | Launch request? | Responsible identity | Clean-account result |
|---|---|---|---|---|
| Camera | A browser-pane site calls `getUserMedia` and the pane grants it | no | signed app bundle | not measured; needs Developer ID and clean account |
| Microphone | Same as camera | no | signed app bundle | not measured; needs Developer ID and clean account |
| Desktop folder | A program reads or writes `~/Desktop` | no | signed app bundle | not measured; P0.7 saw allowed TCC rows in a non-clean account |
| Documents folder | A program reads or writes `~/Documents` | no | signed app bundle | not measured; P0.7 saw one first access time out at 8 s |
| Downloads folder | A program reads or writes `~/Downloads` | no | signed app bundle | not measured; P0.7 saw allowed TCC rows in a non-clean account |
| Removable volumes | A program opens a volume under `/Volumes` | no | signed app bundle | not measured |
| Network volumes | A program opens a network mount | no | signed app bundle | not measured |
| Local network | A program or the SSH transport reaches a host | no | signed app bundle | not measured |
| Location | Never: browser panes do not grant location | no | none declared | not applicable; the app declares no location key |
| Notifications | A long command finishes and the person enabled the notice | no | signed app bundle | not measured; P0.7 could not grant in a non-clean account |
| Automation / Apple Events | No path in the daemon or app | no | not used | not applicable |
| Full Disk Access | Never requested | no | not requested | not applicable |
| Screen Recording | Never requested; rendering uses the app's own surfaces | no | not requested | not applicable |
| Accessibility | Never requested; the app exposes its own accessibility tree | no | not requested | not applicable |
| Clipboard | The person pastes or copies; reads are denied by the terminal engine | no | signed app bundle | not measured |

The matrix is recorded, but the clean-account column cannot be filled honestly
without a Developer ID build and a fresh account. P14.3 merged the packaging
pipeline, but this host still has no signing identity; until a signed release
is installed on a clean account these rows stay unverified and the release risk
stays open.

## P8.4 pacing

Measured 4 Dec 2026 on a Mac14,2 (Apple M2, 8 GiB, arm64), macOS 26.5.1
(25F80), on AC power with Low Power Mode off. The harness is
[`tests/pacing`](../tests/pacing/README.md); run it with `tests/pacing/run`.

The virtual model drives the real `TerminalPacingDriver` at a 60 Hz and 120 Hz
cadence. "Input" is one state change delivered to the view's frame request; the
reported wait is the pacer's coalescing delay before the present callback and
the present work is a real 120x40 CoreText frame drawn inside that callback.
The idle case separates every change by at least four frames, so the display
link is already paused and the callback runs at once. The saturated case sends
jittered changes faster than the panel. This is frame-request-to-present, not
key-to-photon.

| Rate | Scenario | Samples | Wait p50 / p95 / p99 (µs) | Present work p50 / p95 / p99 (µs) | Input to present p50 / p95 / p99 (µs) |
|---:|---|---:|---:|---:|---:|
| 60 Hz | idle | 400 | 0 / 0 / 0 | 3501 / 3900 / 4449 | 3501 / 3900 / 4449 |
| 60 Hz | saturated | 92 | 718 / 1879 / 12754 | 3435 / 3549 / 3898 | 4188 / 5301 / 16177 |
| 120 Hz | idle | 400 | 0 / 0 / 0 | 3479 / 3751 / 4086 | 3479 / 3751 / 4086 |
| 120 Hz | saturated | 92 | 436 / 853 / 7804 | 3632 / 3870 / 4150 | 4066 / 4640 / 11435 |

Three repeated runs agreed within about 0.1 ms at p50; the saturated wait tail
and the 120 Hz totals varied by up to 0.5 ms. The idle fast path added no wait
at either rate. Under saturation the median coalescing wait roughly halved
from 60 Hz to 120 Hz and the p99 halved with it. The p99 figures are dominated
by the few changes that arrive just after a tick.

The same run compared two and three drawables with direct and transaction
presentation on an offscreen `CAMetalLayer` (1,000 frames each). Numbers are
p50 / p95 / p99 in µs.

| Drawables | Presentation | Acquire drawable | Present call |
|---:|---|---:|---:|
| 2 | direct | 8847 / 25323 / 25514 | 10 / 24 / 42 |
| 2 | transaction | 8625 / 8937 / 8996 | 65 / 162 / 452 |
| 3 | direct | 8815 / 25213 / 25442 | 15 / 28 / 69 |
| 3 | transaction | 8737 / 8935 / 8979 | 52 / 154 / 219 |

Two and three drawables did not separate beyond run-to-run noise. Transaction
presentation cut the drawable-acquire tail from about 25 ms to about 9 ms but
added roughly 40–400 µs of CPU to each present. The default stays at two
drawables and direct presentation: memory is lower and the per-present cost is
smaller, while the acquire tail belongs to an offscreen probe that does not
model an attached display. This is the "published results conflict" case; the
measurement is kept rather than treated as a settled universal rule.

Limitations: the pacing numbers use a virtual clock for the cadence, so they
show the pacer's contribution and the real render cost, not the compositor's
scanout. The offscreen layer recycles drawables without a window server
compositor. Neither measures a hidden window, a sleeping display or a real
keyboard event; those are covered by the state-machine tests and remain to be
re-run once app terminal attachment (P11.6) lands.

### Issue #390: regression or noise

Measured 9 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, arm64), macOS 27.2.1
(26B131), on AC power with Low Power Mode off. The harness ran five times on
`a929fff` (the earlier commit named in the issue) and five times on `40e67cb`
(main at the time), with no other build running.

| Rate | Scenario | `a929fff` p50 | `40e67cb` p50 | `a929fff` p99 | `40e67cb` p99 | `a929fff` max range | `40e67cb` max range |
|---:|---|---:|---:|---:|---:|---:|---:|
| 60 Hz | idle | 5556 | 5514 | 9387 | 6273 | 15743–25108 | 16440–27819 |
| 60 Hz | saturated | 5545 | 5449 | 6181 | 8660 | 5611–11008 | 5923–30189 |
| 60 Hz | mixed | 5517 | 5450 | 7475 | 7105 | 9519–28139 | 9583–35507 |
| 120 Hz | idle | 5481 | 5471 | 7283 | 6212 | 7232–26444 | 6392–11190 |
| 120 Hz | saturated | 5458 | 5484 | 5955 | 6145 | 5812–6986 | 5776–6749 |
| 120 Hz | mixed | 5457 | 5444 | 6208 | 6675 | 6299–32440 | 6678–28476 |

Values are µs: p50 and p99 are medians of five runs, min and max are the
range of the five single frames. Frame work p50 agreed within 1% in every
case; no case rose by more than 0.2 ms. The p99 and max moved in both
directions between runs, and both commits produced single frames of 30 ms or
more. This host measured about 5.5 ms p50 where the December table above
recorded 3.5 ms on macOS 26.5.1; the comparison is between the two commits on
this host, not against that table.

The failing hosted run measured 174,847 µs p99 on the 60 Hz saturated case
with 92 samples. The harness does not build app chrome, so glass, the activity
spinner and the quick-connect panel are not on this path; the measured frame
work is the CoreText terminal renderer. Verdict: **noise**, not a regression.

At 92 samples the nearest-rank p99 was the single worst frame, so one
scheduler stall decided the result. The harness now presents at least 500
frames in every case (600 idle, about 700 saturated, about 810 mixed) and the
gate requires that minimum. At 600 frames p99 is the sixth-worst frame and at
700 the seventh-worst, so a single stall moves `max` only. The self-test checks
that a clean report with one 200 ms stall passes and that the old 92-sample
report fails the sample-count requirement. Five runs of the new harness found
one 50.2 ms frame in the 60 Hz saturated case; p99 in that run was 15.1 ms and
the median p99 across the five runs was 6.6 ms.

Three hosted `budgets` runs measured 120 Hz idle p99 of 9,291, 17,672 and
22,525 µs with the new counts, and all three passed. A fourth hosted run
measured 48,001.6 µs on that case against the 48,000 µs ci limit, while its
60 Hz idle p99 was 27,757 µs and its saturated p99s were 33,299 and 34,334 µs.
The run-to-run spread on the shared runner is as wide as the within-run
percentile width, so the gate now runs the harness three times and checks the
median of each case's p99 across the runs. One loaded run out of three cannot
fail it; two still can, and every run must still meet the sample counts and
the idle fast path. A pacing run takes about 1.5 minutes on a loaded runner,
so three runs fit the job's time budget. The self-test checks that one stalled
run of three passes and that two slow runs of three fail.

## P15.6 idle power baseline

Measured 3 Dec 2026 on a Mac14,2 (Apple M2, 8 GiB, arm64), macOS 26.5.1
(25F80), on battery with the display on and Low Power Mode off. `pmset`
reported `Battery Power`, no external supply and no charging. Power Nap was
on. The Zig daemon and the Swift app were `ReleaseFast` and release builds.

The harness is [`tests/power`](../tests/power/README.md). It samples
`proc_pid_rusage(2)` before and after a 120-second idle window, reads the
smart battery's design capacity and voltage, and projects the measured energy
to 24 hours. A projection of 1% of the design capacity fails. The daemon had
no panes because `window.create` is not implemented yet; the app was its empty
AppKit window. The terminal is not attached to the app yet, so these numbers
are the pre-renderer baseline and do not exercise P8.4 pacing.

```sh
zig build -Doptimize=ReleaseFast
swift build -c release --package-path macos
tests/power/run --duration 120 --pid daemon=<pid> --pid app=<pid>
```

| Run | Design energy | Daemon energy | App energy | Package wakeups | Interrupt wakeups | App CPU | Projected 24 h | Result |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 187,561 J | 0 J | 5.525 mJ | 0 | 4 | 0.091 ms | 0.002121% | pass |
| 2 | 190,567 J | 0 J | 2.040 mJ | 0 | 4 | 0.101 ms | 0.000771% | pass |

The idle daemon reported no measurable energy or wakeups in either run. The
app stayed at 0.0008–0.0021% of the battery per projected day, far below the
1% threshold, so an idle day is not visible in battery use for this build.
Footprints were 6.24 MB for the daemon and 15.7–15.9 MB for the app.

`proc_pid_rusage` can report zero for a process that did not run in a short
window, so these numbers are a lower bound. They cover no visible terminal,
no display link, no sleep and no occluded window. Re-run the same probe once
P8.4 and terminal attachment land in a visible window, and use the result as a
P15.1 budget gate; a regression there is a pacing regression, not a harness
error.

## P12.7 browser memory baseline

Measured 4 Dec 2026 on a Mac14,2 (Apple M2, 8 GiB, arm64), macOS 26.5.1
(25F80), on AC power with Low Power Mode on. A throwaway Swift probe was built
`-O` from the real `BrowserPane` and `TerminalView` sources. It created ten
`TerminalView`s with blank 120×40 frames and ten `WebKitBrowserPage`s loading a
20 KiB page from a loopback HTTP server, attached them to one offscreen
window, and read the app's `phys_footprint` through `task_info` plus the summed
RSS of the ten `com.apple.WebKit.WebContent` processes from `ps`.

| Run | State | App physical footprint | Web content RSS | Total |
|---|---|---:|---:|---:|
| 1 | Ten pages live + ten terminal views | 21 MiB | 299 MiB | 320 MiB |
| 2 | Ten pages live + ten terminal views | 21 MiB | 302 MiB | 323 MiB |
| 3 | Ten pages live + ten terminal views | 21 MiB | 301 MiB | 322 MiB |
| 1 | All ten pages suspended | 21 MiB | 309 MiB | 330 MiB |
| 2 | All ten pages suspended | 21 MiB | 308 MiB | 329 MiB |
| 3 | All ten pages suspended | 21 MiB | 307 MiB | 328 MiB |

The app view layer stayed at 21 MiB in every run; almost all of the footprint
is ten web content processes. Releasing the `WKWebView`s did not make WebKit
exit those processes within six seconds. WebKit shares the system pressure
notification and reclaims its processes on its own schedule, so suspension
returns the views and their page memory to WebKit rather than promising an
immediate RSS drop. What the pane guarantees is that the URL, zoom and
inspector setting survive, and that a page with unsaved form input is kept
live.

Recorded budget: **640 MiB** for ten browser pages plus ten terminal panes on
this baseline. The measured view layer is about 322 MiB, leaving roughly
320 MiB for ten live PTYs, their shell children and retained scrollback. This
is a pre-integration probe: `TerminalView` is the real view but has a blank
frame source, and the workspace does not host live panes yet. P15.1 turns this
into a gate once terminal and browser panes are attached.

Limitations: `ps` RSS counts shared pages in every process, so the web content
number is an upper bound. The probe used text pages and no video, canvas or GPU
work. A real ten-pane session, Intel Mac and actual kernel memory pressure
remain unmeasured.

## Unproven release risks

1. Daemon behavior with no GUI login, GUI logout and sleep; the SSH and Aqua
   startup paths are measured in P0.8, but no real remote network, logout or
   nobody-logged-in test has been run. Also resize/output behavior with a real
   busy full-screen program.
2. Privacy identity for a signed `SMAppService` agent and its children; P0.7 tested only a self-signed build in a non-clean account, so the clean-account prompt matrix is still unmeasured.
3. Multi-pane fairness, slow-client recovery and memory under load.
4. Accurate text, IME, accessibility and low-power rendering.
5. Browser-pane compatibility and permission behavior; only page loading and a pre-integration memory probe have been measured.
6. Reliable daemon upgrade with live sessions.
7. A Developer ID-signed, notarized release installed on a clean Mac. P14.3
   exercises the pipeline and install/uninstall paths, but this host has no
   signing identity and no notary profile.

Primary references: local `launchd.plist(5)`, [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice), [WKWebView](https://developer.apple.com/documentation/webkit/wkwebview), [engine documentation](https://lib.ghostty.org/).

## P9.3 incremental find

Measured 3 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, macOS 26.5.1,
arm64) with the debug `davinci-app-test` binary built by
`swift build --package-path macos`. The probe built 10 MiB of retained text as
10,240 rows of 1,024 characters with the needle only in the last row, then ran
`FindSession` with a 4 ms per-slice budget. The test measured process CPU time,
not wall time, so a shared host preempting the process does not look like
blocking.

| Probe | Result | Design effect |
|---|---|---|
| Change the query over 10 MiB | 4 µs and zero rows scanned | Typing only resets the scan cursor |
| Search the whole 10 MiB | 723 slices, longest CPU slice 4.4 ms | Scan work is spread across run-loop turns |
| Match result | one match, in the final row | The scan reaches the newest row |
| Appended rows after a partial scan | scanned prefix kept, new rows searched | Live output does not restart the whole search |

The same probe in a release build passed with the same checks. These numbers
cover literal find over retained rows; they do not include rendering the
highlights or drawing a real pane.

## P14.3 release packaging

Measured 4 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, macOS 26.5.1, arm64)
with Command Line Tools 26.5 and the pinned Zig 0.17.1. The host had no Apple
code-signing identity (`security find-identity -v -p codesigning` returned 0
valid identities), so Developer ID signing, notarization and the clean-Mac
Gatekeeper check could not be run. The unsigned universal bundle, the hardened
runtime command path and the install/uninstall behavior were measured.

| Probe | Command | Result |
|---|---|---|
| Fully universal bundle | `scripts/package --version 0.1.0 --build 1 --unsigned` | `daVinci`, `davincid` and `davinci` each report `x86_64 arm64`; the CLI-to-daemon symlink resolves and the P14.1 launch agent is present |
| Unsigned reproducibility | the same command twice, comparing `sha256(daVinci-0.1.0.zip)` | `9f8c52de6d19b63a764c9120c03fa8f2465dd9a407c694a42c833729e62a9e5c` both times |
| Hardened runtime | `scripts/package --version 0.1.0 --build 1 --identity - --no-notarize` | `codesign --verify --deep --strict` passes; CodeDirectory flags are `adhoc,runtime` |
| Package checks | `tests/package/run` | all passed: release plist, universal slices, launch agent, daemon link, signed ad hoc bundle, deterministic zip, cask shape, complete uninstall in a throwaway home and idempotent second uninstall |

The deterministic zip normalizes entry timestamps to `SOURCE_DATE_EPOCH`, sorts
paths and preserves symlinks and mode bits. Developer ID signatures carry an
Apple timestamp, so only the unsigned bundle and zip are expected to match
across runs; the signed artifacts are not.

The install test creates the app plus state, caches, preferences, saved state
and WebKit data under a temporary home, runs `scripts/uninstall --yes
--no-stop`, and requires every release path to be gone while a `daVinci Dev`
sentinel survives. It is a clean-home proxy, not a clean Mac with Gatekeeper
and notarization. That run still needs a Developer ID identity on a machine
without prior daVinci state.

## P14.6 live handoff

Measured 4 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, macOS 26.5.1, arm64)
with the pinned Zig 0.17.1. `tests/integration/live-handoff` builds a probe
that alternates process images with `execve` while one direct child floods a
PTY. Before each `exec` the probe drains ready bytes, advances a fixed-width
record parser, writes and verifies the bounded journal, and carries any
partial record. The next image validates the journal, restores
close-on-exec and continues. It deliberately corrupts the journal at handoff
500 in a second run.

| Probe | Command | Result |
|---|---|---|
| Handoffs under flood | `tests/integration/live-handoff` | 1,000 handoffs, 1,001 complete 1,024-byte records, one PID throughout; 9.9 s wall |
| Safe fallback | same command, corrupting the journal at handoff 500 | new image rejected the journal, printed `safe fallback (journal rejected)` and exited 75 without adopting the inherited descriptor |
| Journal unit tests | `zig test src/daemon/handoff.zig -lc` | 8/8 passed: round-trip, determinism, every truncation and single-byte corruption, unknown version, bounds, atomic replace, failed save keeps the old record, 1,000 in-memory cycles, descriptor flags |

The probe measures an inherited PTY master and a live child across `exec`; it
does not restore an authoritative terminal from the snapshot payload. The
public terminal API can restore a mirror today, so wiring authoritative
restore remains a follow-up before enabling handoff in `davincid`.
## P15.3 endurance

Measured 4 Dec 2026 on the same Mac14,2 (Apple M2, 8 GiB, macOS 26.5.1,
arm64), on battery, with the harness built by `tests/endurance/run` at
`-O ReleaseFast`. The harness drives the real daemon event loop and per-pane
terminal pipeline: 100 real PTYs, eight panes flooding `/usr/bin/yes`, a real
snapshot-to-mirror attach every 20 seconds, three grid/display sizes every 30
seconds and one process suspension at 60 seconds. It samples physical footprint
with `proc_pid_rusage` and open descriptors with `fcntl(F_GETFD)`.

```sh
tests/endurance/run --duration 180 --sample 10 --resize 30 --attach 20 \
    --sleep-at 60 --sleep 3 --verbose
```

| Point | Footprint | Descriptors |
|---|---:|---:|
| Before the event loop | not recorded | 3 |
| After 10 s | 88,965,624 B | 104 |
| After 30 s | 86,327,824 B | 104 |
| After 60 s (resize transient) | 134,234,736 B | 104 |
| After 90 s | 80,151,152 B | 104 |
| After 120 s | 80,282,272 B | 104 |
| After 180 s | 100,106,960 B | 104 |
| After the panes closed | 6,226,304 B | 4 |
| After the loop closed | not recorded | 3 |

The run took 18 samples. Steady-state minimum and maximum were 80,151,152 B
and 134,234,736 B, and the first-to-last trend was 13,779,136 B, below the
32 MiB limit. The 60 s peak is the display-resize transient; it falls back to
the 80–100 MB band and does not grow afterward. The 104 descriptors are the
three standard streams, 100 PTY masters and the kqueue. The final count is
exactly the pre-loop count of 3. There were eight attachments, six resizes,
one suspension, 0 pane errors and 0 early child exits; the run moved
10,456,663,668 bytes through the panes.

The recorded run is 180 seconds, not the 72-hour release condition. The same
harness is the gate at release length:

```sh
tests/endurance/run --hours 72 --sample 60 --resize 600 --attach 900 \
    --sleep-at 21600 --sleep 30
```

Limits: the app, AppKit, WebKit, WindowServer and the GPU are absent; this
measures the daemon pane pipeline. The sleep is a process suspension rather
than a power-management transition, and the display change is a grid and
cell-size resize rather than a monitor move. The 72-hour run still needs a
dedicated Mac and has not been recorded here.

## P15.1 budget gates

P15.1 does not add a measurement. It turns the P0.6, P8.4, P12.7 and P15.6
records above into `tests/budgets/baselines.json`, which `scripts/check` applies
on every change. A report with the wrong schema, too few samples or a metric
over its limit fails.

| Gate | Limit | Source |
|---|---:|---|
| Idle pacing wait, p99 | 1,000 µs | P8.4 idle fast path; a display-link wait is about one tick |
| Frame work, p50 | 8,000 µs | [testing](testing.md) at 60 Hz, both profiles |
| Frame work, p99 | 8,000 µs | [testing](testing.md) at 60 Hz; ci allows 5× |
| Parse p99 | 41,616,501 ns | 3× the worst of three P0.6 runs |
| Snapshot encode p99 | 152,067,750 ns | 3× the worst of three P0.6 runs |
| Snapshot decode p99 | 488,093,874 ns | 3× the worst of three P0.6 runs |
| Socket round trip p99 | 1,668,624 ns | 3× the worst of three P0.6 runs |
| Idle energy, projected day | 1% | P15.6 threshold |
| Idle CPU | 0.5% of one core | [testing](testing.md) target |
| Ten pages + ten terminals | 640 MiB | P12.7 recorded budget |

The CI profile keeps median frame work at the target and multiplies only the
p99 by 5 for scheduling spikes on a shared hosted runner. The idle fast-path
ceiling, sample counts and schemas are not scaled. The release profile uses the
target for both. The terminal allowance is deliberately loose because
the P0.6 runs were taken at load averages of 44–57 and the tails varied by
several times; this gate catches an order-of-magnitude regression, not normal
host noise. Re-measure under controlled load before tightening it.

Battery power and browser memory remain release-checklist runs: a hosted runner
has neither a battery nor a reproducible ten-pane session. Their reports use
the same checker at `--profile release`.

## P17.10 many machines

Measured 4 Dec 2026 on a Mac14,2 (Apple M2, 8 GiB, arm64), macOS 26.5.1
(25F80), with `tests/many-machines/run` built at `-O ReleaseFast`. The harness
drives the real client `App` and `Connection` scheduling with 64 in-memory
daemons. Each daemon models four panes, and every machine attaches one mirror
through the real handshake, attach response and snapshot decode. It samples
this process with `proc_pid_rusage(RUSAGE_INFO_V6)`.

Idle budget run:

```sh
tests/many-machines/run --duration 5
```

```json
{"schema":"davinci.many-machines.v1","machines":64,"panes_per_machine":4,"panes":256,"attached":64,"elapsed_ms":5003,"cpu_percent":0.001,"footprint_mib":4.6,"wakeups":92,"wakeups_per_second":18.4,"cpu_budget_percent":5.0,"footprint_budget_mib":128.0,"wakeup_budget_per_second":120.0,"pass":true}
```

The 92 wakeups are the 50 ms app poll over the 5 s window, about 18 per second
for the whole fleet. A connected idle machine schedules no timer of its own, so
the count does not scale with the machine count. The footprint is the 64 real
client mirrors and their connections; the daemons are in-memory peers.

Reconnect run:

```sh
tests/many-machines/run --self-test
```

```text
ok: simulated machines 64 with 4 panes each (256 panes)
ok: all 64 machines attached before the outage
ok: all 64 machines detached for the shared outage
ok: link return spread 64 retries over 978 ms, peak 3 in 10 ms
ok: one failing machine retried 6 times without delaying 63 healthy machines
```

All sixty-four machines lose the same link. After it returns, their stable
per-machine phases spread the retries across 978 ms; no 10 ms bucket contains
more than three. One machine is then made permanently unreachable. It keeps
retrying on its own deadline while all 63 healthy machines return to READY.

Limits: the harness does not run SSH, a second Mac, PTYs or a renderer, and the
link transition is a generation change on an in-memory transport. It measures
the client process only, not AppKit, WindowServer or energy. P17.8 owns the
real two-Mac proof.
## P15.5 compatibility probes

Measured 4 Dec 2026 on a Mac14,2 (Apple M2, 8 GiB, arm64), macOS 26.5.1
(25F80), on battery power, with Zig 0.17.1 and the pinned libghostty-vt 1.0.2.

The probe ran each program in a real PTY at 100×30 with `TERM=xterm-256color`,
`COLORTERM=truecolor`, `TERM_PROGRAM=daVinci` and `LC_ALL=en_US.UTF-8`, drove
it with scripted keystrokes, and captured the raw output bytes. A throwaway C
probe then fed those bytes through libghostty-vt's public C API and formatted
the active screen as plain text; the checks below compare that text and, for
editors, the file the program wrote. The probe is not committed because this
task owns only documentation; the method is the same one in
[`tests/bench/terminal.c`](../tests/bench/terminal.c).

| Program | Probe | Result |
|---|---|---|
| vim 9.1 | `vim -u NONE -N -n -i NONE --cmd 'set mouse=a' FILE`; insert `hello from vim`, screenshot, `:wq` | screen contains the text; saved file matched; exit 0; alternate screen and mouse reporting enabled in the stream |
| nano | insert `hello from nano`, `Ctrl-O`, Enter, `Ctrl-X` | screen contains the text; saved file matched; exit 0 |
| less | open a 60-line file, screenshot, `/` search, `q` | first screen and the searched later line both rendered; exit 0 |
| more | open a 20-line file, screenshot, `q` | first screen rendered; exit 0 |
| man | `man less` through the default pager, screenshot, `q` | formatted `LESS(1)` page rendered; exit 0 |
| POSIX prompt | `sh -c 'printf "PROMPT_MARKER> "; read x; printf "GOT:%s\n" "$x"'` | prompt rendered before input and `GOT:hello` after; exit 0 |
| top | `top -l 1 -n 5 -o cpu` | `Processes:` header and process columns rendered |
| GNU screen | `screen -q`, screenshot | alternate screen entered; the process was killed after capture, so clean exit was not measured |
| conformance smoke | synthetic cursor addressing, erase in line, tabs, wide CJK, combining acute and alternate-screen restore | cursor, wide, combining, erase and alternate-screen restore all matched; exit 0 |

The engine-level runs do not cover a daVinci pane. The daemon in this build
dispatches only `server.status` and `server.stop`; `davinci new` and
`davinci ls` returned `davinci: unsupported: The daemon does not implement this
method yet.` and exit 1. Pane creation, attach, input and resize therefore
remain untested end to end.

Tool and platform checks on the same host:

| Check | Result |
|---|---|
| `zig build test` | exit 0 |
| `zig build -Dtarget=x86_64-macos` | exit 0; `file` reported a 64-bit `x86_64` executable |
| `zig build test -Dtarget=x86_64-macos` | 138/139 under Rosetta 2; `child-exit-test` timed out waiting for an immediate PTY exit in two runs. Native `zig build test` passed, so this is recorded as an Intel-path gap, not a native failure. |
| `ssh -V` | `OpenSSH_10.2p1, LibreSSL 3.3.6` |
| SSH to localhost | exit 255; no `sshd` is listening on port 22 |
| Container runtime | none of `docker`, `podman` or `container` is installed |
| Agent binaries | `claude`, `codex`, `gemini` and `cursor-agent` exist; none was run because an authenticated agent session is out of scope |
| `infocmp xterm-256color` | exit 0 |

Limits: all program results are engine-boundary results with no AppKit view, no
real keyboard or mouse events, no app renderer and no pane resize. One arm64
host was measured; Intel hardware and macOS 14–16 were not. No published
conformance suite (vttest, esctest or similar) was installed or run. The
[compatibility matrix](compatibility.md) marks each of these as a gap.

## UI verification (batch13 B11), 9 Dec 2026

Measured on the same Mac14,2 (Apple M2, 8 GiB), macOS 27.2, Xcode 27.2 and SDK
27.2. Screen Recording is not granted to the batch, so the window evidence is
the offscreen 2× renders plus the live Accessibility checks; no screen capture
is claimed.

| Check | Result |
|---|---|
| `davinci-app-test` | `all app-shell tests passed`; one WebKit isolation navigation check flaked on an intermediate run and passed on rerun |
| `davinci-app-test --design` | 93 checks passed; 56 PNGs in light and dark at 2× |
| `davinci-app-test --settings-shots` | 36 images: nine panes in light, dark and high-contrast dark, plus the Remote Hosts populated and Server running states |
| `sh macos/Sources/Workspace/run-tests.sh` | all 194 checks passed |
| `sh macos/Sources/TerminalView/run-tests.sh` | all 723 checks passed |
| `scripts/design-lint` | passed, 16 baseline lines unchanged |
| `scripts/design-ax --appearance dark --click` | 31 passed, 0 failed, 1 skipped (saved-host row: the isolated profile has none) |
| `scripts/design-ax --appearance light --click` | 31 passed, 0 failed, 1 skipped |
| `scripts/check` | `check: all passed` |
| bundle | app `minos 14.0`, `sdk 27.2`; daemon `minos 14.0`, `sdk 27.0` |

The live check found one defect. On macOS 27.2 the window server's
`performWindowDragWithEvent:` can end without beginning for a custom title row,
so dragging the first pane's empty header did not move the window. The header
now moves the frame from the pointer on 27.2 only and keeps the system drag on
earlier and later releases. Re-run: `PASS window.drag` in both appearances.

Two smaller corrections came from reading the captures against the contract.
A remote window titled itself with the hardcoded word `Terminal` before the
session name arrived; it now uses the machine or session name, and a local
window with no session keeps an empty title rather than the app name. The
full-screen and split-limit evidence fixtures painted a second, unfocused paper
inside the card, so their PNGs showed an inset rectangle that the app does not
draw; the fixtures now leave the paper to the card.

Not run: a live 1× window and split screen (one 2× display, no second display);
a real screen capture (Screen Recording not granted); VoiceOver speech (roles,
labels and values were checked through the Accessibility tree and the app
tests); system-wide Reduce Motion, Increase Contrast and Reduce Transparency
(the same paths were exercised through code-level overrides in the design
renders).

## Login session (batch14 E02), 9 Dec 2026

Measured on macOS 27.2: `login -flp -l <user> <program>` prints
`Last login: <date> on ttysNNN`, writes utmpx, keeps the pane's environment
with `-p` and the working directory with `-l`, and the shell reads a login
argv[0]. `login(1)` forks the program and always exits 0 after it, so the
daemon runs a supervisor that starts `login` plus a wrapper that waits for the
shell; `exit 7` reaches the pane as 7. `.hushlogin` is read from the passwd
home, not `$HOME`, and suppresses the record when it exists.

## E01 terminal colour replies (batch14), 9 Dec 2026

Measured on the same Mac14,2 (Apple M2, 8 GiB), macOS 27.2, Xcode 27.2 and SDK
27.2, with Zig 0.17.1 and the pinned libghostty-vt 1.0.2.

- The daemon test `a real child reads the OSC 11 reply from its pane within
  250 ms` runs `/bin/sh` on a pane's real PTY. The shell writes
  `ESC ] 11 ; ? ESC \`, reads exactly the 25-byte reply with `dd`, and exits 0
  only when all 25 bytes arrived. Round trip from `posix_spawn` to child exit:
  **16–21 ms across three runs**. The assertion is `< 250 ms`, the interval
  such programs wait.
- The Authority tests pin the reply bytes for `OSC 10`, `OSC 11`, `OSC 12`
  and `OSC 4 ; 1 ; ?` to the test theme's values, e.g.
  `rgb:1212/1616/1b1b` for its background.
- The service tests apply `theme.set` to two live panes and to a pane created
  afterwards, and a restarted service answers `OSC 11` in a pane created before
  any client connects from the persisted record.

These are local measurements on one arm64 host and do not include SSH or a
remote daemon.
