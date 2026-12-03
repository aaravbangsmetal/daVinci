# macOS app

The Swift app shell, built with SwiftPM in Swift 6 mode. It links the Zig
client library through the `CDavinci` C target.

## Build and test

Run the Zig build first; it installs `zig-out/lib/libdavinci_client.a`, which
the Swift package links.

```sh
zig build
swift build --package-path macos
swift run --package-path macos davinci-app-test
```

`davinci-app-test` is the XCTest replacement for now: it checks the C link, the
menu bar structure and the shell window.

## Run

```sh
swift run --package-path macos daVinci
```

The app opens an empty native window and the standard AppKit menu bar. Quit
with Command-Q.

`--smoke-test` opens the window, prints the client version it read from Zig,
then quits, so a script can verify the launch path:

```sh
swift run --package-path macos daVinci --smoke-test
```

The bundle, signing and live-reload loop arrive in P0.4. Terminal rendering is
P7, and `Sources/CDavinci/include/davinci_client.h` stays a small declaration
until the full C ABI in P6.2.

## Interaction

`Sources/DaVinciKit/Interaction` holds the view-independent copy, paste and
scroll state for P7.3:

- `TerminalLine` and `LineID` model retained content. A line's ID is stable, so
  `SelectionModel` keeps a drag selection on its text while output arrives.
- `ScrollModel` measures distance from the live bottom, eases toward a target,
  stays pinned at the bottom on output, and jumps there on typing.
- `PasteChunker` splits clipboard text on grapheme boundaries and hands raw
  chunks to a `PasteSink`. The daemon decides bracketed paste and owns the
  escape sequences.
- `Clipboard` is the AppKit glue for Command-C and Command-V.

The terminal view supplies lines each frame and forwards mouse drags as
`SelectionPoint` values; the client adapter implements `PasteSink`.
