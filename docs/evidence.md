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
| App work without full Xcode | With Command Line Tools: SwiftPM built; a test binary linked and ran AppKit, WebKit, Metal and ServiceManagement; runtime shader compilation and ad hoc signing worked. `xctest`, `actool` and `metal` were missing; SDK was 15.5 | Xcode is optional; the Zig build and bundle script remain untested |

## Limits of these tests

- The random input covered text, color, cursor, alternate screen, title, regions, Unicode, queries and one resize. It did not cover images, every terminal mode, overload or concurrent clients.
- PTY throughput includes the generating command and is not a macOS maximum.
- The exit threshold is observed behavior, not an API guarantee.
- Parsing input is synthetic. No complete daemon or renderer exists.
- Results from one Mac do not establish Intel, older-macOS or memory behavior.

## Unproven release risks

1. Resize/output behavior with a real busy full-screen program.
2. Privacy identity for a signed `SMAppService` agent and its children.
3. Multi-pane fairness, slow-client recovery and memory under load.
4. Accurate text, IME, accessibility and low-power rendering.
5. Browser-pane compatibility, memory and permission behavior; no WebKit prototype was run.
6. Reliable daemon upgrade with live sessions.

Primary references: local `launchd.plist(5)`, [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice), [WKWebView](https://developer.apple.com/documentation/webkit/wkwebview), [engine documentation](https://lib.ghostty.org/).
