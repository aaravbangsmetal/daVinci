import CoreGraphics
import CoreText
import Foundation

/// Deterministic glyph bitmaps for atlas tests. The pixel pattern and the
/// header bytes depend on the key, so an atlas that hands back a different
/// glyph's bytes is detected by comparing against `expected(for:)`.
final class PatternRasterizer: GlyphRasterizing {
    typealias SizeFor = (GlyphKey) -> (width: Int, height: Int)

    let sizeFor: SizeFor
    let formatFor: (GlyphKey) -> AtlasFormat
    var failureKeys: Set<GlyphKey> = []
    var overrides: [GlyphKey: GlyphBitmap] = [:]
    private(set) var calls = 0

    init(
        sizeFor: @escaping SizeFor = { key in
            let glyph = Int(key.glyph)
            let style = key.style == .regular ? 0 : 4
            return (6 + glyph % 24 + style, 9 + (glyph / 3) % 14 + style)
        },
        formatFor: @escaping (GlyphKey) -> AtlasFormat = { _ in .r8 }
    ) {
        self.sizeFor = sizeFor
        self.formatFor = formatFor
    }

    func rasterize(_ key: GlyphKey) -> GlyphBitmap? {
        calls += 1
        if failureKeys.contains(key) { return nil }
        if let bitmap = overrides[key] { return bitmap }
        return expected(for: key)
    }

    func expected(for key: GlyphKey) -> GlyphBitmap {
        let size = sizeFor(key)
        return Self.bitmap(
            for: key,
            width: size.width,
            height: size.height,
            format: formatFor(key)
        )
    }

    static func bitmap(
        for key: GlyphKey,
        width: Int,
        height: Int,
        format: AtlasFormat
    ) -> GlyphBitmap {
        let bytesPerPixel = format.bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
        let glyph = Int(key.glyph)
        let styleSalt = key.style.rawValue.unicodeScalars.reduce(0) {
            $0 &+ Int($1.value)
        }
        let fontSalt = key.font.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        let salt = glyph &+ styleSalt &* 7 &+ key.scale / 10 &+ fontSalt &* 13
        for row in 0..<height {
            for column in 0..<width {
                let value = UInt8(truncatingIfNeeded: salt &+ column &* 31 &+ row &* 17)
                let base = (row * width + column) * bytesPerPixel
                for channel in 0..<bytesPerPixel {
                    pixels[base + channel] = value &+ UInt8(truncatingIfNeeded: channel &* 53)
                }
            }
        }
        if width >= 2, height >= 1 {
            pixels[0] = UInt8(truncatingIfNeeded: glyph & 0xFF)
            pixels[1] = UInt8(truncatingIfNeeded: (glyph >> 8) & 0xFF)
        }
        return GlyphBitmap(
            format: format,
            width: width,
            height: height,
            bearingX: 1,
            bearingY: -height,
            pixels: pixels
        )
    }
}

enum AtlasTests {
    static func run(catalog: FontCatalog, reporter: Reporter) {
        runKeyTests(reporter: reporter)
        runFormatTests(reporter: reporter)
        runPackingTests(reporter: reporter)
        runGrowthTests(reporter: reporter)
        runEvictionTests(reporter: reporter)
        runFailureTests(reporter: reporter)
        runCoreTextTests(catalog: catalog, reporter: reporter)
        runPageSnapshotTests(reporter: reporter)
        runStressTest(reporter: reporter)
    }

    // MARK: - Keys

    private static func key(
        _ glyph: Int,
        font: String = "Menlo",
        scale: Int = 1000,
        style: FontStyle = .regular
    ) -> GlyphKey {
        GlyphKey(font: font, glyph: CGGlyph(glyph), scale: scale, style: style)
    }

    private static func runKeyTests(reporter: Reporter) {
        let raster = PatternRasterizer()
        let atlas = GlyphAtlas(rasterizer: raster, maxBytes: 16 * 1024 * 1024)

        let plain = key(1)
        guard let first = atlas.entry(for: plain) else {
            reporter.check("atlas places a glyph", false)
            return
        }
        reporter.check("atlas places a glyph", true)
        reporter.check("placed glyph is cached", atlas.contains(plain))

        let again = atlas.entry(for: plain)
        reporter.check("repeat lookup returns the same placement", first == again)
        reporter.check("repeat lookup does not rasterize", raster.calls == 1, "\(raster.calls)")

        func isDistinct(_ entry: AtlasEntry?, from base: AtlasEntry) -> Bool {
            guard let entry else { return false }
            return entry.pageID != base.pageID || entry.x != base.x || entry.y != base.y
        }

        let style = atlas.entry(for: key(1, style: .bold))
        let scale = atlas.entry(for: key(1, scale: 2000))
        let font = atlas.entry(for: key(1, font: "Other"))
        let otherGlyph = atlas.entry(for: key(2))

        reporter.check("style is part of the key", isDistinct(style, from: first))
        reporter.check("scale is part of the key", isDistinct(scale, from: first))
        reporter.check("font is part of the key", isDistinct(font, from: first))
        reporter.check("glyph is part of the key", isDistinct(otherGlyph, from: first))

        let scaled = GlyphKey(font: "Menlo", glyph: 3, scale: 1.5, style: .regular)
        reporter.check("fractional scale is stored in thousandths", scaled.scale == 1500)
        reporter.check("scale can be read back", scaled.scaleValue == 1.5)
    }

    // MARK: - Formats

    private static func runFormatTests(reporter: Reporter) {
        let raster = PatternRasterizer(
            formatFor: { Int($0.glyph) % 2 == 0 ? .bgra : .r8 }
        )
        let atlas = GlyphAtlas(rasterizer: raster, maxBytes: 64 * 1024 * 1024)
        _ = atlas.entry(for: key(2))
        _ = atlas.entry(for: key(3))

        let formats = Set(atlas.pageInfos().map(\.format))
        reporter.check(
            "mask and colour glyphs use different page formats",
            formats == Set([.r8, .bgra]),
            "\(formats)"
        )

        let color = atlas.glyph(for: key(2))
        let mask = atlas.glyph(for: key(3))
        reporter.check("colour glyph reports BGRA", color?.entry.format == .bgra)
        reporter.check("mask glyph reports R8", mask?.entry.format == .r8)
        reporter.check(
            "BGRA entries carry four bytes per pixel",
            color.map { $0.pixels.count == $0.entry.width * $0.entry.height * 4 } == true
        )
        reporter.check(
            "R8 entries carry one byte per pixel",
            mask.map { $0.pixels.count == $0.entry.width * $0.entry.height } == true
        )
    }

    // MARK: - Shelf packing

    private static func runPackingTests(reporter: Reporter) {
        let raster = PatternRasterizer()
        let atlas = GlyphAtlas(rasterizer: raster, maxBytes: 32 * 1024 * 1024)
        var placements: [AtlasEntry] = []
        for glyph in 0..<400 {
            guard let entry = atlas.entry(for: key(glyph)) else {
                reporter.check("packing places every glyph", false, "\(glyph)")
                return
            }
            placements.append(entry)
        }
        reporter.check("packing places every glyph", true)

        let sizes = Dictionary(
            uniqueKeysWithValues: atlas.pageInfos().map {
                ($0.id, (width: $0.width, height: $0.height))
            }
        )
        var inside = true
        var overlap = false
        for (index, entry) in placements.enumerated() {
            guard let page = sizes[entry.pageID] else {
                inside = false
                continue
            }
            if entry.x < 0 || entry.y < 0
                || entry.x + entry.width > page.width
                || entry.y + entry.height > page.height {
                inside = false
            }
            for other in placements[..<index] where other.pageID == entry.pageID {
                if entry.x < other.x + other.width && other.x < entry.x + entry.width
                    && entry.y < other.y + other.height && other.y < entry.y + entry.height {
                    overlap = true
                }
            }
        }
        reporter.check("every glyph stays inside its page", inside)
        reporter.check("packed glyphs never overlap", !overlap)
        reporter.check(
            "packing reuses a page shelf before opening a new page",
            atlas.pageCount < placements.count
        )
    }

    // MARK: - Growth

    private static func runGrowthTests(reporter: Reporter) {
        let raster = PatternRasterizer(sizeFor: { _ in (300, 200) })
        let atlas = GlyphAtlas(
            rasterizer: raster,
            initialPageSize: 2048,
            maxPageSize: 4096,
            maxBytes: 64 * 1024 * 1024
        )
        var placed = 0
        for glyph in 0..<100 {
            if atlas.entry(for: key(glyph)) != nil { placed += 1 }
        }
        reporter.check("growth places every fitting glyph", placed == 100, "\(placed)")
        reporter.check("full 2048 page grows", atlas.pageGrowthCount > 0)
        reporter.check(
            "grown page reaches 4096",
            atlas.pageInfos().contains { $0.width == 4096 && $0.height == 4096 }
        )
        reporter.check(
            "growth stays under budget",
            atlas.totalBytes <= atlas.maxBytes,
            "\(atlas.totalBytes)"
        )
    }

    // MARK: - Eviction

    private static func runEvictionTests(reporter: Reporter) {
        let raster = PatternRasterizer(sizeFor: { _ in (500, 500) })
        let pageBytes = 2048 * 2048
        let atlas = GlyphAtlas(
            rasterizer: raster,
            initialPageSize: 2048,
            maxPageSize: 2048,
            maxBytes: pageBytes * 2
        )
        for glyph in 0..<32 {
            _ = atlas.entry(for: key(glyph))
        }
        reporter.check("eviction test starts with two pages", atlas.pageCount == 2)

        _ = atlas.entry(for: key(0))
        let callsBefore = raster.calls
        _ = atlas.entry(for: key(32))

        reporter.check("a third page evicts one page", atlas.evictionCount == 1)
        reporter.check("eviction keeps the page count bounded", atlas.pageCount == 2)
        reporter.check(
            "eviction keeps the recently used page",
            atlas.contains(key(0))
        )
        reporter.check(
            "eviction drops the least recently used page",
            !atlas.contains(key(16))
        )
        reporter.check(
            "eviction stays under budget",
            atlas.totalBytes <= atlas.maxBytes,
            "\(atlas.totalBytes)"
        )

        guard let revived = atlas.glyph(for: key(16)) else {
            reporter.check("an evicted glyph can be restored", false)
            return
        }
        reporter.check("an evicted glyph rasterizes again", raster.calls > callsBefore)
        reporter.check(
            "a restored glyph has the right pixels",
            revived.pixels == raster.expected(for: key(16)).pixels
        )
    }

    // MARK: - Failure paths

    private static func runFailureTests(reporter: Reporter) {
        let raster = PatternRasterizer()
        let atlas = GlyphAtlas(rasterizer: raster, maxBytes: 16 * 1024 * 1024)

        raster.failureKeys.insert(key(7))
        reporter.check(
            "a rasterizer miss returns nil",
            atlas.entry(for: key(7)) == nil
        )
        reporter.check(
            "a rasterizer miss allocates no page",
            atlas.pageCount == 0 && atlas.totalBytes == 0
        )

        let invalid = GlyphKey(font: "Menlo", glyph: 8, scale: 1000, style: .regular)
        raster.overrides[invalid] = GlyphBitmap(
            format: .r8,
            width: 2,
            height: 2,
            pixels: [1, 2, 3]
        )
        reporter.check(
            "a malformed bitmap is rejected",
            atlas.entry(for: invalid) == nil
        )
        reporter.check("a rejected bitmap allocates no page", atlas.pageCount == 0)

        let oversized = GlyphKey(font: "Menlo", glyph: 9, scale: 1000, style: .regular)
        raster.overrides[oversized] = GlyphBitmap(
            format: .r8,
            width: 5000,
            height: 4,
            pixels: [UInt8](repeating: 1, count: 5000 * 4)
        )
        reporter.check(
            "a glyph wider than the maximum page is rejected",
            atlas.entry(for: oversized) == nil
        )

        let paddingEdge = GlyphKey(font: "Menlo", glyph: 10, scale: 1000, style: .regular)
        raster.overrides[paddingEdge] = GlyphBitmap(
            format: .r8,
            width: 4096,
            height: 1,
            pixels: [UInt8](repeating: 1, count: 4096)
        )
        reporter.check(
            "padding cannot push a glyph past the maximum page",
            atlas.entry(for: paddingEdge) == nil
        )
        reporter.check("failed placements leave the atlas empty", atlas.pageCount == 0)

        let pageSized = GlyphKey(font: "Menlo", glyph: 11, scale: 1000, style: .regular)
        raster.overrides[pageSized] = GlyphBitmap(
            format: .r8,
            width: 3000,
            height: 8,
            pixels: [UInt8](repeating: 1, count: 3000 * 8)
        )
        guard let wide = atlas.entry(for: pageSized) else {
            reporter.check("a glyph wider than the starting page opens a page", false)
            return
        }
        reporter.check("a glyph wider than the starting page opens a page", true)
        reporter.check(
            "a starting page that cannot fit a glyph is opened at the maximum size",
            wide.pageWidth == 4096 && wide.pageHeight == 4096,
            "\(wide.pageWidth)x\(wide.pageHeight)"
        )

        let tiny = GlyphAtlas(
            rasterizer: PatternRasterizer(),
            initialPageSize: 2048,
            maxPageSize: 4096,
            maxBytes: 1024
        )
        reporter.check(
            "a budget smaller than one page refuses the glyph",
            tiny.entry(for: key(1)) == nil
        )
        reporter.check("the refused glyph allocates nothing", tiny.pageCount == 0)
    }

    // MARK: - CoreText rasterizer

    private static func runCoreTextTests(catalog: FontCatalog, reporter: Reporter) {
        let rasterizer = CoreTextGlyphRasterizer(catalog: catalog)
        let face = catalog.resolve("A")
        guard let glyph = firstGlyph("A", in: face.font) else {
            reporter.check("CoreText resolves the letter A", false)
            return
        }
        let key = GlyphKey(
            font: face.postScriptName,
            glyph: glyph,
            scale: 1000,
            style: .regular
        )
        guard let mask = rasterizer.rasterize(key) else {
            reporter.check("CoreText rasterizes a mask glyph", false)
            return
        }
        reporter.check("CoreText rasterizes a mask glyph", true)
        reporter.check("ordinary glyph uses R8", mask.format == .r8)
        reporter.check("rasterized mask is tight", mask.isValid)
        reporter.check(
            "rasterized mask has coverage",
            mask.pixels.contains { $0 > 0 }
        )

        let emojiFace = catalog.resolve("😀")
        guard let emojiGlyph = firstGlyph("😀", in: emojiFace.font) else {
            reporter.check("CoreText resolves a colour glyph", false)
            return
        }
        let emojiKey = GlyphKey(
            font: emojiFace.postScriptName,
            glyph: emojiGlyph,
            scale: 1000,
            style: .regular
        )
        if let color = rasterizer.rasterize(emojiKey) {
            reporter.check("color glyph uses BGRA", color.format == .bgra)
            reporter.check("rasterized color glyph is tight", color.isValid)
            reporter.check(
                "rasterized color glyph has pixels",
                color.pixels.contains { $0 > 0 }
            )
        } else {
            reporter.check("CoreText rasterizes a color glyph", false)
        }

        let atlas = GlyphAtlas(rasterizer: rasterizer, maxBytes: 16 * 1024 * 1024)
        guard let snapshot = atlas.glyph(for: key) else {
            reporter.check("CoreText glyph enters the atlas", false)
            return
        }
        reporter.check("CoreText glyph enters the atlas", true)
        reporter.check(
            "atlas preserves CoreText pixels",
            snapshot.pixels == mask.pixels
        )
    }

    private static func firstGlyph(_ text: String, in font: CTFont) -> CGGlyph? {
        let utf16 = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        let resolved = CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count)
        guard resolved, let first = glyphs.first, first != 0 else { return nil }
        return first
    }

    // MARK: - Page snapshots

    private static func runPageSnapshotTests(reporter: Reporter) {
        let raster = PatternRasterizer()
        let atlas = GlyphAtlas(rasterizer: raster, maxBytes: 16 * 1024 * 1024)
        let plain = key(5)
        guard let entry = atlas.entry(for: plain) else {
            reporter.check("snapshot: atlas places a glyph", false)
            return
        }
        reporter.check(
            "snapshot: live page id is listed",
            atlas.pageIDs().contains(entry.pageID)
        )
        guard let snapshot = atlas.pageSnapshot(id: entry.pageID) else {
            reporter.check("snapshot: page pixels are readable", false)
            return
        }
        reporter.check("snapshot: page format matches the entry", snapshot.format == entry.format)
        reporter.check(
            "snapshot: page buffer is tightly sized",
            snapshot.pixels.count == snapshot.width * snapshot.height * snapshot.format.bytesPerPixel
        )
        reporter.check(
            "snapshot: revision is reported for the live page",
            atlas.pageRevision(id: entry.pageID) == snapshot.revision
        )

        if let glyph = atlas.glyph(for: plain) {
            let bytesPerPixel = snapshot.format.bytesPerPixel
            let pageRow = snapshot.width * bytesPerPixel
            let glyphRow = glyph.entry.width * bytesPerPixel
            var matches = true
            for row in 0..<glyph.entry.height {
                let source = (glyph.entry.y + row) * pageRow + glyph.entry.x * bytesPerPixel
                let expected = row * glyphRow
                for column in 0..<glyphRow
                where snapshot.pixels[source + column] != glyph.pixels[expected + column] {
                    matches = false
                }
            }
            reporter.check("snapshot: page contains the glyph at its placement", matches)
        } else {
            reporter.check("snapshot: glyph pixels are readable", false)
        }

        let before = snapshot.revision
        _ = atlas.entry(for: key(6))
        reporter.check(
            "snapshot: revision advances when the page changes",
            (atlas.pageRevision(id: entry.pageID) ?? before) > before
        )
        reporter.check(
            "snapshot: an unknown page has no pixels",
            atlas.pageSnapshot(id: 9_999) == nil && atlas.pageRevision(id: 9_999) == nil
        )
    }

    // MARK: - Stress

    private static func runStressTest(reporter: Reporter) {
        let raster = PatternRasterizer(
            sizeFor: { key in
                let glyph = Int(key.glyph)
                return (16 + glyph % 64, 23 + (glyph / 7) % 26)
            },
            formatFor: { Int($0.glyph) % 7 == 0 ? .bgra : .r8 }
        )
        // Smaller than the 20,000 glyphs need, so the run must evict pages
        // rather than merely fitting everything.
        let budget = 32 * 1024 * 1024
        let atlas = GlyphAtlas(rasterizer: raster, maxBytes: budget)

        var keys: [GlyphKey] = []
        keys.reserveCapacity(20_000)
        for index in 0..<20_000 {
            keys.append(
                GlyphKey(
                    font: index % 3 == 0 ? "Menlo" : "SFMono-Regular",
                    glyph: CGGlyph(index),
                    scale: index % 2 == 0 ? 1000 : 2000,
                    style: FontStyle.allCases[index % FontStyle.allCases.count]
                )
            )
        }

        var missing = 0
        var wrong = 0
        var outside = 0
        var observedFormats: Set<AtlasFormat> = []

        for key in keys {
            guard let snapshot = atlas.glyph(for: key) else {
                missing += 1
                continue
            }
            observedFormats.insert(snapshot.entry.format)
            let expected = raster.expected(for: key)
            if snapshot.entry.width != expected.width
                || snapshot.entry.height != expected.height
                || snapshot.entry.format != expected.format
                || snapshot.pixels != expected.pixels {
                wrong += 1
            }
            if snapshot.entry.x < 0 || snapshot.entry.y < 0
                || snapshot.entry.x + snapshot.entry.width > snapshot.entry.pageWidth
                || snapshot.entry.y + snapshot.entry.height > snapshot.entry.pageHeight {
                outside += 1
            }
        }

        reporter.check("20,000 distinct glyphs all fit", missing == 0, "missing=\(missing)")
        reporter.check("20,000 distinct glyphs never show the wrong glyph", wrong == 0, "wrong=\(wrong)")
        reporter.check("every stress glyph stays inside its page", outside == 0, "\(outside)")
        reporter.check(
            "stress atlas stays in budget",
            atlas.totalBytes <= budget,
            "\(atlas.totalBytes) > \(budget)"
        )
        reporter.check(
            "stress atlas evicts under pressure",
            atlas.evictionCount > 0,
            "\(atlas.evictionCount)"
        )
        reporter.check(
            "stress atlas uses R8 and BGRA pages",
            observedFormats == Set([.r8, .bgra]),
            "\(observedFormats)"
        )

        var rechecked = 0
        for key in keys {
            guard let snapshot = atlas.glyph(for: key) else { continue }
            if snapshot.pixels == raster.expected(for: key).pixels { rechecked += 1 }
        }
        reporter.check(
            "every stress glyph is correct after the full run",
            rechecked == keys.count,
            "\(rechecked)/\(keys.count)"
        )
    }
}
