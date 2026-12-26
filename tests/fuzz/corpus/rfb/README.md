# RFB server corpus (P32.1)

Each file is a synthetic byte stream a hostile RFB server could send to the
screen client during the handshake. Every byte is generated from the RFB 3.8
layout in RFC 6143; nothing is recorded from a real machine, screen or SSH
session, and no file holds a credential.

The replay test in
[`macos/Sources/Screen/Tests/RFBHandshakeTests.swift`](../../../../macos/Sources/Screen/Tests/RFBHandshakeTests.swift)
feeds each stream whole, one byte at a time and split at every position, and
requires the same outcome each way. Run it with
`macos/Sources/Screen/run-rfb-tests.sh`.

| File | What it covers |
|---|---|
| `handshake-none.hex` | macOS-style `RFB 003.889`, security type None, ServerInit |
| `handshake-38.hex` | `RFB 003.008`, several offered types, the client picks None |
| `trailing-update.hex` | a complete handshake followed by session bytes |
| `old-version.hex` | `RFB 003.003`, which has no SecurityResult and is refused |
| `bad-version.hex` | a version string with a non-digit |
| `no-security.hex` | zero security types and a reason |
| `unknown-security.hex` | only a type the client did not list |
| `zero-security-type.hex` | an offered type of zero |
| `security-failed.hex` | a failed SecurityResult and its reason |
| `oversized-reason.hex` | a reason length far above the limit |
| `oversized-name.hex` | a desktop name length far above the limit |
| `zero-dimensions.hex` | a ServerInit with zero width |
| `truncated-init.hex` | a stream that stops inside ServerInit |
