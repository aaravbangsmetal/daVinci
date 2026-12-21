import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Metal

/// The faces and weights a family offers, and the measured glyph quality. The histogram check
/// renders the same 12 pt line through the Metal path and through CoreText,
/// then compares how many pixels sit on an edge and how much ink the line
/// uses. The committed PNGs are the evidence; `UPDATE_GOLDENS=1` rewrites
/// them so a reviewer can see the exact frames the numbers came from.
@MainActor
enum GlyphWeightChecks {
    private static let sample = "The quick brown fox 0123456789 {}[]()<>/\\|"
    private static let scale: CGFloat = 2
    private static let size: CGFloat = TerminalFont.defaultSize

    static func run(_ check: (String, Bool, String) -> Void) {
        weightChecks(check)
        histogramChecks(check)
    }

    // MARK: - Weights

    /// Every expectation comes from the faces the font itself publishes: the
    /// system family and Menlo, the app's default, each checked face by face
    /// and weight by weight.
    private static func weightChecks(_ check: (String, Bool, String) -> Void) {
        for family in ["", "Menlo"] {
            familyChecks(family, check)
        }
        check(
            "weight: a family that is not installed draws the system face",
            TerminalFont(family: "No Such Family 7f3a").regularFace?.postScriptName
                == TerminalFont().regularFace?.postScriptName,
            "\(String(describing: TerminalFont(family: "No Such Family 7f3a").regularFace))"
        )
    }

    private static func familyChecks(_ family: String, _ check: (String, Bool, String) -> Void) {
        let label = family.isEmpty ? "system" : family
        let base = TerminalFont(family: family, size: size)
        let faces = base.faces
        func postScript(_ font: CTFont) -> String { CTFontCopyPostScriptName(font) as String }
        check("weight: \(label) publishes fixed-pitch faces", !faces.isEmpty, "\(faces.count)")
        guard !faces.isEmpty else { return }

        let normal = TerminalFontFaces.match(TerminalFontFaces.normalWeight, in: faces.filter { !$0.italic })
        check(
            "weight: \(label) draws its normal face when nothing is set",
            base.regularFace == normal && base.cssWeight == Int(TerminalFontFaces.normalWeight),
            "\(postScript(base.regular)) at \(base.cssWeight)"
        )

        for face in faces {
            let chosen = TerminalFont(family: family, size: size, face: face.postScriptName)
            check(
                "weight: \(label) style \(face.styleName) draws that face",
                chosen.regularFace == face
                    && TerminalFontFaces.describe(chosen.regular).postScriptName == face.postScriptName
                    && chosen.cssWeight == Int(face.weight.rounded()),
                "\(postScript(chosen.regular)) at \(chosen.cssWeight)"
            )
            let byStyleName = TerminalFont(family: family, size: size, face: face.styleName)
            check(
                "weight: \(label) style name \(face.styleName) reads the same face",
                faces.first { $0.styleName == face.styleName } == byStyleName.regularFace,
                "\(String(describing: byStyleName.regularFace))"
            )
        }

        let cell = TerminalMetrics(font: base, displayScale: scale).cellWidth
        for italic in [false, true] {
            let slant = faces.filter { $0.italic == italic }
            guard !slant.isEmpty else { continue }
            for weight in TerminalFontFaces.weights(in: faces, italic: italic) {
                let slantBase = slant.first.map {
                    TerminalFont(family: family, size: size, face: $0.postScriptName)
                } ?? base
                let setting = slantBase.setting(choosing: weight)
                let font = TerminalFont(family: family, size: size, weight: setting.weight, face: setting.face)
                let face = font.regularFace
                let style = italic ? "italic" : "upright"
                check(
                    "weight: \(label) \(style) offers \(weight) and draws at it",
                    face != nil && font.cssWeight == weight && face?.italic == italic,
                    "\(postScript(font.regular)) at \(font.cssWeight)"
                )
                let boldWeight = TerminalFont.cssWeight(of: font.bold)
                let heavier = slant.contains { $0.weight > Double(weight) + 0.5 || $0.weightAxis.map { $0.upperBound > Double(weight) } == true }
                check(
                    "weight: \(label) \(style) \(weight) bolds with a heavier face when the family has one",
                    heavier ? boldWeight > weight : boldWeight >= weight,
                    "bold \(postScript(font.bold)) at \(boldWeight)"
                )
                check(
                    "weight: \(label) \(style) \(weight) keeps the cell",
                    TerminalMetrics(font: font, displayScale: scale).cellWidth == cell,
                    "\(TerminalMetrics(font: font, displayScale: scale).cellWidth) vs \(cell)"
                )
            }
        }
    }

    // MARK: - Histogram

    private static func histogramChecks(_ check: (String, Bool, String) -> Void) {
        for (name, palette) in [
            ("dark", TerminalPalette.reference),
            ("light", TerminalTheme.palette(for: .light)),
        ] {
            histogramCheck(name: name, palette: palette, check: check)
        }
        stemChecks(check)
    }

    private static func makeFrame(
        text: String,
        metrics: TerminalMetrics
    ) -> (TerminalFrame, CGRect) {
        let cells = text.map { TerminalCell(text: String($0)) }
        let frame = TerminalFrame(
            columns: cells.count,
            rows: 1,
            screenRows: [TerminalRow(cells: cells)],
            cursor: nil,
            defaultForeground: .defaultForeground,
            defaultBackground: .defaultBackground,
            images: []
        )
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(cells.count) * metrics.cellWidth,
            height: metrics.cellHeight
        )
        return (frame, bounds)
    }

    private static func makeMetal(
        font: TerminalFont,
        palette: TerminalPalette,
        sharing existing: MetalTerminalRenderer? = nil
    ) -> MetalTerminalRenderer? {
        let postScript = CTFontCopyPostScriptName(font.regular) as String
        let reference = CoreTextTerminalRenderer(
            font: font,
            palette: palette,
            displayScale: scale
        )
        let catalog = FontCatalog(primaryFamily: postScript, size: size)
        let atlas = GlyphAtlas(rasterizer: CoreTextGlyphRasterizer(catalog: catalog))
        if let existing {
            return MetalTerminalRenderer(
                device: existing.device,
                commandQueue: existing.commandQueue,
                pipeline: existing.pipeline,
                reference: reference,
                catalog: catalog,
                atlas: atlas,
                pixelScale: scale
            )
        }
        return MetalTerminalRenderer(
            reference: reference,
            catalog: catalog,
            atlas: atlas,
            pixelScale: scale
        )
    }

    private static func render(
        _ metal: MetalTerminalRenderer,
        font: TerminalFont,
        frame: TerminalFrame,
        bounds: CGRect
    ) -> MetalBitmap? {
        metal.planner.reference.setFont(font)
        metal.planner.invalidate()
        return metal.render(frame, in: bounds, pixelScale: scale)
    }

    private static func histogramCheck(
        name: String,
        palette: TerminalPalette,
        check: (String, Bool, String) -> Void
    ) {
        let systemFont = TerminalFont()
        let systemMetrics = TerminalMetrics(font: systemFont, displayScale: scale)
        let (systemFrame, systemBounds) = makeFrame(text: sample, metrics: systemMetrics)
        guard let metal = makeMetal(font: systemFont, palette: palette) else {
            check(
                "glyph weight: offscreen Metal render",
                true,
                "skipped: MTLCreateSystemDefaultDevice returned nil"
            )
            return
        }
        let neutralSystem = TerminalFont(thicknessPercent: TerminalFontThickness.neutralPercent)
        guard let actual = render(
            metal,
            font: neutralSystem,
            frame: systemFrame,
            bounds: systemBounds
        ) else {
            check("glyph weight: offscreen Metal render", false, "render returned nil")
            return
        }
        guard let expected = nativeRender(
            text: sample,
            font: neutralSystem.regular,
            palette: palette,
            bounds: systemBounds
        ) else {
            check("glyph weight: native CoreText render", false, "context or line failed")
            return
        }

        let actualCoverage = coverage(of: actual, palette: palette)
        let expectedCoverage = coverage(of: expected, palette: palette)
        let actualStats = histogram(actualCoverage)
        let expectedStats = histogram(expectedCoverage)
        let goldens = goldenDirectory()

        if ProcessInfo.processInfo.environment["UPDATE_GOLDENS"] == "1" {
            guard let directory = goldens else {
                check("glyph weight: goldens directory exists", false, goldensDetail)
                return
            }
            let metalURL = directory.appendingPathComponent("glyph-weight-metal-\(name)-2x.png")
            let nativeURL = directory.appendingPathComponent("glyph-weight-native-\(name)-2x.png")
            let wrote = writePNG(actual, to: metalURL)
                && writePNG(expected, to: nativeURL)
                && writeGoldenHost(in: directory)
            check("glyph weight: \(name) goldens written", wrote, "\(metalURL.lastPathComponent)")
        }

        if let directory = goldens {
            let metalGolden = loadBitmap(
                directory.appendingPathComponent("glyph-weight-metal-\(name)-2x.png")
            )
            let nativeGolden = loadBitmap(
                directory.appendingPathComponent("glyph-weight-native-\(name)-2x.png")
            )
            check(
                "glyph weight: \(name) committed goldens decode",
                metalGolden != nil && nativeGolden != nil,
                "run the suite with UPDATE_GOLDENS=1"
            )
            if let metalGolden, let nativeGolden {
                let nativeStats = histogram(coverage(of: nativeGolden, palette: palette))
                let metalMatches = metalGolden.pixels == actual.pixels
                let nativeMatches = nativeGolden.pixels == expected.pixels
                    || within(nativeStats, expectedStats)
                if !(metalMatches && nativeMatches), let reason = goldenHostSkip(in: directory) {
                    print("skip: glyph weight: \(name) committed goldens: \(reason)")
                } else {
                    check(
                        "glyph weight: \(name) thickness 100 equals today's golden exactly",
                        metalMatches,
                        "metal pixels differ from glyph-weight-metal-\(name)-2x.png"
                    )
                    check(
                        "glyph weight: \(name) committed native golden matches",
                        nativeMatches,
                        "native \(nativeStats) \(expectedStats)"
                    )
                }
            }
        }

        let edgeDelta = relativeDelta(Double(actualStats.edge), Double(expectedStats.edge))
        let inkDelta = relativeDelta(actualStats.ink, expectedStats.ink)
        check(
            "glyph weight: \(name) 100 edge pixels are within 10% of native",
            edgeDelta <= 0.10,
            String(format: "metal %d native %d delta %.3f", actualStats.edge, expectedStats.edge, edgeDelta)
        )
        check(
            "glyph weight: \(name) 100 total ink is within 5% of native",
            inkDelta <= 0.05,
            String(format: "metal %.1f native %.1f delta %.3f", actualStats.ink, expectedStats.ink, inkDelta)
        )
        print(
            String(
                format: "glyph weight \(name) at 100: edges metal=%d native=%d (%.3f), ink metal=%.1f native=%.1f (%.3f)",
                actualStats.edge,
                expectedStats.edge,
                edgeDelta,
                actualStats.ink,
                expectedStats.ink,
                inkDelta
            )
        )

        menloInkChecks(
            name: name,
            palette: palette,
            sharing: metal,
            goldens: goldens,
            check: check
        )
    }

    /// The app's default face is Menlo Regular 12 pt. Measure how thickness
    /// changes its ink on the same sample line and keep the default within
    /// the one-to-two-weight-steps-lighter band.
    private static func menloInkChecks(
        name: String,
        palette: TerminalPalette,
        sharing existing: MetalTerminalRenderer,
        goldens: URL?,
        check: (String, Bool, String) -> Void
    ) {
        let base = TerminalFont(family: TerminalFont.defaultFamily, size: size)
        let metrics = TerminalMetrics(font: base, displayScale: scale)
        let (frame, bounds) = makeFrame(text: sample, metrics: metrics)
        guard let metal = makeMetal(font: base, palette: palette, sharing: existing) else {
            check("glyph weight: \(name) Menlo Metal render", false, "renderer unavailable")
            return
        }
        func renderAt(_ thickness: CGFloat) -> (font: TerminalFont, bitmap: MetalBitmap)? {
            let font = TerminalFont(
                family: TerminalFont.defaultFamily,
                size: size,
                thicknessPercent: thickness
            )
            guard let bitmap = render(metal, font: font, frame: frame, bounds: bounds) else {
                return nil
            }
            return (font, bitmap)
        }
        let thicknesses: [(String, CGFloat)] = [
            ("60", TerminalFontThickness.minimumPercent),
            ("default", TerminalFontThickness.defaultPercent),
            ("100", TerminalFontThickness.neutralPercent),
            ("140", TerminalFontThickness.maximumPercent),
        ]
        var bitmaps: [String: MetalBitmap] = [:]
        var fonts: [String: TerminalFont] = [:]
        for (label, thickness) in thicknesses {
            guard let rendered = renderAt(thickness) else {
                check("glyph weight: \(name) Menlo \(label) render", false, "render returned nil")
                return
            }
            bitmaps[label] = rendered.bitmap
            fonts[label] = rendered.font
        }
        guard let ink60 = bitmaps["60"].map({ histogram(coverage(of: $0, palette: palette)).ink }),
              let inkDefault = bitmaps["default"].map({ histogram(coverage(of: $0, palette: palette)).ink }),
              let ink100 = bitmaps["100"].map({ histogram(coverage(of: $0, palette: palette)).ink }),
              let ink140 = bitmaps["140"].map({ histogram(coverage(of: $0, palette: palette)).ink })
        else { return }
        let drop = (ink100 - inkDefault) / ink100
        print(
            String(
                format: "glyph weight %@ Menlo 12: ink 60=%.1f default=%.1f (%.1f%% drop) 100=%.1f 140=%.1f",
                name,
                ink60,
                inkDefault,
                drop * 100,
                ink100,
                ink140
            )
        )
        check(
            "glyph weight: \(name) Menlo default drops 12 to 18 percent ink",
            drop >= 0.12 && drop <= 0.18,
            String(format: "%.1f%%", drop * 100)
        )
        check(
            "glyph weight: \(name) Menlo thickness 60 100 140 orders the ink",
            ink60 < ink100 * 0.82 && ink140 > ink100 * 1.18,
            String(format: "60 %.1f, 100 %.1f, 140 %.1f", ink60, ink100, ink140)
        )

        guard let expected100 = nativeRender(
            text: sample,
            font: fonts["100"]?.regular ?? base.regular,
            palette: palette,
            bounds: bounds
        ) else {
            check("glyph weight: \(name) Menlo native render", false, "context or line failed")
            return
        }
        let metal100 = histogram(coverage(of: bitmaps["100"]!, palette: palette))
        let native100 = histogram(coverage(of: expected100, palette: palette))
        check(
            "glyph weight: \(name) Menlo thickness 100 matches native ink within 5%",
            relativeDelta(metal100.ink, native100.ink) <= 0.05,
            String(format: "metal %.1f native %.1f", metal100.ink, native100.ink)
        )

        // The CoreText path is the one a live pane draws through. It must
        // reshape coverage the same way the shader does, not just at the
        // centre line but at the glyph's outline and baseline.
        if let core100 = renderCoreText(
            font: fonts["100"]!,
            palette: palette,
            frame: frame,
            bounds: bounds
        ), let coreDefault = renderCoreText(
            font: fonts["default"]!,
            palette: palette,
            frame: frame,
            bounds: bounds
        ) {
            let coreCoverage100 = coverage(of: core100, palette: palette)
            let coreCoverageDefault = coverage(of: coreDefault, palette: palette)
            let coreInk100 = histogram(coreCoverage100).ink
            let coreInkDefault = histogram(coreCoverageDefault).ink
            let coreDrop = (coreInk100 - coreInkDefault) / coreInk100
            print(
                String(
                    format: "glyph weight %@ Menlo CoreText 12: ink default=%.1f core100=%.1f (%.1f%% drop)",
                    name,
                    coreInkDefault,
                    coreInk100,
                    coreDrop * 100
                )
            )
            check(
                "glyph weight: \(name) CoreText thickness 100 matches Metal within 5%",
                relativeDelta(coreInk100, ink100) <= 0.05,
                String(format: "core %.1f metal %.1f", coreInk100, ink100)
            )
            check(
                "glyph weight: \(name) CoreText default drops 12 to 18 percent ink",
                coreDrop >= 0.12 && coreDrop <= 0.18,
                String(format: "%.1f%%", coreDrop * 100)
            )
            check(
                "glyph weight: \(name) CoreText and Metal default ink agree within 5%",
                relativeDelta(coreInkDefault, inkDefault) <= 0.05,
                String(format: "core %.1f metal %.1f", coreInkDefault, inkDefault)
            )
            let metalCoverageDefault = coverage(of: bitmaps["default"]!, palette: palette)
            var totalDifference = 0.0
            var inkPixels = 0
            for index in coreCoverageDefault.indices {
                let a = coreCoverageDefault[index]
                let b = index < metalCoverageDefault.count ? metalCoverageDefault[index] : 0
                if a > 0.05 || b > 0.05 {
                    totalDifference += abs(a - b)
                    inkPixels += 1
                }
            }
            let meanShapeDifference = inkPixels > 0 ? totalDifference / Double(inkPixels) : 1
            check(
                "glyph weight: \(name) CoreText and Metal default glyph shapes agree",
                meanShapeDifference < 0.08,
                String(format: "mean coverage difference %.3f over %d ink pixels", meanShapeDifference, inkPixels)
            )
        } else {
            check("glyph weight: \(name) CoreText thickness render", false, "render returned nil")
        }

        if ProcessInfo.processInfo.environment["UPDATE_GOLDENS"] == "1", let goldens {
            let defaultURL = goldens.appendingPathComponent(
                "glyph-weight-menlo-default-\(name)-2x.png"
            )
            let neutralURL = goldens.appendingPathComponent(
                "glyph-weight-menlo-100-\(name)-2x.png"
            )
            let wrote = writePNG(bitmaps["default"]!, to: defaultURL)
                && writePNG(bitmaps["100"]!, to: neutralURL)
                && writeGoldenHost(in: goldens)
            check("glyph weight: \(name) Menlo goldens written", wrote, defaultURL.lastPathComponent)
        }
        if let goldens {
            let defaultGolden = loadBitmap(
                goldens.appendingPathComponent("glyph-weight-menlo-default-\(name)-2x.png")
            )
            let neutralGolden = loadBitmap(
                goldens.appendingPathComponent("glyph-weight-menlo-100-\(name)-2x.png")
            )
            check(
                "glyph weight: \(name) Menlo goldens decode",
                defaultGolden != nil && neutralGolden != nil,
                "run the suite with UPDATE_GOLDENS=1"
            )
            if let defaultGolden, let neutralGolden {
                let defaultMatches = defaultGolden.pixels == bitmaps["default"]!.pixels
                let neutralMatches = neutralGolden.pixels == bitmaps["100"]!.pixels
                if !(defaultMatches && neutralMatches), let reason = goldenHostSkip(in: goldens) {
                    print("skip: glyph weight: \(name) Menlo goldens: \(reason)")
                } else {
                    check("glyph weight: \(name) Menlo default golden matches", defaultMatches, "")
                    check(
                        "glyph weight: \(name) Menlo 100 golden matches today's rendering",
                        neutralMatches,
                        ""
                    )
                }
            }
        }
    }

    /// At the default thickness every stem of l, i, | and 1 keeps a solid
    /// core at 2x and a visible minimum at 1x.
    private static func stemChecks(_ check: (String, Bool, String) -> Void) {
        let stems = ["l", "i", "|", "1"]
        guard let base = makeMetal(
            font: TerminalFont(family: TerminalFont.defaultFamily, size: size),
            palette: TerminalPalette.reference
        ) else { return }
        for pixelScale in [CGFloat(2), CGFloat(1)] {
            let font = TerminalFont(
                family: TerminalFont.defaultFamily,
                size: size,
                thicknessPercent: TerminalFontThickness.defaultPercent
            )
            let metrics = TerminalMetrics(font: font, displayScale: pixelScale)
            let reference = CoreTextTerminalRenderer(
                font: font,
                palette: TerminalPalette.reference,
                displayScale: pixelScale
            )
            let catalog = FontCatalog(
                primaryFamily: CTFontCopyPostScriptName(font.regular) as String,
                size: size
            )
            let atlas = GlyphAtlas(rasterizer: CoreTextGlyphRasterizer(catalog: catalog))
            guard let metal = MetalTerminalRenderer(
                device: base.device,
                commandQueue: base.commandQueue,
                pipeline: base.pipeline,
                reference: reference,
                catalog: catalog,
                atlas: atlas,
                pixelScale: pixelScale
            ) else { continue }
            for glyphText in stems {
                let cells = [TerminalCell(text: glyphText)]
                let frame = TerminalFrame(
                    columns: 1,
                    rows: 1,
                    screenRows: [TerminalRow(cells: cells)],
                    cursor: nil,
                    defaultForeground: .defaultForeground,
                    defaultBackground: .defaultBackground,
                    images: []
                )
                let bounds = CGRect(
                    x: 0,
                    y: 0,
                    width: metrics.cellWidth,
                    height: metrics.cellHeight
                )
                guard let bitmap = metal.render(frame, in: bounds, pixelScale: pixelScale) else {
                    check("glyph weight: \(glyphText) stem at \(Int(pixelScale))x renders", false, "")
                    continue
                }
                let width = bitmap.width
                let height = bitmap.height
                let values = coverage(of: bitmap, palette: .reference)
                var rowsWithInk: [Int] = []
                for y in 0..<height {
                    let row = Array(values[(y * width)..<((y + 1) * width)])
                    if (row.max() ?? 0) > 0.25 { rowsWithInk.append(y) }
                }
                guard rowsWithInk.count >= 3 else {
                    check("glyph weight: \(glyphText) stem at \(Int(pixelScale))x has ink", false, "")
                    continue
                }
                // Use the middle half of the rows so the dot of i and the
                // flags of 1 do not decide the stem.
                let lower = rowsWithInk[rowsWithInk.count / 4]
                let upper = rowsWithInk[(rowsWithInk.count * 3) / 4]
                var minimumPeak = 1.0
                var minimumSolid = Int.max
                for y in lower...upper {
                    let row = Array(values[(y * width)..<((y + 1) * width)])
                    let peak = row.max() ?? 0
                    minimumPeak = min(minimumPeak, peak)
                    let solid = row.filter { $0 >= 0.9 }.count
                    minimumSolid = min(minimumSolid, solid)
                }
                if pixelScale >= 2 {
                    check(
                        "glyph weight: \(glyphText) stem keeps one solid device pixel at 2x",
                        minimumSolid >= 1 && minimumPeak >= 0.95,
                        String(format: "solid %d peak %.3f", minimumSolid, minimumPeak)
                    )
                } else {
                    check(
                        "glyph weight: \(glyphText) stem stays visible at 1x",
                        minimumPeak >= 0.35,
                        String(format: "peak %.3f", minimumPeak)
                    )
                }
            }
        }
    }

    private struct Histogram {
        var edge: Int
        var ink: Double
    }

    private static func histogram(_ coverage: [Double]) -> Histogram {
        var edge = 0
        var ink = 0.0
        for value in coverage {
            if value > 0.15 && value < 0.85 { edge += 1 }
            ink += value
        }
        return Histogram(edge: edge, ink: ink)
    }

    private static func coverage(of bitmap: MetalBitmap, palette: TerminalPalette) -> [Double] {
        // BGRA from the Metal target. The green channel carries coverage with
        // monochrome text and the same background the native render fills.
        let background = Double(palette.background.green)
        let foreground = Double(palette.foreground.green)
        let span = foreground - background
        var values = [Double](repeating: 0, count: bitmap.width * bitmap.height)
        guard abs(span) > 0.001 else { return values }
        for pixel in values.indices {
            let green = Double(bitmap.pixels[pixel * 4 + 1]) / 255
            values[pixel] = min(1, max(0, (green - background) / span))
        }
        return values
    }

    private static func relativeDelta(_ actual: Double, _ expected: Double) -> Double {
        guard expected != 0 else { return actual == 0 ? 0 : .infinity }
        return abs(actual - expected) / expected
    }

    private static func within(_ first: Histogram, _ second: Histogram) -> Bool {
        relativeDelta(Double(first.edge), Double(second.edge)) <= 0.10
            && relativeDelta(first.ink, second.ink) <= 0.05
    }

    private static func renderCoreText(
        font: TerminalFont,
        palette: TerminalPalette,
        frame: TerminalFrame,
        bounds: CGRect
    ) -> MetalBitmap? {
        let renderer = CoreTextTerminalRenderer(
            font: font,
            palette: palette,
            displayScale: scale
        )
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
            context.setAllowsFontSubpixelPositioning(false)
            context.setAllowsFontSubpixelQuantization(false)
            context.scaleBy(x: scale, y: scale)
            renderer.draw(frame, in: context, bounds: bounds)
            return true
        }
        guard created else { return nil }
        return MetalBitmap(width: width, height: height, pixels: pixels)
    }

    // MARK: - Native CoreText

    private static func nativeRender(
        text: String,
        font: CTFont,
        palette: TerminalPalette,
        bounds: CGRect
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
            context.setFillColor(palette.background.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setShouldAntialias(true)
            context.setShouldSmoothFonts(false)
            context.setAllowsFontSubpixelPositioning(false)
            context.setAllowsFontSubpixelQuantization(false)
            context.scaleBy(x: scale, y: scale)
            let attributes: [NSAttributedString.Key: Any] = [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: palette.foreground.cgColor,
            ]
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: attributes)
            )
            context.setFillColor(palette.foreground.cgColor)
            context.textPosition = CGPoint(x: 0, y: TerminalMetrics(font: TerminalFont(size: size), displayScale: scale).baselineY(0, in: bounds))
            CTLineDraw(line, context)
            return true
        }
        guard created else { return nil }
        return MetalBitmap(width: width, height: height, pixels: pixels)
    }

    // MARK: - Goldens

    private static var goldensDetail: String {
        "missing the Renderer/Goldens directory beside the tests"
    }

    // MARK: - Golden host

    /// What produced the committed glyph-weight PNGs. Exact pixels follow the
    /// macOS rasterizer and the installed font files, so an exact mismatch is
    /// only a failure on a host that matches this record.
    private struct GoldenHost: Codable, Equatable {
        var macOS: String
        var systemFont: String
        var menlo: String
    }

    private static let goldenHostFileName = "glyph-weight-host.json"

    private static func fontDescription(_ font: CTFont) -> String {
        let version = CTFontCopyName(font, kCTFontVersionNameKey) as String? ?? "unknown"
        return "\(CTFontCopyPostScriptName(font) as String) \(version)"
    }

    private static func currentGoldenHost() -> GoldenHost {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return GoldenHost(
            macOS: "\(os.majorVersion).\(os.minorVersion)",
            systemFont: fontDescription(
                TerminalFont(thicknessPercent: TerminalFontThickness.neutralPercent).regular
            ),
            menlo: fontDescription(TerminalFont(family: "Menlo", size: size).regular)
        )
    }

    private static func recordedGoldenHost(in directory: URL) -> GoldenHost? {
        let url = directory.appendingPathComponent(goldenHostFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GoldenHost.self, from: data)
    }

    private static func writeGoldenHost(in directory: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(currentGoldenHost()) else { return false }
        return (try? data.write(to: directory.appendingPathComponent(goldenHostFileName))) != nil
    }

    /// The reason to skip an exact golden mismatch, or nil when the mismatch
    /// is a real failure: no record, or the host matches the record.
    private static func goldenHostSkip(in directory: URL) -> String? {
        let host = currentGoldenHost()
        guard let recorded = recordedGoldenHost(in: directory), recorded != host else { return nil }
        return "goldens recorded on macOS \(recorded.macOS) (\(recorded.systemFont), \(recorded.menlo)), "
            + "host is macOS \(host.macOS) (\(host.systemFont), \(host.menlo)); "
            + "run UPDATE_GOLDENS=1 on a matching host"
    }

    private static func goldenDirectory() -> URL? {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let directory = tests.deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Renderer/Goldens", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        return directory
    }

    private static func writePNG(_ bitmap: MetalBitmap, to url: URL) -> Bool {
        guard let provider = CGDataProvider(data: Data(bitmap.pixels) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                  width: bitmap.width,
                  height: bitmap.height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bitmap.bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(
                      rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                          | CGBitmapInfo.byteOrder32Little.rawValue
                  ),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ),
              let data = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        else {
            return false
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        do {
            try (data as Data).write(to: url)
            return true
        } catch {
            return false
        }
    }

    private static func loadBitmap(_ url: URL) -> MetalBitmap? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        return MetalBitmap(width: image.width, height: image.height, pixels: pixels)
    }
}
