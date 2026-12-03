# Startup

P8.5 keeps the first frame off the shader critical path. A cold launch draws
with the P7.1 CoreText renderer while Metal prepares in the background; the
view swaps drawing backends only after Metal can present a complete frame.

- `StartupRendererHost` owns the phase machine. Its first `draw` schedules a
  preparation task and immediately calls the CoreText backend, so that frame
  cannot wait for shader or pipeline compilation. A prepared backend is
  installed on the main actor; until then every frame stays on CoreText.
- A failed or unavailable Metal backend is not fatal. The phase becomes
  `metalUnavailable` and CoreText keeps drawing for the launch.
- `onPhaseChange` asks the view to request one new frame. That frame is the
  first Metal frame, so no empty or half-prepared frame is presented.
- `MetalPipelineCache` compiles render pipelines on the preparation task and
  persists an `MTLBinaryArchive`. A later launch resolves functions from the
  archive and skips pipeline compilation. A release build may also pass a
  compiled `.metallib`; the source path remains the fallback when that asset is
  missing or stale.
- Corrupt archives are discarded, and an unwritable cache directory only loses
  the cache: the pipeline still compiles and drawing proceeds.

The backends are frame-type agnostic. TerminalView supplies the CoreText
closure and a Metal closure once P8.3's draw path is available.

## Test

```sh
macos/Sources/Startup/run-tests.sh
```

The runner covers the first-frame ordering, preparation off the main thread,
the no-early-swap rule, failure fallback, single-start preparation, a cold and
warm pipeline cache, offscreen Metal output, corrupt archives, an unwritable
cache and structured errors for missing functions and bad source.
