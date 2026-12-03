# Startup

P8.5 keeps the first frame off the shader critical path. A cold launch draws
with the P7.1 CoreText renderer while Metal prepares in the background; the
view swaps drawing backends only after Metal can present a complete frame.

- `StartupRendererHost` owns the phase machine. Its first `draw` schedules a
  preparation task and immediately calls the CoreText backend, so that frame
  cannot wait for shader or pipeline compilation. Preparation and backend
  assembly are separate: a sendable resource is built off the main actor, then
  a main-actor builder turns it into a draw backend. The host installs that
  backend only after the builder succeeds.
- A failed or unavailable Metal backend is not fatal. The phase becomes
  `metalUnavailable` and CoreText keeps drawing for the launch.
- `onPhaseChange` asks the view to request one new frame. That frame is the
  first Metal frame, so no empty or half-prepared frame is presented.
- `StartupMetalBackend` wires the host to the real P8.3 renderer. `prepare`
  creates the device and command queue and compiles the instanced-quad pipeline
  through `MetalPipelineCache`; `makeBackend` only assembles a
  `MetalTerminalRenderer` around the finished pipeline on the main actor.
- `MetalPipelineCache` compiles render pipelines on the preparation task and
  persists an `MTLBinaryArchive`. A later launch resolves functions from the
  archive and skips pipeline compilation. A release build may also pass a
  compiled `.metallib`; the source path remains the fallback when that asset is
  missing or stale.
- Corrupt archives are discarded, and an unwritable cache directory only loses
  the cache: the pipeline still compiles and drawing proceeds.

The backends are frame-type agnostic. `StartupMetalBackend` supplies the
TerminalView adapter: its `makeHost` takes a CoreText draw closure and a Metal
draw closure, prepares the P8.3 pipeline in the background, and swaps only
after the real renderer can draw. The Metal closure receives the ready
`MetalTerminalRenderer` so a display layer can present its next frame.

## Test

```sh
macos/Sources/Startup/run-tests.sh
```

The runner covers the first-frame ordering, preparation off the main thread,
the no-early-swap rule, failure fallback, single-start preparation, a cold and
warm pipeline cache, offscreen Metal output, corrupt archives, an unwritable
cache, structured errors for missing functions and bad source, and the
two-phase real-renderer assembly.
