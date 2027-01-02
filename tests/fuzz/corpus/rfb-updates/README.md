# RFB update corpus (P32.1)

Generated FramebufferUpdate messages for the screen client's decoders. Every
byte comes from the encoding layouts with Python's zlib; nothing is captured
from a real screen. The Tight fixtures in
[`RFBTightTests.swift`](../../../../macos/Sources/Screen/Tests/RFBTightTests.swift)
decode them and compare the frame with a checksum computed by the generator.

| File | What it covers |
|---|---|
| `tight-first.hex` | fill; copy, palette and gradient filters on all four zlib streams; data under 12 bytes sent raw |
| `tight-second.hex` | the same streams continued, a stream reset, and a three-byte compact length |
