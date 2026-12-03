import AppKit
import CoreGraphics
import Foundation

@MainActor
private final class Reporter {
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

private struct Fixture: Decodable {
    let name: String
    let frame: TerminalFrame
    let expect: Expectation
}

private struct Expectation: Decodable {
    let textRows: [String]
    let firstSourceRow: Int
    let runs: [ExpectedRun]
    let backgrounds: [ExpectedBackground]
    let cursor: ExpectedCursor?

    private enum CodingKeys: String, CodingKey {
        case textRows = "text_rows"
        case firstSourceRow = "first_source_row"
        case runs, backgrounds, cursor
    }
}

private struct ExpectedRun: Decodable {
    let row: Int
    let column: Int
    let text: String
    let attributes: CellAttributes
    let font: FontRole
    let cellWidth: Int?
    let foreground: TerminalColor?

    private enum CodingKeys: String, CodingKey {
        case row, column, text, attributes, font
        case cellWidth = "cell_width"
        case foreground
    }
}

private struct ExpectedBackground: Decodable {
    let row: Int
    let column: Int
    let width: Int
    let color: TerminalColor
}

private struct ExpectedCursor: Decodable {
    let row: Int
    let column: Int
    let shape: CursorShape
    let stroked: Bool
    let placement: TerminalCursorPlan.Placement
}

@main
struct TerminalViewTestsMain {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        let reporter = Reporter()
        let renderer = CoreTextTerminalRenderer(
            font: TerminalFont(family: "Menlo", size: 13),
            palette: .reference
        )

        reporter.check("cell width is measured", renderer.metrics.cellWidth > 0)
        reporter.check("cell height is measured", renderer.metrics.cellHeight > 0)

        runFixtures(renderer: renderer, reporter: reporter)

        runBehaviourTests(renderer: renderer, reporter: reporter)
        LinkChecks.run { name, condition in
            reporter.check(name, condition)
        }

        if reporter.failures == 0 {
            print("all \(reporter.checks) terminal-view tests passed")
            exit(0)
        }
        print("\(reporter.failures) of \(reporter.checks) terminal-view test(s) failed")
        exit(1)
    }

    @MainActor
    private static func runFixtures(
        renderer: CoreTextTerminalRenderer,
        reporter: Reporter
    ) {
        let directory = fixtureDirectory()
        let urls: [URL]
        do {
            urls = try FileManager.default
                .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            reporter.check("fixtures are readable", false, "\(directory.path): \(error)")
            return
        }
        reporter.check("at least one fixture exists", !urls.isEmpty)

        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                let fixture = try JSONDecoder().decode(Fixture.self, from: data)
                compare(fixture: fixture, renderer: renderer, reporter: reporter)
            } catch {
                reporter.check("fixture \(url.lastPathComponent) decodes", false, "\(error)")
            }
        }
    }

    @MainActor
    private static func compare(
        fixture: Fixture,
        renderer: CoreTextTerminalRenderer,
        reporter: Reporter
    ) {
        let frame = fixture.frame
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(frame.columns) * renderer.metrics.cellWidth,
            height: CGFloat(frame.rows) * renderer.metrics.cellHeight
        )
        let plan = renderer.plan(frame, in: bounds)
        let prefix = "fixture \(fixture.name)"

        reporter.check("\(prefix): visible rows", plan.textRows == fixture.expect.textRows,
              "got \(plan.textRows), want \(fixture.expect.textRows)")
        reporter.check("\(prefix): first source row", plan.resolved.firstSourceRow == fixture.expect.firstSourceRow,
              "got \(plan.resolved.firstSourceRow), want \(fixture.expect.firstSourceRow)")

        reporter.check("\(prefix): run count", plan.runs.count == fixture.expect.runs.count,
              "got \(plan.runs.map(\.text)), want \(fixture.expect.runs.map(\.text))")
        if plan.runs.count == fixture.expect.runs.count {
            for (index, expected) in fixture.expect.runs.enumerated() {
                let actual = plan.runs[index]
                reporter.check("\(prefix): run \(index) row", actual.row == expected.row,
                      "got \(actual.row), want \(expected.row)")
                reporter.check("\(prefix): run \(index) column", actual.column == expected.column,
                      "got \(actual.column), want \(expected.column)")
                reporter.check("\(prefix): run \(index) text", actual.text == expected.text,
                      "got \(actual.text), want \(expected.text)")
                reporter.check("\(prefix): run \(index) attributes", actual.attributes == expected.attributes,
                      "got \(actual.attributes.rawValue), want \(expected.attributes.rawValue)")
                reporter.check("\(prefix): run \(index) font", actual.font == expected.font,
                      "got \(actual.font), want \(expected.font)")
                if let width = expected.cellWidth {
                    reporter.check("\(prefix): run \(index) cell width", actual.cellWidth == width,
                          "got \(actual.cellWidth), want \(width)")
                }
                if let color = expected.foreground {
                    let want = renderer.palette.resolve(
                        color,
                        frameForeground: frame.defaultForeground,
                        frameBackground: frame.defaultBackground
                    )
                    reporter.check("\(prefix): run \(index) foreground", actual.foreground == want,
                          "got \(actual.foreground), want \(want)")
                }
            }
        }

        reporter.check("\(prefix): background count", plan.backgrounds.count == fixture.expect.backgrounds.count,
              "got \(plan.backgrounds.count), want \(fixture.expect.backgrounds.count)")
        if plan.backgrounds.count == fixture.expect.backgrounds.count {
            for (index, expected) in fixture.expect.backgrounds.enumerated() {
                let actual = plan.backgrounds[index]
                let column = Int(((actual.rect.minX - bounds.minX) / renderer.metrics.cellWidth).rounded())
                let row = Int(((bounds.maxY - actual.rect.maxY) / renderer.metrics.cellHeight).rounded())
                let width = Int((actual.rect.width / renderer.metrics.cellWidth).rounded())
                reporter.check("\(prefix): background \(index) rect",
                      row == expected.row && column == expected.column && width == expected.width,
                      "got row \(row), column \(column), width \(width)")
                let want = renderer.palette.resolve(
                    expected.color,
                    frameForeground: frame.defaultForeground,
                    frameBackground: frame.defaultBackground
                )
                reporter.check("\(prefix): background \(index) colour", actual.color == want,
                      "got \(actual.color), want \(want)")
            }
        }

        compareCursor(fixture: fixture, plan: plan, renderer: renderer, reporter: reporter)
    }

    @MainActor
    private static func compareCursor(
        fixture: Fixture,
        plan: TerminalRenderPlan,
        renderer: CoreTextTerminalRenderer,
        reporter: Reporter
    ) {
        let prefix = "fixture \(fixture.name)"
        guard let expected = fixture.expect.cursor else {
            reporter.check("\(prefix): no cursor", plan.cursor == nil,
                  "got \(String(describing: plan.cursor))")
            return
        }
        guard let cursor = plan.cursor else {
            reporter.check("\(prefix): cursor exists", false)
            return
        }
        reporter.check("\(prefix): cursor row", cursor.row == expected.row,
              "got \(cursor.row), want \(expected.row)")
        reporter.check("\(prefix): cursor column", cursor.column == expected.column,
              "got \(cursor.column), want \(expected.column)")
        reporter.check("\(prefix): cursor shape", cursor.shape == expected.shape,
              "got \(cursor.shape), want \(expected.shape)")
        reporter.check("\(prefix): cursor stroked", cursor.stroked == expected.stroked)
        reporter.check("\(prefix): cursor placement", cursor.placement == expected.placement)

        let cell = renderer.metrics.cellRect(
            column: expected.column,
            row: expected.row,
            in: plan.bounds
        )
        switch expected.shape {
        case .block:
            reporter.check("\(prefix): block fills the cell", cursor.rect == cell)
        case .bar:
            reporter.check("\(prefix): bar hugs the left edge", cursor.rect.minX == cell.minX)
            reporter.check("\(prefix): bar is full height", cursor.rect.height == cell.height)
            reporter.check("\(prefix): bar is narrow",
                  cursor.rect.width > 0 && cursor.rect.width <= cell.width * 0.2)
        case .underline:
            reporter.check("\(prefix): underline is full width", cursor.rect.width == cell.width)
            reporter.check("\(prefix): underline hugs the bottom", cursor.rect.minY == cell.minY)
            reporter.check("\(prefix): underline is thin",
                  cursor.rect.height > 0 && cursor.rect.height <= cell.height * 0.15)
        case .hollowBlock:
            reporter.check("\(prefix): hollow is inside the cell", cell.contains(cursor.rect))
            reporter.check("\(prefix): hollow leaves a gap", cursor.rect.width < cell.width)
        }
    }

    @MainActor
    private static func runBehaviourTests(
        renderer: CoreTextTerminalRenderer,
        reporter: Reporter
    ) {
        let empty = TerminalFrame(columns: 0, rows: 0)
        let emptyPlan = renderer.plan(empty, in: .zero)
        reporter.check("empty frame has no rows", emptyPlan.textRows.isEmpty)
        reporter.check("empty frame has no cursor", emptyPlan.cursor == nil)

        let padded = TerminalFrame(
            columns: 4,
            rows: 1,
            screenRows: [TerminalRow(cells: [TerminalCell(text: "x")])]
        )
        reporter.check("short rows pad on the right", padded.resolve().textRows == ["x   "])

        let hidden = TerminalCell(text: "Z", attributes: .hidden)
        let hiddenFrame = TerminalFrame(
            columns: 1,
            rows: 1,
            screenRows: [TerminalRow(cells: [hidden])]
        )
        let hiddenPlan = renderer.plan(hiddenFrame, in: CGRect(x: 0, y: 0, width: 10, height: 20))
        reporter.check("hidden text has no glyph run", hiddenPlan.runs.isEmpty)
        reporter.check("hidden text still occupies its cell", hiddenPlan.textRows == [" "])

        let inverseBlank = TerminalCell(
            text: " ",
            foreground: .indexed(3),
            background: .indexed(4),
            attributes: .inverse
        )
        let inverseFrame = TerminalFrame(
            columns: 1,
            rows: 1,
            screenRows: [TerminalRow(cells: [inverseBlank])]
        )
        let inversePlan = renderer.plan(inverseFrame, in: CGRect(x: 0, y: 0, width: 10, height: 20))
        let swapped = renderer.palette.resolve(
            .indexed(3),
            frameForeground: .defaultForeground,
            frameBackground: .defaultBackground
        )
        reporter.check("inverse blank paints the swapped background",
              inversePlan.backgrounds.first?.color == swapped)
        reporter.check("blank space has no glyph run", inversePlan.runs.isEmpty)

        let invisible = TerminalFrame(
            columns: 2,
            rows: 1,
            screenRows: [TerminalRow.blank(columns: 2)],
            cursor: TerminalCursor(column: 0, row: 0, shape: .block, visible: false)
        )
        let invisiblePlan = renderer.plan(invisible, in: CGRect(x: 0, y: 0, width: 20, height: 20))
        reporter.check("invisible cursor has no plan", invisiblePlan.cursor == nil)

        let offscreen = TerminalFrame(
            columns: 2,
            rows: 1,
            screenRows: [TerminalRow.blank(columns: 2)],
            cursor: TerminalCursor(column: 4, row: 0)
        )
        let offscreenPlan = renderer.plan(offscreen, in: CGRect(x: 0, y: 0, width: 20, height: 20))
        reporter.check("out-of-range cursor is dropped", offscreenPlan.cursor == nil)

        let tall = TerminalFrame(
            columns: 2,
            rows: 4,
            screenRows: [TerminalRow(cells: [TerminalCell(text: "a")])]
        )
        reporter.check("short screens pad the top", tall.resolve().textRows == ["  ", "  ", "  ", "a "])

        do {
            let encoded = try JSONEncoder().encode(padded)
            let decoded = try JSONDecoder().decode(TerminalFrame.self, from: encoded)
            reporter.check("frame round-trips through JSON", decoded == padded)
        } catch {
            reporter.check("frame round-trips through JSON", false, "\(error)")
        }

        let mixed = TerminalFrame(
            columns: 4,
            rows: 1,
            screenRows: [
                TerminalRow(cells: [
                    TerminalCell(text: "a"),
                    TerminalCell(text: "Ａ", width: 2),
                    TerminalCell(text: "", width: 0),
                    TerminalCell(text: "b"),
                ])
            ]
        )
        let mixedRuns = renderer.plan(mixed, in: CGRect(x: 0, y: 0, width: 40, height: 20)).runs
        reporter.check("wide cells keep their run width",
              mixedRuns.first?.text == "aＡb" && mixedRuns.first?.cellWidth == 4)

        drawToBitmap(renderer: renderer, reporter: reporter)
        viewAcquiresAndReleases(renderer: renderer, reporter: reporter)
    }

    @MainActor
    private static func drawToBitmap(
        renderer: CoreTextTerminalRenderer,
        reporter: Reporter
    ) {
        let frame = TerminalFrame(
            columns: 8,
            rows: 2,
            screenRows: [
                TerminalRow(cells: Array("hello".map { TerminalCell(text: String($0)) })),
                TerminalRow.blank(columns: 8),
            ],
            cursor: TerminalCursor(column: 5, row: 0, shape: .block)
        )
        let width = Int(ceil(CGFloat(8) * renderer.metrics.cellWidth))
        let height = Int(ceil(CGFloat(2) * renderer.metrics.cellHeight))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else {
            reporter.check("bitmap context exists", false)
            return
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        renderer.draw(frame, in: graphics.cgContext, bounds: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else {
            reporter.check("bitmap has pixels", false)
            return
        }
        let background = renderer.palette.background
        var changed = 0
        for pixel in 0..<(width * height) {
            let offset = pixel * 4
            let red = CGFloat(data[offset]) / 255
            let green = CGFloat(data[offset + 1]) / 255
            let blue = CGFloat(data[offset + 2]) / 255
            if abs(red - background.red) > 0.05
                || abs(green - background.green) > 0.05
                || abs(blue - background.blue) > 0.05 {
                changed += 1
            }
        }
        reporter.check("CoreText draws visible glyphs", changed > 20, "changed pixels: \(changed)")
    }

    @MainActor
    private static func viewAcquiresAndReleases(
        renderer: CoreTextTerminalRenderer,
        reporter: Reporter
    ) {
        let source = FakeFrameSource(
            frame: TerminalFrame(
                columns: 2,
                rows: 1,
                screenRows: [TerminalRow(cells: [TerminalCell(text: "z")])]
            )
        )
        let view = TerminalView(
            frame: NSRect(
                x: 0,
                y: 0,
                width: CGFloat(2) * renderer.metrics.cellWidth,
                height: renderer.metrics.cellHeight
            ),
            renderer: renderer
        )
        view.frameSource = source

        let width = Int(view.bounds.width)
        let height = Int(view.bounds.height)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, width),
            pixelsHigh: max(1, height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else {
            reporter.check("view bitmap context exists", false)
            return
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()

        reporter.check("view acquires one frame", source.acquires == 1)
        reporter.check("view releases the frame", source.releases == 1)
        reporter.check("view records its plan", view.lastPlan != nil)
    }

    private static func fixtureDirectory() -> URL {
        if CommandLine.arguments.count > 1 {
            return URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        }
        let source = URL(fileURLWithPath: #filePath)
        return source.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }
}

@MainActor
private final class FakeFrameSource: TerminalFrameSource {
    let frame: TerminalFrame?
    var acquires = 0
    var releases = 0

    init(frame: TerminalFrame?) {
        self.frame = frame
    }

    func acquireFrame() -> TerminalFrame? {
        acquires += 1
        return frame
    }

    func releaseFrame() {
        releases += 1
    }
}
