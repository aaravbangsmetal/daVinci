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
