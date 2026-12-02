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
| PTY + process events | `kqueue` reported both | Use `kqueue` |
| `exec` handoff | One shell and PTY remained usable; parent could still reap it | Upgrade path is possible |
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
| WebKit SOCKS proxy | Routed `example.com`; made no proxy request for `localhost` or `127.0.0.1` | Remote loopback needs a port forward |
| WebKit loading | Loopback HTTP worked; remote HTTP failed with −1022 until web-content HTTP was allowed | Scope the exception to web content |
| Swift 6 text input | Plain `NSTextInputClient` conformance failed with SDK 15.5; `@preconcurrency` compiled | Use it |

## Limits of these tests

- The random input covered text, color, cursor, alternate screen, title, regions, Unicode, queries and one resize. It did not cover images, every terminal mode, overload or concurrent clients.
- PTY throughput includes the generating command and is not a macOS maximum.
- The exit threshold is observed behavior, not an API guarantee.
- Parsing input is synthetic. No complete daemon or renderer exists.
- The daemon probe had no protocol, persistence, attached flood viewers or real renderer. Rendering spikes used simple text, offscreen Metal, a 60 Hz display.
- Results from one Mac do not establish Intel, older-macOS or memory behavior.

## Unproven release risks

1. Daemon behavior when started over SSH or without a GUI login; no remote or network test has been run. Also resize/output behavior with a real busy full-screen program.
2. Privacy identity for a signed `SMAppService` agent and its children.
3. Multi-pane fairness, slow-client recovery and memory under load.
4. Accurate text, IME, accessibility and low-power rendering.
5. Browser-pane compatibility, memory and permission behavior; only page loading was probed.
6. Reliable daemon upgrade with live sessions.

Primary references: local `launchd.plist(5)`, [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice), [WKWebView](https://developer.apple.com/documentation/webkit/wkwebview), [engine documentation](https://lib.ghostty.org/).
