# Renderer

P8.1's font stack and procedural glyph geometry. P8.2 builds atlas pages on
top of `ResolvedFace` and `FontMetrics`; P8.3 consumes `ShapePrimitive` for
the CoreText reference path.

## Font resolution

`FontCatalog` measures a primary monospaced face and resolves each grapheme
cluster in a fixed order:

1. emoji presentation (including ZWJ sequences);
2. the primary face;
3. user fallback families, in the order supplied;
4. CoreText's system cascade;
5. `LastResort`, reported as `.lastResort` instead of hidden.

Bold and italic use a real face when one exists. If the chosen face has no such
style, `ResolvedFace.syntheticBold` / `.syntheticItalic` ask the draw layer to
stroke or shear it, so synthesis is always the last resort.

Cluster lookups are memoised in a bounded least-recently-used cache. The cache
is per `FontCatalog`, which is not thread-safe; create one per renderer thread.

`FontMetrics` rounds the measured cell once at 1x and multiplies the integer
size for higher scales. A 2x cell is therefore exactly twice the 1x cell, which
keeps procedural geometry on the same pixel grid at every scale.

## Shaping

`FontCatalog.shape` groups adjacent clusters by resolved face, then asks
CoreText to shape each run. Shaping whole runs (rather than individual
clusters) is what produces Arabic joining forms and keeps combining marks
attached to their base.

## Procedural glyphs

`ProceduralGlyph` covers:

- box drawing U+2500–U+257F, generated from Unicode character names, with
  light, heavy, double, dashed, rounded and diagonal variants;
- block elements U+2580–U+259F;
- Braille U+2800–U+28FF;
- common Powerline separators U+E0B0–U+E0BB.

`ProceduralGeometry` emits cell-local device-pixel primitives. Edges end on the
cell boundary and centre square, so neighbouring cells join without a seam.
`ProceduralDrawing` inserts the cell and flips into CoreText's y-up space.

Nerd Font icon glyphs outside the procedural ranges still resolve through the
user fallback list; when no installed face covers a private-use scalar the
catalog reports `LastResort` so the caller can draw a deliberate box.

## Tests

```sh
macos/Sources/Renderer/run-tests.sh
UPDATE_GOLDENS=1 macos/Sources/Renderer/run-tests.sh
```

The goldens under `Goldens/` are deterministic JSON at 1x and 2x. They cover
CJK, emoji ZWJ, combining marks, Arabic-shaped runs, Nerd Font symbols and box
art. Rewrite them only after reviewing the diff; they are the contract P8.2 and
P8.3 compare against.

`Goldens/glyph-weight-{metal,native}-{dark,light}-2x.png` are the evidence for
the Metal glyph-weight check: the same 12 pt line rendered through the Metal
path and through native CoreText on the dark and light paper. Regenerate them
with `UPDATE_GOLDENS=1 macos/Sources/TerminalView/run-tests.sh`; the same run
asserts the edge-pixel and ink histograms stay within 10% and 5% of native.

Exact pixels follow the macOS rasterizer and the installed font files, so the
same run also writes `Goldens/glyph-weight-host.json`: the macOS version and the
system and Menlo font versions the glyph-weight PNGs came from. On a host that
does not match that record, an exact golden mismatch prints a `skip:` naming
both hosts instead of failing; the histogram checks still run. Without the file,
every mismatch fails.
