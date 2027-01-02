import AppKit
import CoreGraphics
import Foundation

/// Cell backgrounds are the program's paint, not decoration: a 256-colour or
/// truecolour SGR background fills the whole cell box behind the glyphs, and
/// reverse video swaps the two colours. These checks build frames directly so
/// they fail on the plan or the draw step, not on the daemon.
@MainActor
enum BackgroundChecks {
    static func run(_ check: (String, Bool, String) -> Void) {
        let renderer = CoreTextTerminalRenderer(
            font: TerminalFont(family: "Menlo", size: TerminalFont.defaultSize),
            palette: .reference
        )
        runPlanChecks(renderer: renderer, check: check)
        runDrawChecks(renderer: renderer, check: check)
        runSurfaceChecks(renderer: renderer, check: check)
    }

    // MARK: - Plan

    private static func runPlanChecks(
        renderer: CoreTextTerminalRenderer,
        check: (String, Bool, String) -> Void
    ) {
        let frame = bandFrame()
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(frame.columns) * renderer.metrics.cellWidth,
            height: CGFloat(frame.rows) * renderer.metrics.cellHeight
        )
        let plan = renderer.plan(frame, in: bounds)
        let metrics = renderer.metrics

        func rect(row: Int, column: Int, width: Int = 1) -> CGRect {
            metrics.cellRect(column: column, row: row, width: width, in: bounds)
        }

        let red = renderer.palette.resolve(
            .rgb(r: 255, g: 0, b: 0),
            frameForeground: .defaultForeground,
            frameBackground: .defaultBackground
        )
        let grey = renderer.palette.resolve(
            .indexed(236),
            frameForeground: .defaultForeground,
            frameBackground: .defaultBackground
        )
        let ansiRed = renderer.palette.resolve(
            .indexed(1),
            frameForeground: .defaultForeground,
            frameBackground: .defaultBackground
        )
        let ansiBlue = renderer.palette.resolve(
            .indexed(4),
            frameForeground: .defaultForeground,
            frameBackground: .defaultBackground
        )

        check(
            "background: every non-default cell has a fill",
            plan.backgrounds.count == 4,
            "fills \(plan.backgrounds.map { "\($0.rect) \($0.color)" })"
        )
        check(
            "background: truecolour space fills its whole cell",
            plan.backgrounds.contains { $0.rect == rect(row: 0, column: 0) && $0.color == red },
            "expected \(rect(row: 0, column: 0)) \(red)"
        )
        check(
            "background: 256-colour text cell fills its whole cell",
            plan.backgrounds.contains { $0.rect == rect(row: 0, column: 1) && $0.color == grey },
            "expected \(rect(row: 0, column: 1)) \(grey)"
        )
        check(
            "background: truecolour cell paints the right column",
            plan.backgrounds.contains { $0.rect == rect(row: 1, column: 2) },
            "expected \(rect(row: 1, column: 2))"
        )
        check(
            "background: a default cell paints no fill",
            !plan.backgrounds.contains { $0.rect.intersects(rect(row: 1, column: 1)) },
            "fills \(plan.backgrounds.map(\.rect))"
        )

        guard let run = plan.runs.first(where: { $0.row == 1 && $0.column == 0 }) else {
            check("background: inverse cell keeps its glyph run", false, "")
            return
        }
        check("background: inverse glyph uses the swapped foreground", run.foreground == ansiBlue, "")
        check(
            "background: inverse cell paints the swapped background",
            plan.backgrounds.contains {
                $0.rect == rect(row: 1, column: 0) && $0.color == ansiRed
            },
            "fills \(plan.backgrounds.map { "\($0.rect) \($0.color)" }), want \(ansiRed)"
        )

        // A row painted edge to edge is one continuous band: every column has
        // its own full-cell rectangle with no gap between neighbours.
        let band = bandOnlyFrame(columns: 6)
        let bandPlan = renderer.plan(band, in: CGRect(
            x: 0,
            y: 0,
            width: CGFloat(6) * metrics.cellWidth,
            height: metrics.cellHeight
        ))
        let bandFills = bandPlan.backgrounds.filter { $0.rect.height == metrics.cellHeight }
        check(
            "background: a full row paints six full-height cells",
            bandFills.count == 6,
            "fills \(bandFills.count)"
        )
        let sorted = bandFills.map(\.rect).sorted { $0.minX < $1.minX }
        let seamless = zip(sorted, sorted.dropFirst()).allSatisfy {
            abs($0.maxX - $1.minX) < 0.001
        }
        check("background: band cells share an edge", seamless, "")
    }

    // MARK: - Draw

    private static func runDrawChecks(
        renderer: CoreTextTerminalRenderer,
        check: (String, Bool, String) -> Void
    ) {
        let frame = bandOnlyFrame(columns: 4)
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(4) * renderer.metrics.cellWidth,
            height: renderer.metrics.cellHeight
        )
        guard let pixels = draw(renderer: renderer, frame: frame, bounds: bounds) else {
            check("background: draw bitmap exists", false, "")
            return
        }
        let color = renderer.palette.resolve(
            .rgb(r: 0, g: 128, b: 255),
            frameForeground: .defaultForeground,
            frameBackground: .defaultBackground
        )
        // The middle of the first cell is inside the band, clear of the grid
        // edge and of any glyph.
        let x = Int(renderer.metrics.cellWidth / 2)
        let y = Int(renderer.metrics.cellHeight / 2)
        check(
            "background: the drawn band is the program's colour",
            pixels.approximately(x: x, y: y, matches: color),
            "pixel \(pixels.pixel(x: x, y: y)), want \(color)"
        )

        // The view is the live path: its layer paints the paper and the plan
        // paints the cell fills above it. Keep the source alive; it is a weak
        // reference on the view.
        let source = StaticFrameSource(frame: frame)
        let view = TerminalView(frame: bounds, renderer: renderer)
        view.frameSource = source
        view.windowIsKeyOverride = true
        guard let viewPixels = draw(view: view) else {
            check("background: view bitmap exists", false, "")
            return
        }
        check(
            "background: the view plans the fills",
            view.lastPlan?.backgrounds.count == 4,
            "fills \(view.lastPlan?.backgrounds.count ?? -1)"
        )
        check(
            "background: the view draws the band above its paper",
            viewPixels.approximately(x: x, y: y, matches: color),
            "pixel \(viewPixels.pixel(x: x, y: y)), want \(color)"
        )

        // Cell edges round to the backing grid; the fill must cover the cell
        // at 1x as well as at 2x.
        let oneX = CoreTextTerminalRenderer(
            font: TerminalFont(family: "Menlo", size: TerminalFont.defaultSize),
            palette: .reference,
            displayScale: 1
        )
        let oneXBounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(4) * oneX.metrics.cellWidth,
            height: oneX.metrics.cellHeight
        )
        if let oneXPixels = draw(renderer: oneX, frame: frame, bounds: oneXBounds) {
            check(
                "background: the band covers the cell at 1x",
                oneXPixels.approximately(
                    x: Int(oneX.metrics.cellWidth / 2),
                    y: Int(oneX.metrics.cellHeight / 2),
                    matches: color
                ),
                "pixel \(oneXPixels.pixel(x: Int(oneX.metrics.cellWidth / 2), y: Int(oneX.metrics.cellHeight / 2)))"
            )
        } else {
            check("background: the 1x bitmap exists", false, "")
        }
    }

    // MARK: - Surface hook

    private static func runSurfaceChecks(
        renderer: CoreTextTerminalRenderer,
        check: (String, Bool, String) -> Void
    ) {
        let frame = TerminalFrame(
            columns: 2,
            rows: 1,
            screenRows: [TerminalRow(cells: [TerminalCell(text: "a"), TerminalCell(text: "b")])]
        )
        let source = StaticFrameSource(frame: frame)
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(2) * renderer.metrics.cellWidth,
            height: renderer.metrics.cellHeight
        )
        let view = TerminalView(frame: bounds, renderer: renderer)
        view.frameSource = source
        view.windowIsKeyOverride = true
        // Reduce Transparency makes the paper opaque, so pin it off: the
        // translucency checks must not depend on the machine's setting.
        view.reduceTransparencyOverride = false

        check("surface: the default paper is the theme background",
              view.resolvedSurfaceColor == renderer.palette.background, "")

        var tint = renderer.palette.background
        tint.alpha = 0.5
        view.surfaceColor = NSColor(
            srgbRed: tint.red,
            green: tint.green,
            blue: tint.blue,
            alpha: tint.alpha
        )
        check("surface: a tint becomes the paper without touching text",
              view.resolvedSurfaceColor == tint, "got \(view.resolvedSurfaceColor), want \(tint)")
        check("surface: a translucent tint keeps the view non-opaque", !view.isOpaque, "")
        check(
            "surface: a tint leaves the text palette alone",
            view.renderer.palette.foreground == renderer.palette.foreground
                && view.renderer.palette.ansi == renderer.palette.ansi,
            "palette changed"
        )
        view.needsDisplay = true
        if draw(view: view) != nil {
            // The layer paints the translucent paper so the material behind
            // the view shows; the draw step must not paint it again.
            check(
                "surface: the translucent paper lives in the layer",
                (view.layer?.backgroundColor?.alpha ?? 1) < 1,
                "layer alpha \(String(describing: view.layer?.backgroundColor?.alpha))"
            )
            check(
                "surface: the translucent plan adds no paper fill",
                view.lastPlan?.background.alpha == 0,
                "plan alpha \(String(describing: view.lastPlan?.background.alpha))"
            )
        } else {
            check("surface: the tinted bitmap exists", false, "")
        }

        // Reduce Transparency wins over the pane setting: the paper must go
        // opaque again so text stays legible.
        view.reduceTransparencyOverride = true
        check(
            "surface: Reduce Transparency makes the tinted paper opaque",
            view.isOpaque && (view.layer?.backgroundColor?.alpha ?? 0) >= 1,
            "opaque \(view.isOpaque), layer alpha \(String(describing: view.layer?.backgroundColor?.alpha))"
        )
        view.reduceTransparencyOverride = false

        view.surfaceColor = nil
        check("surface: clearing the tint restores the theme paper",
              view.resolvedSurfaceColor == renderer.palette.background, "")
        check("surface: the default paper stays opaque", view.isOpaque, "")

        // A semantic tint follows the view's appearance, not only the
        // terminal palette.
        let dynamic = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .red : .blue
        }
        view.surfaceColor = dynamic
        view.appearance = NSAppearance(named: .darkAqua)
        let dark = view.layer?.backgroundColor?.components
        view.appearance = NSAppearance(named: .aqua)
        let light = view.layer?.backgroundColor?.components
        check(
            "surface: a semantic tint follows the view appearance",
            dark != nil && light != nil && dark != light,
            "dark \(String(describing: dark)), light \(String(describing: light))"
        )
        view.surfaceColor = nil
    }

    // MARK: - Frames

    /// Row 0: a truecolour space, a 256-colour text cell, a default cell.
    /// Row 1: an inverse cell, a default cell, a truecolour space.
    private static func bandFrame() -> TerminalFrame {
        let row0 = TerminalRow(cells: [
            TerminalCell(text: " ", background: .rgb(r: 255, g: 0, b: 0)),
            TerminalCell(text: "a", background: .indexed(236)),
            TerminalCell(text: " "),
        ])
        let row1 = TerminalRow(cells: [
            TerminalCell(
                text: "X",
                foreground: .indexed(1),
                background: .indexed(4),
                attributes: .inverse
            ),
            TerminalCell(text: " "),
            TerminalCell(text: " ", background: .rgb(r: 0, g: 255, b: 0)),
        ])
        return TerminalFrame(
            columns: 3,
            rows: 3,
            screenRows: [row0, row1, TerminalRow.blank(columns: 3)]
        )
    }

    private static func bandOnlyFrame(columns: Int) -> TerminalFrame {
        let cells = (0..<columns).map { _ in
            TerminalCell(text: " ", background: .rgb(r: 0, g: 128, b: 255))
        }
        return TerminalFrame(
            columns: columns,
            rows: 1,
            screenRows: [TerminalRow(cells: cells)]
        )
    }

    // MARK: - Pixels

    private struct Pixels {
        var data: [UInt8]
        var width: Int
        var bytesPerRow: Int

        func pixel(x: Int, y: Int) -> RGBAColor {
            let offset = y * bytesPerRow + x * 4
            return RGBAColor(
                red: CGFloat(data[offset]) / 255,
                green: CGFloat(data[offset + 1]) / 255,
                blue: CGFloat(data[offset + 2]) / 255,
                alpha: CGFloat(data[offset + 3]) / 255
            )
        }

        func approximately(x: Int, y: Int, matches color: RGBAColor) -> Bool {
            let actual = pixel(x: x, y: y)
            return abs(actual.red - color.red) < 0.02
                && abs(actual.green - color.green) < 0.02
                && abs(actual.blue - color.blue) < 0.02
        }
    }

    private static func draw(
        renderer: CoreTextTerminalRenderer,
        frame: TerminalFrame,
        bounds: CGRect
    ) -> Pixels? {
        let width = max(1, Int(bounds.width.rounded(.up)))
        let height = max(1, Int(bounds.height.rounded(.up)))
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
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        renderer.draw(frame, in: graphics.cgContext, bounds: bounds)
        NSGraphicsContext.restoreGraphicsState()
        graphics.flushGraphics()

        guard let data = rep.bitmapData else { return nil }
        return Pixels(
            data: Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * height)),
            width: width,
            bytesPerRow: rep.bytesPerRow
        )
    }

    private static func draw(view: TerminalView) -> Pixels? {
        let width = max(1, Int(view.bounds.width.rounded(.up)))
        let height = max(1, Int(view.bounds.height.rounded(.up)))
        view.isRenderVisible = true
        view.invalidateFrame()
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
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        graphics.flushGraphics()

        guard let data = rep.bitmapData else { return nil }
        return Pixels(
            data: Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * height)),
            width: width,
            bytesPerRow: rep.bytesPerRow
        )
    }
}

@MainActor
private final class StaticFrameSource: TerminalFrameSource {
    let frame: TerminalFrame?

    init(frame: TerminalFrame?) {
        self.frame = frame
    }

    func acquireFrame() -> TerminalFrame? { frame }
    func releaseFrame() {}
}
