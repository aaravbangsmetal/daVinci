import CoreGraphics
import CoreText
import Foundation

final class Reporter {
    var failures = 0
    var checks = 0

    func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        checks += 1
        if condition {
            print("ok: \(name)")
        } else {
            let extra = detail()
            print("FAIL: \(name)\(extra.isEmpty ? "" : " — \(extra)")")
            failures += 1
        }
    }
}

private struct GoldenFile: Codable {
    let scale: Int
    let metrics: MetricsGolden
    let samples: [SampleGolden]
}

private struct MetricsGolden: Codable {
    let cellWidth: Int
    let cellHeight: Int
    let ascent: Double
    let descent: Double
    let leading: Double

    enum CodingKeys: String, CodingKey {
        case cellWidth = "cell_width"
        case cellHeight = "cell_height"
        case ascent, descent, leading
    }
}

private struct SampleGolden: Codable {
    let category: String
    let text: String
    let characters: [CharacterGolden]
    let runs: [RunGolden]
    let procedural: [String]
}

private struct CharacterGolden: Codable {
    let cluster: String
    let scalars: [String]
    let font: String
    let source: String
    let syntheticBold: Bool
    let syntheticItalic: Bool
    let procedural: String?
    let lastResort: Bool

    enum CodingKeys: String, CodingKey {
        case cluster, scalars, font, source
        case syntheticBold = "synthetic_bold"
        case syntheticItalic = "synthetic_italic"
        case procedural
        case lastResort = "last_resort"
    }
}

private struct RunGolden: Codable {
    let text: String
    let font: String
    let source: String
    let glyphs: [String]
    let advance: Double
}

@main
struct RendererTestsMain {
    static func main() {
        let reporter = Reporter()
        let catalog = FontCatalog(
            primaryFamily: "Menlo",
            size: 13,
            userFallbackFamilies: [],
            maxFallbackCache: 512
        )

        runMetricsTests(catalog: catalog, reporter: reporter)
        runGoldenTests(catalog: catalog, reporter: reporter)
        runFallbackTests(reporter: reporter)
        runShapingTests(catalog: catalog, reporter: reporter)
        runProceduralTests(catalog: catalog, reporter: reporter)
        runDrawingSmokeTest(catalog: catalog, reporter: reporter)
        AtlasTests.run(catalog: catalog, reporter: reporter)

        if reporter.failures == 0 {
            print("all \(reporter.checks) renderer tests passed")
            exit(0)
        }
        print("\(reporter.failures) of \(reporter.checks) renderer test(s) failed")
        exit(1)
    }

    // MARK: - Metrics

    private static func runMetricsTests(catalog: FontCatalog, reporter: Reporter) {
        let one = catalog.metrics(scale: 1)
        let two = catalog.metrics(scale: 2)
        reporter.check("1x cell width is a positive integer", one.cellWidth > 0)
        reporter.check("1x cell height is a positive integer", one.cellHeight > 0)
        reporter.check("2x cell width is a positive integer", two.cellWidth > 0)
        reporter.check("2x cell height is a positive integer", two.cellHeight > 0)
        reporter.check(
            "2x width is exactly twice the integer 1x width",
            two.cellWidth == one.cellWidth * 2,
            "1x=\(one.cellWidth) 2x=\(two.cellWidth)"
        )
        reporter.check(
            "2x height is exactly twice the integer 1x height",
            two.cellHeight == one.cellHeight * 2,
            "1x=\(one.cellHeight) 2x=\(two.cellHeight)"
        )
        reporter.check(
            "row baseline stays inside the cell",
            one.baselineY(0, in: CGRect(x: 0, y: 0, width: 100, height: 100)) < 100
        )
    }

    // MARK: - Goldens

    private static let samples: [(String, String)] = [
        ("cjk", "日本語"),
        ("emoji-zwj", "👨‍👩‍👧‍👦"),
        ("combining", "e\u{0301}a\u{0323}\u{0301}"),
        ("arabic", "مرحبا"),
        ("nerd-font", "\u{E0A0}\u{E0B0}\u{E0B2}\u{E0B4}\u{E0B8}\u{E0B9}\u{E0BA}\u{E0BB}"),
        ("box-art", "┌─┬─╮╔═╬═╗╭─╯ ╰╱╲╳"),
        ("blocks-braille", "█▀▄░▒▓⠁⠿⣿"),
    ]

    private static func runGoldenTests(catalog: FontCatalog, reporter: Reporter) {
        let directory = goldenDirectory()
        for scale in [1, 2] {
            let golden = buildGolden(catalog: catalog, scale: scale)
            let data: Data
            do {
                data = try encode(golden)
            } catch {
                reporter.check("golden \(scale)x encodes", false, "\(error)")
                continue
            }
            let url = directory.appendingPathComponent("fonts-\(scale)x.json")
            if ProcessInfo.processInfo.environment["UPDATE_GOLDENS"] == "1" {
                do {
                    try data.write(to: url)
                    reporter.check("golden \(scale)x updated", true)
                } catch {
                    reporter.check("golden \(scale)x updated", false, "\(error)")
                }
                continue
            }
            do {
                let expected = try Data(contentsOf: url)
                reporter.check(
                    "golden \(scale)x matches \(url.lastPathComponent)",
                    expected == data,
                    "run with UPDATE_GOLDENS=1 only after reviewing the diff"
                )
            } catch {
                reporter.check("golden \(scale)x is readable", false, "\(url.path): \(error)")
            }
        }
    }

    private static func buildGolden(catalog: FontCatalog, scale: Int) -> GoldenFile {
        let metrics = catalog.metrics(scale: CGFloat(scale))
        var sampleGoldens: [SampleGolden] = []
        for (category, text) in samples {
            var characters: [CharacterGolden] = []
            var procedural: [String] = []
            for character in text {
                let cluster = String(character)
                let face = catalog.resolve(cluster)
                let scalars = character.unicodeScalars.map {
                    String(format: "U+%04X", $0.value)
                }
                let glyph = character.unicodeScalars.count == 1
                    ? character.unicodeScalars.first.flatMap(ProceduralGlyph.forScalar)
                    : nil
                if let glyph {
                    let geometry = ProceduralGeometry.primitives(for: glyph, metrics: metrics)
                    let description = geometry.map(\.goldenDescription).joined(separator: "; ")
                    let scalar = character.unicodeScalars.first?.value ?? 0
                    procedural.append(
                        String(format: "U+%04X", scalar) + "|" + glyph.category + "|" + description
                    )
                }
                characters.append(
                    CharacterGolden(
                        cluster: cluster,
                        scalars: scalars,
                        font: face.postScriptName,
                        source: face.source.rawValue,
                        syntheticBold: face.syntheticBold,
                        syntheticItalic: face.syntheticItalic,
                        procedural: glyph?.category,
                        lastResort: face.isLastResort
                    )
                )
            }
            let shaped = catalog.shape(text)
            let runs = shaped.runs.map { run in
                RunGolden(
                    text: run.text,
                    font: run.postScriptName,
                    source: run.source.rawValue,
                    glyphs: run.glyphs.map(\.name),
                    advance: round3(Double(run.advanceWidth))
                )
            }
            sampleGoldens.append(
                SampleGolden(
                    category: category,
                    text: text,
                    characters: characters,
                    runs: runs,
                    procedural: procedural
                )
            )
        }

        return GoldenFile(
            scale: scale,
            metrics: MetricsGolden(
                cellWidth: metrics.cellWidth,
                cellHeight: metrics.cellHeight,
                ascent: round3(Double(metrics.ascent)),
                descent: round3(Double(metrics.descent)),
                leading: round3(Double(metrics.leading))
            ),
            samples: sampleGoldens
        )
    }

    private static func encode(_ golden: GoldenFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(golden)
    }

    private static func goldenDirectory() -> URL {
        if CommandLine.arguments.count > 1 {
            return URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Goldens", isDirectory: true)
    }

    // MARK: - Fallback

    private static func runFallbackTests(reporter: Reporter) {
        let primary = FontCatalog(primaryFamily: "Menlo", size: 13, maxFallbackCache: 2)
        let regular = primary.resolve("A")
        reporter.check("primary face is the requested family", regular.source == .primary)
        reporter.check(
            "regular face is not synthetic",
            !regular.syntheticBold && !regular.syntheticItalic
        )

        let bold = primary.resolve("A", style: .bold)
        reporter.check("real bold face wins over synthesis", !bold.syntheticBold)
        reporter.check("bold face is a different face", bold.postScriptName != regular.postScriptName)

        let italic = primary.resolve("A", style: .italic)
        reporter.check("real italic face wins over synthesis", !italic.syntheticItalic)

        let synthetic = FontCatalog(primaryFamily: "Apple Braille", size: 13, maxFallbackCache: 4)
        let syntheticBold = synthetic.resolve("⠁", style: .boldItalic)
        reporter.check(
            "missing bold and italic are synthesised last",
            syntheticBold.syntheticBold && syntheticBold.syntheticItalic,
            "\(syntheticBold.postScriptName)"
        )

        let user = FontCatalog(
            primaryFamily: "Menlo",
            size: 13,
            userFallbackFamilies: ["Hiragino Sans"],
            maxFallbackCache: 8
        )
        let cjk = user.resolve("中")
        reporter.check(
            "user fallback list is consulted before the system cascade",
            cjk.source == .userFallback,
            "\(cjk.source.rawValue) \(cjk.postScriptName)"
        )
        reporter.check("user fallback covers CJK", !cjk.isLastResort)

        let mixed = user.resolve("中", style: .boldItalic)
        reporter.check(
            "a real bold face can pair with a synthetic italic",
            !mixed.syntheticBold && mixed.syntheticItalic,
            "bold=\(mixed.syntheticBold) italic=\(mixed.syntheticItalic)"
        )

        let missing = FontCatalog(
            primaryFamily: "Menlo",
            size: 13,
            userFallbackFamilies: ["Definitely Missing Family"],
            maxFallbackCache: 8
        )
        let system = missing.resolve("中")
        reporter.check(
            "invalid user fallback is skipped",
            system.source == .systemFallback,
            "\(system.source.rawValue) \(system.postScriptName)"
        )

        let emoji = primary.resolve("👨‍👩‍👧‍👦")
        reporter.check("emoji presentation selects the emoji face", emoji.source == .emoji)
        reporter.check("emoji face is a colour font", emoji.isColorGlyph)
        reporter.check("emoji face is not LastResort", !emoji.isLastResort)

        let lastResort = primary.resolve("\u{F0001}")
        reporter.check("uncovered private-use character reports LastResort", lastResort.isLastResort)
        reporter.check("LastResort source is explicit", lastResort.source == .lastResort)

        let cache = FontCatalog(primaryFamily: "Menlo", size: 13, maxFallbackCache: 3)
        _ = cache.resolve("A")
        let coldCount = cache.resolutionCount
        _ = cache.resolve("A")
        reporter.check("cache hit does not resolve the face again", cache.resolutionCount == coldCount)
        reporter.check("cache hit counter advances", cache.cacheHitCount > 0)
        _ = cache.resolve("B")
        _ = cache.resolve("C")
        _ = cache.resolve("D")
        reporter.check(
            "fallback cache is bounded",
            cache.cachedFaceCount <= 3,
            "\(cache.cachedFaceCount)"
        )

        let clamped = FontCatalog(primaryFamily: "Menlo", size: 13, maxFallbackCache: 0)
        reporter.check("cache bound is clamped to at least one", clamped.maxFallbackCacheEntries == 1)

        let emptyFamily = FontCatalog(primaryFamily: "", size: 13, maxFallbackCache: 2)
        reporter.check(
            "empty primary family falls back to a system face",
            !emptyFamily.resolve("A").isLastResort
        )

        let regularAgain = primary.resolve("A")
        reporter.check(
            "style is part of the cache key",
            regularAgain.postScriptName == regular.postScriptName
        )
    }

    // MARK: - Shaping

    private static func runShapingTests(catalog: FontCatalog, reporter: Reporter) {
        let cjk = catalog.shape("日本語")
        reporter.check("CJK shapes as one run", cjk.runs.count == 1)
        reporter.check(
            "CJK run is not LastResort",
            cjk.runs.allSatisfy { $0.postScriptName != "LastResort" }
        )

        let emoji = catalog.shape("👨‍👩‍👧‍👦")
        reporter.check("emoji ZWJ shapes as one run", emoji.runs.count == 1)
        reporter.check(
            "emoji ZWJ has glyphs",
            emoji.runs.first?.glyphs.isEmpty == false
        )

        let combining = catalog.shape("e\u{0301}")
        reporter.check("combining cluster shapes as one run", combining.runs.count == 1)
        reporter.check(
            "combining cluster keeps its glyphs",
            combining.runs.first?.glyphs.count ?? 0 >= 1
        )

        let arabic = catalog.shape("مرحبا")
        reporter.check("Arabic shapes as one run", arabic.runs.count == 1)
        let isolated = catalog.shape("م")
        let joinedName = arabic.runs.first?.glyphs.first?.name
        let isolatedName = isolated.runs.first?.glyphs.first?.name
        reporter.check(
            "Arabic uses contextual glyph forms",
            joinedName != isolatedName,
            "joined=\(joinedName ?? "nil") isolated=\(isolatedName ?? "nil")"
        )
        reporter.check(
            "Arabic run has no missing glyphs",
            arabic.runs.first?.glyphs.allSatisfy { $0.glyph != 0 } == true
        )
    }

    // MARK: - Procedural glyphs

    private static func runProceduralTests(catalog: FontCatalog, reporter: Reporter) {
        let one = catalog.metrics(scale: 1)
        let two = catalog.metrics(scale: 2)

        reporter.check(
            "box drawing covers the full block",
            (0x2500...0x257F).allSatisfy {
                ProceduralGlyph.forScalar(Unicode.Scalar($0)!) != nil
            }
        )
        reporter.check(
            "block elements cover the full block",
            (0x2580...0x259F).allSatisfy {
                ProceduralGlyph.forScalar(Unicode.Scalar($0)!) != nil
            }
        )
        reporter.check(
            "braille covers the full block",
            (0x2800...0x28FF).allSatisfy {
                ProceduralGlyph.forScalar(Unicode.Scalar($0)!) != nil
            }
        )
        reporter.check(
            "common Powerline separators are procedural",
            (0xE0B0...0xE0BB).allSatisfy {
                ProceduralGlyph.forScalar(Unicode.Scalar($0)!) != nil
            }
        )
        reporter.check(
            "ordinary text is not procedural",
            ProceduralGlyph.forScalar(Unicode.Scalar("A")) == nil
        )

        let full = ProceduralGlyph.forScalar(Unicode.Scalar(0x2588)!)!
        let fullPrimitives = ProceduralGeometry.primitives(for: full, metrics: one)
        reporter.check(
            "full block fills the cell",
            fullPrimitives == [
                .fillRect(
                    ProceduralRect(
                        x: 0,
                        y: 0,
                        width: Double(one.cellWidth),
                        height: Double(one.cellHeight)
                    ),
                    opacity: 1
                )
            ]
        )

        let blank = ProceduralGlyph.forScalar(Unicode.Scalar(0x2800)!)!
        reporter.check(
            "blank braille draws nothing",
            ProceduralGeometry.primitives(for: blank, metrics: one).isEmpty
        )

        let braille = ProceduralGlyph.forScalar(Unicode.Scalar(0x28FF)!)!
        let brailleDots = ProceduralGeometry.primitives(for: braille, metrics: one)
        reporter.check("full braille draws eight dots", brailleDots.count == 8)

        let corner = ProceduralGlyph.forScalar(Unicode.Scalar(0x250C)!)!
        let cornerPrimitives = ProceduralGeometry.primitives(for: corner, metrics: one)
        reporter.check("box corner draws two edges", cornerPrimitives.count == 2)
        reporter.check(
            "box corner reaches the right and bottom edges",
            containsPoint(cornerPrimitives, x: Double(one.cellWidth), y: Double(one.cellHeight) / 2)
                && containsPoint(cornerPrimitives, x: Double(one.cellWidth) / 2, y: Double(one.cellHeight))
        )

        let cross = ProceduralGlyph.forScalar(Unicode.Scalar(0x253C)!)!
        let crossPrimitives = ProceduralGeometry.primitives(for: cross, metrics: one)
        reporter.check(
            "box cross reaches all four edges",
            containsPoint(crossPrimitives, x: 0, y: Double(one.cellHeight) / 2)
                && containsPoint(crossPrimitives, x: Double(one.cellWidth), y: Double(one.cellHeight) / 2)
                && containsPoint(crossPrimitives, x: Double(one.cellWidth) / 2, y: 0)
                && containsPoint(crossPrimitives, x: Double(one.cellWidth) / 2, y: Double(one.cellHeight))
        )

        let heavyCorner = ProceduralGlyph.forScalar(Unicode.Scalar(0x250F)!)!
        let heavyPrimitives = ProceduralGeometry.primitives(for: heavyCorner, metrics: one)
        reporter.check(
            "heavy corner uses a wider stroke",
            strokeWidths(heavyPrimitives).allSatisfy { $0 >= 2 }
        )

        let doubleHorizontal = ProceduralGlyph.forScalar(Unicode.Scalar(0x2550)!)!
        let doublePrimitives = ProceduralGeometry.primitives(for: doubleHorizontal, metrics: one)
        reporter.check(
            "double horizontal draws two parallel rules",
            doublePrimitives.count == 4,
            "\(doublePrimitives.count)"
        )

        let powerline = ProceduralGlyph.forScalar(Unicode.Scalar(0xE0B0)!)!
        reporter.check(
            "Powerline separator is a filled triangle",
            ProceduralGeometry.primitives(for: powerline, metrics: one).count == 1
        )

        let twoTimes = ProceduralGeometry.primitives(for: corner, metrics: two)
        reporter.check(
            "2x procedural geometry scales with the cell",
            containsPoint(twoTimes, x: Double(two.cellWidth), y: Double(two.cellHeight) / 2)
        )

        reporter.check(
            "every box glyph produces geometry",
            (0x2500...0x257F).allSatisfy {
                let glyph = ProceduralGlyph.forScalar(Unicode.Scalar($0)!)!
                return !ProceduralGeometry.primitives(for: glyph, metrics: one).isEmpty
            }
        )
        reporter.check(
            "every block glyph produces geometry",
            (0x2580...0x259F).allSatisfy {
                let glyph = ProceduralGlyph.forScalar(Unicode.Scalar($0)!)!
                return !ProceduralGeometry.primitives(for: glyph, metrics: one).isEmpty
            }
        )
    }

    private static func containsPoint(
        _ primitives: [ShapePrimitive],
        x: Double,
        y: Double
    ) -> Bool {
        let epsilon = 0.01
        for primitive in primitives {
            if case let .strokePolyline(points, _) = primitive {
                for point in points where abs(point.x - x) < epsilon && abs(point.y - y) < epsilon {
                    return true
                }
            }
        }
        return false
    }

    private static func strokeWidths(_ primitives: [ShapePrimitive]) -> [Double] {
        primitives.compactMap {
            if case let .strokePolyline(_, width) = $0 { return width }
            return nil
        }
    }

    // MARK: - Drawing

    private static func runDrawingSmokeTest(catalog: FontCatalog, reporter: Reporter) {
        let metrics = catalog.metrics(scale: 2)
        let width = 320
        let height = 80
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            reporter.check("offscreen bitmap context exists", false)
            return
        }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let color = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let text = "┌─┐│█⠿"
        for (index, character) in text.enumerated() {
            guard let scalar = character.unicodeScalars.first,
                  let glyph = ProceduralGlyph.forScalar(scalar)
            else { continue }
            let rect = metrics.cellRect(column: index, row: 0, in: CGRect(x: 0, y: 0, width: width, height: height))
            ProceduralDrawing.draw(glyph, in: context, cell: rect, color: color, metrics: metrics)
        }
        guard let image = context.makeImage(),
              let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data)
        else {
            reporter.check("offscreen image is readable", false)
            return
        }
        let length = CFDataGetLength(data)
        var lit = 0
        var index = 0
        while index + 3 < length {
            if bytes[index] > 0 || bytes[index + 1] > 0 || bytes[index + 2] > 0 {
                lit += 1
            }
            index += 4
        }
        reporter.check("procedural drawing writes pixels", lit > 100, "\(lit)")
    }

    private static func round3(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }
}
