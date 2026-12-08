import AppKit
import CoreGraphics
import CoreText
import Foundation

/// A shaping provider that records what the planner asks to shape. The draw
/// tests use it to prove the ASCII fast path skips shaping and that a cursor
/// splits a run instead of letting a ligature span the cell.
private final class RecordingShaper: GlyphShapingProviding {
    let catalog: FontCatalog
    private(set) var shapedTexts: [String] = []
    private(set) var faceCalls = 0

    init(catalog: FontCatalog) {
        self.catalog = catalog
    }

    func reset() {
        shapedTexts.removeAll()
    }

    func face(_ style: FontStyle) -> ResolvedFace {
        faceCalls += 1
        return catalog.face(style)
    }

    func shape(_ text: String, style: FontStyle) -> ShapedText {
        shapedTexts.append(text)
        return catalog.shape(text, style: style)
    }
}

@MainActor
enum DrawChecks {
    private struct PixelDifference {
        var meanError: Double
        var within8: Double
        var within16: Double
        var within32: Double
        var within64: Double
        var maximum: Int
        var pixelCount: Int
    }

    private struct Tolerance {
        var meanError: Double
        var within64: Double
        var maximum: Int

        /// A visual comparison cannot demand byte equality: CoreText's line
        /// path rasterizes each glyph at its subpixel pen while the atlas
        /// caches one image per glyph. At 1x a one-pixel stem difference can
        /// move a channel far even when the shape matches. The gate therefore
        /// bounds mean error over the whole frame, the fraction of pixels
        /// close to the reference, and the worst single channel.
        static let standard = Tolerance(meanError: 0.025, within64: 0.975, maximum: 160)
    }

    static func run(_ check: (String, Bool, String) -> Void) {
        let reference = CoreTextTerminalRenderer(
            font: TerminalFont(family: "Menlo", size: 13),
            palette: .reference
        )
        let catalog = FontCatalog(primaryFamily: "Menlo", size: 13)

        runRowCacheChecks(reference: reference, catalog: catalog, check: check)
        runShapingChecks(reference: reference, catalog: catalog, check: check)
        runInstanceKindChecks(reference: reference, catalog: catalog, check: check)
        runPixelChecks(check: check)
    }

    // MARK: - Row cache

    private static func runRowCacheChecks(
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        check: (String, Bool, String) -> Void
    ) {
        let metrics = reference.metrics
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: 6 * metrics.cellWidth,
            height: 3 * metrics.cellHeight
        )
        let planner = makePlanner(reference: reference, catalog: catalog)

        let frame = textFrame(rows: ["abcdef", "ghijkl", "mnopqr"], cursor: nil)
        _ = planner.build(frame, in: bounds)
        check(
            "draw: first frame rebuilds every row",
            planner.stats.rebuiltRows == 3 && planner.stats.reusedRows == 0,
            "rebuilt \(planner.stats.rebuiltRows), reused \(planner.stats.reusedRows)"
        )

        _ = planner.build(frame, in: bounds)
        check(
            "draw: unchanged frame reuses every row",
            planner.stats.rebuiltRows == 0 && planner.stats.reusedRows == 3,
            "rebuilt \(planner.stats.rebuiltRows), reused \(planner.stats.reusedRows)"
        )

        var changedRows = frame.screenRows
        var changedCells = changedRows[1].cells
        changedCells[0] = TerminalCell(text: "Z")
        changedRows[1] = TerminalRow(cells: changedCells)
        let changed = TerminalFrame(
            columns: frame.columns,
            rows: frame.rows,
            screen: frame.screen,
            history: frame.history,
            screenRows: changedRows,
            scrollbackOffset: frame.scrollbackOffset,
            cursor: nil,
            defaultForeground: frame.defaultForeground,
            defaultBackground: frame.defaultBackground,
            images: []
        )
        _ = planner.build(changed, in: bounds)
        check(
            "draw: one changed row rebuilds only that row",
            planner.stats.rebuiltRows == 1 && planner.stats.reusedRows == 2,
            "rebuilt \(planner.stats.rebuiltRows), reused \(planner.stats.reusedRows)"
        )

        // Moving the cursor must rebuild the old and new rows, because the
        // cursor is part of a row's cached quads.
        let cursorFrame = textFrame(
            rows: ["abcdef", "ghijkl", "mnopqr"],
            cursor: TerminalCursor(column: 1, row: 1)
        )
        _ = planner.build(cursorFrame, in: bounds)
        let moved = textFrame(
            rows: ["abcdef", "ghijkl", "mnopqr"],
            cursor: TerminalCursor(column: 1, row: 2)
        )
        _ = planner.build(moved, in: bounds)
        check(
            "draw: moving the cursor rebuilds only the two cursor rows",
            planner.stats.rebuiltRows == 2 && planner.stats.reusedRows == 1,
            "rebuilt \(planner.stats.rebuiltRows), reused \(planner.stats.reusedRows)"
        )

        // Scrolling changes every source row id, so identities move with the
        // text and the cache cannot return a stale row.
        let scrolled = TerminalFrame(
            columns: frame.columns,
            rows: frame.rows,
            screen: .primary,
            history: [TerminalRow.blank(columns: frame.columns)],
            screenRows: ["abcdef", "ghijkl", "mnopqr"].map { TerminalRow(cells: rowCells($0)) },
            scrollbackOffset: 1,
            cursor: nil,
            defaultForeground: frame.defaultForeground,
            defaultBackground: frame.defaultBackground,
            images: []
        )
        _ = planner.build(frame, in: bounds)
        _ = planner.build(scrolled, in: bounds)
        check(
            "draw: scrolling keys rows by source id, not window index",
            planner.stats.rebuiltRows == 3 && planner.stats.reusedRows == 0,
            "rebuilt \(planner.stats.rebuiltRows), reused \(planner.stats.reusedRows)"
        )
    }

    // MARK: - Shaping

    private static func runShapingChecks(
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        check: (String, Bool, String) -> Void
    ) {
        let shaper = RecordingShaper(catalog: catalog)
        let planner = makePlanner(reference: reference, catalog: catalog, shaper: shaper)
        let metrics = reference.metrics
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: 6 * metrics.cellWidth,
            height: metrics.cellHeight
        )

        _ = planner.build(textFrame(rows: ["abc"], columns: 6, cursor: nil), in: bounds)
        check(
            "draw: ASCII takes the fast path and never shapes",
            planner.stats.fastPathRuns > 0
                && planner.stats.shapedRuns == 0
                && shaper.shapedTexts.isEmpty,
            "fast \(planner.stats.fastPathRuns), shaped \(planner.stats.shapedRuns), calls \(shaper.shapedTexts)"
        )

        shaper.reset()
        _ = planner.build(textFrame(rows: ["→a"], columns: 6, cursor: nil), in: bounds)
        check(
            "draw: non-ASCII runs go through the shaper",
            planner.stats.shapedRuns > 0 && !shaper.shapedTexts.isEmpty,
            "shaped \(planner.stats.shapedRuns), calls \(shaper.shapedTexts)"
        )

        shaper.reset()
        let wide = wideFrame(cursor: TerminalCursor(column: 2, row: 0))
        _ = planner.build(wide, in: bounds)
        check(
            "draw: a cursor splits a shaped run on both sides",
            shaper.shapedTexts == ["日", "本", "語"],
            "segments \(shaper.shapedTexts)"
        )

        shaper.reset()
        let cursorAtStart = wideFrame(cursor: TerminalCursor(column: 0, row: 0))
        _ = planner.build(cursorAtStart, in: bounds)
        check(
            "draw: a cursor at the run start leaves the tail shapeable",
            shaper.shapedTexts == ["日", "本語"],
            "segments \(shaper.shapedTexts)"
        )
    }

    // MARK: - Instance kinds

    private static func runInstanceKindChecks(
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        check: (String, Bool, String) -> Void
    ) {
        let metrics = reference.metrics
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: 6 * metrics.cellWidth,
            height: 2 * metrics.cellHeight
        )
        let planner = makePlanner(reference: reference, catalog: catalog)
        planner.selections = [
            DrawSelection(
                rect: CGRect(
                    x: metrics.cellWidth,
                    y: metrics.cellHeight,
                    width: 2 * metrics.cellWidth,
                    height: metrics.cellHeight
                ),
                color: RGBAColor(red: 0.2, green: 0.3, blue: 0.5, alpha: 0.4)
            )
        ]
        planner.images = [
            DrawImage(
                id: 9,
                rect: CGRect(
                    x: 0,
                    y: 0,
                    width: 2 * metrics.cellWidth,
                    height: metrics.cellHeight
                ),
                page: 7,
                texture: SIMD4<Float>(0, 0, 1, 1)
            )
        ]
        let frame = TerminalFrame(
            columns: 6,
            rows: 2,
            screenRows: [
                TerminalRow(cells: [
                    TerminalCell(text: "U", attributes: .underline),
                    TerminalCell(text: "x"),
                ]),
                TerminalRow.blank(columns: 6),
            ],
            cursor: TerminalCursor(column: 1, row: 0, shape: .bar)
        )
        let list = planner.build(frame, in: bounds)
        let kinds = Set(list.allInstances.map(\.kind))
        check(
            "draw: instance list carries every quad kind",
            kinds.isSuperset(of: [.background, .glyph, .decoration, .cursor, .selection, .image]),
            "kinds \(kinds.map(\.rawValue).sorted())"
        )
        check(
            "draw: the background covers the viewport",
            list.background.origin == .zero
                && list.background.size == SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            "origin \(list.background.origin), size \(list.background.size)"
        )
        check(
            "draw: quads use top-left coordinates",
            list.allInstances.allSatisfy {
                $0.origin.x >= -0.5 && $0.origin.y >= -0.5
            },
            "negative origins: \(list.allInstances.filter { $0.origin.x < -0.5 || $0.origin.y < -0.5 })"
        )
        let selectionIndex = list.instances.firstIndex { $0.kind == .selection }
        let glyphIndex = list.instances.firstIndex { $0.kind == .glyph }
        check(
            "draw: selection precedes the glyphs",
            selectionIndex != nil && glyphIndex != nil
                && selectionIndex! < glyphIndex!,
            "selection \(String(describing: selectionIndex)), glyph \(String(describing: glyphIndex))"
        )
    }

    // MARK: - Pixel comparison

    private static func runPixelChecks(
        check: (String, Bool, String) -> Void
    ) {
        let frame = comparisonFrame()

        for scale in [CGFloat(1), CGFloat(2)] {
            // Cell edges round to the backing grid, so each scale gets its own
            // reference renderer; reusing a 2x measurement at 1x would put a
            // row boundary on a half pixel.
            let reference = CoreTextTerminalRenderer(
                font: TerminalFont(family: "Menlo", size: 13),
                palette: .reference,
                displayScale: scale
            )
            let catalog = FontCatalog(primaryFamily: "Menlo", size: 13)
            let metrics = reference.metrics
            let bounds = CGRect(
                x: 0,
                y: 0,
                width: 14 * metrics.cellWidth,
                height: 3 * metrics.cellHeight
            )
            let atlas = GlyphAtlas(rasterizer: CoreTextGlyphRasterizer(catalog: catalog))
            guard let metal = MetalTerminalRenderer(
                reference: reference,
                catalog: catalog,
                atlas: atlas,
                pixelScale: scale
            ) else {
                check(
                    "draw: \(Int(scale))x pixel comparison needs a Metal device",
                    true,
                    "skipped: MTLCreateSystemDefaultDevice returned nil"
                )
                continue
            }
            guard let expected = renderReference(reference, frame: frame, bounds: bounds, scale: scale),
                  let actual = metal.render(frame, in: bounds, pixelScale: scale)
            else {
                check("draw: \(Int(scale))x offscreen render exists", false, "render returned nil")
                continue
            }
            guard expected.width == actual.width, expected.height == actual.height else {
                check(
                    "draw: \(Int(scale))x render sizes match",
                    false,
                    "reference \(expected.width)x\(expected.height), metal \(actual.width)x\(actual.height)"
                )
                continue
            }
            let difference = compare(expected: expected.pixels, actual: actual.pixels)
            print(
                String(
                    format: "draw: %dx pixels=%d mean=%.5f within8=%.4f within16=%.4f within32=%.4f within64=%.4f max=%d",
                    Int(scale),
                    difference.pixelCount,
                    difference.meanError,
                    difference.within8,
                    difference.within16,
                    difference.within32,
                    difference.within64,
                    difference.maximum
                )
            )
            let tolerance = Tolerance.standard
            check(
                "draw: \(Int(scale))x pixel comparison within tolerance",
                difference.meanError <= tolerance.meanError
                    && difference.within64 >= tolerance.within64
                    && difference.maximum <= tolerance.maximum,
                String(
                    format: "mean %.5f (max %.5f), within64 %.4f (min %.4f), max %d (min %d)",
                    difference.meanError,
                    tolerance.meanError,
                    difference.within64,
                    tolerance.within64,
                    difference.maximum,
                    tolerance.maximum
                )
            )
        }
    }

    private static func wideFrame(cursor: TerminalCursor?) -> TerminalFrame {
        var cells: [TerminalCell] = []
        for character in "日本語" {
            cells.append(TerminalCell(text: String(character), width: 2))
            cells.append(.continuation)
        }
        return TerminalFrame(
            columns: 6,
            rows: 1,
            screenRows: [TerminalRow(cells: cells)],
            cursor: cursor
        )
    }

    private static func comparisonFrame() -> TerminalFrame {
        let row0 = rowCells("Hello, daVinci")
        let row1: [TerminalCell] = [
            TerminalCell(text: "B", attributes: .bold),
            TerminalCell(text: "i", attributes: .italic),
            TerminalCell(text: "u", attributes: .underline),
            TerminalCell(text: "n"),
            TerminalCell(text: "d", attributes: [.bold, .italic]),
            TerminalCell(text: "!"),
            TerminalCell(text: " "),
            TerminalCell(
                text: "X",
                foreground: .indexed(4),
                background: .indexed(1),
                attributes: .inverse
            ),
            TerminalCell(text: " "),
            TerminalCell(text: "c", foreground: .indexed(3)),
            TerminalCell(text: "o", foreground: .indexed(5)),
            TerminalCell(text: "l", foreground: .indexed(6)),
            TerminalCell(text: "o", foreground: .indexed(2)),
            TerminalCell(text: "r", foreground: .indexed(1)),
        ]
        return TerminalFrame(
            columns: 14,
            rows: 3,
            screenRows: [
                TerminalRow(cells: row0),
                TerminalRow(cells: row1),
                TerminalRow.blank(columns: 14),
            ],
            cursor: TerminalCursor(column: 4, row: 0, shape: .block)
        )
    }

    private static func renderReference(
        _ renderer: CoreTextTerminalRenderer,
        frame: TerminalFrame,
        bounds: CGRect,
        scale: CGFloat
    ) -> MetalBitmap? {
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        let created: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            context.setShouldAntialias(true)
            context.setShouldSmoothFonts(false)
            context.setAllowsFontSubpixelPositioning(true)
            context.setAllowsFontSubpixelQuantization(false)
            context.scaleBy(x: scale, y: scale)
            renderer.draw(frame, in: context, bounds: bounds)
            return true
        }
        guard created else { return nil }
        return MetalBitmap(width: width, height: height, pixels: pixels)
    }

    private static func compare(expected: [UInt8], actual: [UInt8]) -> PixelDifference {
        let count = min(expected.count, actual.count) / 4
        guard count > 0 else {
            return PixelDifference(
                meanError: .infinity,
                within8: 0,
                within16: 0,
                within32: 0,
                within64: 0,
                maximum: 255,
                pixelCount: 0
            )
        }
        var total = 0
        var within8 = 0
        var within16 = 0
        var within32 = 0
        var within64 = 0
        var maximum = 0
        for pixel in 0..<count {
            let offset = pixel * 4
            var worst = 0
            for channel in 0..<3 {
                let difference = abs(Int(expected[offset + channel]) - Int(actual[offset + channel]))
                total += difference
                worst = max(worst, difference)
            }
            maximum = max(maximum, worst)
            if worst <= 8 { within8 += 1 }
            if worst <= 16 { within16 += 1 }
            if worst <= 32 { within32 += 1 }
            if worst <= 64 { within64 += 1 }
        }
        let samples = Double(count * 3)
        return PixelDifference(
            meanError: Double(total) / samples / 255,
            within8: Double(within8) / Double(count),
            within16: Double(within16) / Double(count),
            within32: Double(within32) / Double(count),
            within64: Double(within64) / Double(count),
            maximum: maximum,
            pixelCount: count
        )
    }

    // MARK: - Builders

    private static func makePlanner(
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        shaper: (any GlyphShapingProviding)? = nil,
        pixelScale: CGFloat = 1
    ) -> InstancedDrawPlanner {
        let atlas = GlyphAtlas(rasterizer: CoreTextGlyphRasterizer(catalog: catalog))
        return InstancedDrawPlanner(
            reference: reference,
            catalog: shaper ?? catalog,
            atlas: atlas,
            pixelScale: pixelScale
        )
    }

    private static func rowCells(_ text: String) -> [TerminalCell] {
        text.map { TerminalCell(text: String($0)) }
    }

    private static func textFrame(
        rows: [String],
        columns: Int? = nil,
        cursor: TerminalCursor?
    ) -> TerminalFrame {
        let width = columns ?? (rows.map(\.count).max() ?? 0)
        return TerminalFrame(
            columns: width,
            rows: rows.count,
            screenRows: rows.map { row in
                var cells = rowCells(row)
                if cells.count < width {
                    cells.append(contentsOf: Array(repeating: .blank, count: width - cells.count))
                }
                return TerminalRow(cells: cells)
            },
            cursor: cursor
        )
    }
}
