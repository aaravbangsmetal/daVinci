import AppKit
import CoreGraphics
import Foundation

/// Cursor, selection and pointer checks for the reference view. They drive the
/// same draw path the app uses and read the plan the view built.
@MainActor
enum TerminalCursorChecks {
    static func run(_ check: (String, Bool, String) -> Void) {
        colourChecks(check)
        blockGlyphChecks(check)
        focusChecks(check)
        blinkChecks(check)
        selectionColourChecks(check)
        selectionPixelsChecks(check)
        planOnceChecks(check)
        pointerChecks(check)
        settingsChecks(check)
        if let directory = ProcessInfo.processInfo.environment["DAVINCI_TERMINAL_SHOTS"] {
            writeEvidence(to: URL(fileURLWithPath: directory, isDirectory: true))
        }
    }

    // MARK: - Evidence

    /// Renders the cursor and selection states the design contract asks a PR
    /// to attach. The chrome renderer has no terminal grid, so these images
    /// come from the renderer path itself.
    private static func writeEvidence(to directory: URL) {
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        for appearance in [TerminalThemeVariant.light, .dark] {
            for state in EvidenceState.allCases {
                guard let image = renderEvidence(appearance, state) else { continue }
                let name = "cursor-\(state.rawValue)-\(appearance.rawValue).png"
                try? image.write(to: directory.appendingPathComponent(name))
            }
        }
    }

    private enum EvidenceState: String, CaseIterable {
        case focused
        case unfocused
        case selectionKey = "selection-key"
        case selectionInactive = "selection-inactive"
    }

    private static func renderEvidence(
        _ appearance: TerminalThemeVariant,
        _ state: EvidenceState
    ) -> Data? {
        let palette = TerminalTheme.palette(for: appearance)
        let renderer = CoreTextTerminalRenderer(
            font: TerminalFont(size: 13),
            palette: palette,
            displayScale: 2
        )
        let size = CGSize(width: 420, height: 120)
        let pointBounds = CGRect(origin: .zero, size: size)
        let metrics = renderer.metrics
        let columns = max(1, Int(size.width / metrics.cellWidth))
        let rows = max(1, Int(size.height / metrics.cellHeight))
        let lines = [
            "$ swift test",
            "Compiling da Vinci",
            "The quick brown fox 0123456789 {}[]",
            "Build complete! (5.78 secs)",
        ]
        var screenRows = lines.map { TerminalRow(text: $0) }
        while screenRows.count < rows {
            screenRows.append(.blank(columns: columns))
        }
        let cursorColumn = min(6, columns - 1)
        let frame = TerminalFrame(
            columns: columns,
            rows: rows,
            screenRows: screenRows,
            cursor: TerminalCursor(column: cursorColumn, row: 2)
        )
        let view = TerminalView(
            frame: pointBounds,
            renderer: renderer,
            imageCache: TerminalImageCache(byteBudget: 0)
        )
        let source = StubSource(frame)
        retainedSources.append(source)
        view.frameSource = source
        view.cursorBlinkPeriods = { (0.5, 0.5) }
        switch state {
        case .focused:
            view.windowIsKeyOverride = true
            view.isCursorFocused = true
        case .unfocused:
            view.windowIsKeyOverride = true
            view.isCursorFocused = false
        case .selectionKey:
            view.windowIsKeyOverride = true
            view.selectionHighlights = [
                TerminalSelectionHighlight(row: 2, column: 4, length: 24)
            ]
        case .selectionInactive:
            view.windowIsKeyOverride = false
            view.selectionHighlights = [
                TerminalSelectionHighlight(row: 2, column: 4, length: 24)
            ]
        }

        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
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
        graphics.cgContext.scaleBy(x: scale, y: scale)
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        graphics.flushGraphics()
        view.isRenderVisible = false
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Helpers

    /// The frame source is a weak reference on the view, as it is in the app
    /// where the pane owns the surface. Tests keep their stub alive here.
    private static var retainedSources: [StubSource] = []

    private final class StubSource: TerminalFrameSource {
        var frame: TerminalFrame?
        var acquires = 0

        init(_ frame: TerminalFrame?) {
            self.frame = frame
        }

        func acquireFrame() -> TerminalFrame? {
            acquires += 1
            return frame
        }

        func releaseFrame() {}
    }

    private static func renderer(displayScale: CGFloat = 2) -> CoreTextTerminalRenderer {
        CoreTextTerminalRenderer(displayScale: displayScale)
    }

    private static func bounds(
        columns: Int = 4,
        rows: Int = 1,
        _ renderer: CoreTextTerminalRenderer
    ) -> CGRect {
        CGRect(
            x: 0,
            y: 0,
            width: CGFloat(columns) * renderer.metrics.cellWidth,
            height: CGFloat(rows) * renderer.metrics.cellHeight
        )
    }

    private static func frame(
        text: String = "a",
        cursor: TerminalCursor? = TerminalCursor(column: 0, row: 0)
    ) -> TerminalFrame {
        TerminalFrame(
            columns: max(text.count, 1),
            rows: 1,
            screenRows: [TerminalRow(text: text.isEmpty ? " " : text)],
            cursor: cursor
        )
    }

    private static func view(
        _ renderer: CoreTextTerminalRenderer,
        frame: TerminalFrame,
        columns: Int = 4
    ) -> (TerminalView, StubSource) {
        let view = TerminalView(
            frame: bounds(columns: columns, renderer),
            renderer: renderer,
            imageCache: TerminalImageCache(byteBudget: 0)
        )
        let source = StubSource(frame)
        retainedSources.append(source)
        view.frameSource = source
        return (view, source)
    }

    @discardableResult
    private static func draw(_ view: TerminalView) -> NSBitmapImageRep? {
        let width = max(1, Int(ceil(view.bounds.width)))
        let height = max(1, Int(ceil(view.bounds.height)))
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
        return rep
    }

    // MARK: - Colour

    private static func colourChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let renderer = renderer()
        let rect = bounds(renderer)
        let plan = renderer.plan(frame(cursor: TerminalCursor(column: 0, row: 0)), in: rect)
        check(
            "cursor: the default fill is the foreground colour",
            plan.cursor?.color == renderer.palette.foreground,
            "\(String(describing: plan.cursor?.color))"
        )

        renderer.cursorUsesAccentColor = true
        let accent = renderer.plan(frame(cursor: TerminalCursor(column: 0, row: 0)), in: rect)
        check(
            "cursor: terminal.cursor.color = accent uses the accent",
            accent.cursor?.color == renderer.palette.cursor,
            "\(String(describing: accent.cursor?.color))"
        )

        renderer.cursorUsesAccentColor = false
        let explicit = renderer.plan(
            frame(cursor: TerminalCursor(
                column: 0, row: 0, color: .rgb(r: 250, g: 180, b: 60)
            )),
            in: rect
        )
        check(
            "cursor: a visible program colour still wins",
            explicit.cursor?.color
                == renderer.palette.resolve(
                    .rgb(r: 250, g: 180, b: 60),
                    frameForeground: .defaultForeground,
                    frameBackground: .defaultBackground
                )
        )
        let light = CoreTextTerminalRenderer(
            font: TerminalFont(size: 13),
            palette: TerminalTheme.palette(for: .light),
            displayScale: 2
        )
        let whiteOnLight = light.plan(
            frame(cursor: TerminalCursor(
                column: 0, row: 0, color: .rgb(r: 255, g: 255, b: 255)
            )),
            in: bounds(light)
        )
        check(
            "cursor: white on the light paper keeps the cursor floor",
            whiteOnLight.cursor.map {
                ThemeContrast.ratio($0.color, light.palette.background)
                    >= Tone.minimumCursorContrast
            } ?? false,
            "\(String(describing: whiteOnLight.cursor?.color))"
        )
        func visibleOnPrompt(_ plan: TerminalRenderPlan) -> Bool {
            guard let cursor = plan.cursor, let paper = plan.backgrounds.first else { return false }
            return ThemeContrast.ratio(cursor.color, paper.color) >= Tone.minimumCursorContrast
        }

        var prompt = frame()
        prompt.screenRows[0].cells[0].background = .rgb(r: 48, g: 48, b: 48)
        check(
            "cursor: text cursor stays visible on a dark prompt in light mode",
            visibleOnPrompt(light.plan(prompt, in: bounds(light)))
        )
        prompt.screenRows[0].cells[0].attributes = [.inverse]
        prompt.screenRows[0].cells[0].foreground = .rgb(r: 160, g: 160, b: 160)
        light.cursorUsesAccentColor = true
        check(
            "cursor: accent stays visible on an inverse prompt",
            visibleOnPrompt(light.plan(prompt, in: bounds(light)))
        )
        light.cursorUsesAccentColor = false
        prompt.cursor = TerminalCursor(column: 0, row: 0, color: .rgb(r: 160, g: 160, b: 160))
        check(
            "cursor: explicit colour clears the contrast floor on an inverse midtone",
            visibleOnPrompt(light.plan(prompt, in: bounds(light)))
        )
        let whiteOnDark = renderer.plan(
            frame(cursor: TerminalCursor(
                column: 0, row: 0, color: .rgb(r: 255, g: 255, b: 255)
            )),
            in: rect
        )
        check(
            "cursor: a visible program colour is not adjusted",
            whiteOnDark.cursor?.color
                == renderer.palette.resolve(
                    .rgb(r: 255, g: 255, b: 255),
                    frameForeground: .defaultForeground,
                    frameBackground: .defaultBackground
                ),
            "\(String(describing: whiteOnDark.cursor?.color))"
        )
    }

    private static func blockGlyphChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let renderer = renderer()
        let rect = bounds(columns: 1, renderer)
        let plan = renderer.plan(
            frame(text: "a", cursor: TerminalCursor(column: 0, row: 0, shape: .block)),
            in: rect
        )
        check("cursor: a block plans a glyph run", plan.runs.count == 1)
        check(
            "cursor: a block draws its glyph in the background colour",
            plan.runs.first?.foreground == renderer.palette.background,
            "\(String(describing: plan.runs.first?.foreground))"
        )
        check(
            "cursor: a block sits behind the glyph",
            plan.cursor?.placement == .behindText
        )
    }

    // MARK: - Focus and window key

    private static func focusChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let renderer = renderer()
        let (view, _) = view(renderer, frame: frame())
        view.cursorBlinkPeriods = { (0.3, 0.3) }
        view.windowIsKeyOverride = true

        draw(view)
        check(
            "cursor: a focused cursor in a key window is the program's shape",
            view.lastPlan?.cursor?.shape == .block
        )

        view.isCursorFocused = false
        draw(view)
        check(
            "cursor: an unfocused cursor is a hollow block",
            view.lastPlan?.cursor?.shape == .hollowBlock,
            "\(String(describing: view.lastPlan?.cursor?.shape))"
        )
        check(
            "cursor: an unfocused cursor never blinks",
            !view.isCursorAnimationRunning
        )

        view.isCursorFocused = true
        view.windowIsKeyOverride = false
        draw(view)
        check(
            "cursor: an inactive window shows a hollow block",
            view.lastPlan?.cursor?.shape == .hollowBlock,
            "\(String(describing: view.lastPlan?.cursor?.shape))"
        )
        check(
            "cursor: an inactive window never blinks",
            !view.isCursorAnimationRunning
        )

        view.windowIsKeyOverride = true
        draw(view)
        check(
            "cursor: becoming key restores the program's shape",
            view.lastPlan?.cursor?.shape == .block
        )
        view.isRenderVisible = false
    }

    // MARK: - Blink

    private static func blinkChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let renderer = renderer()
        let (view, source) = view(renderer, frame: frame(text: "abcd"))
        view.cursorBlinkPeriods = { (0.25, 0.75) }
        view.windowIsKeyOverride = true

        draw(view)
        check(
            "cursor: a focused cursor blinks by default",
            view.isCursorAnimationRunning
        )
        check(
            "cursor: the blink starts visible",
            view.cursorBlink.isOn
        )
        check(
            "cursor: the on period comes from the system",
            view.cursorBlink.onInterval == 0.25 && view.cursorBlink.offInterval == 0.75,
            "on \(view.cursorBlink.onInterval), off \(view.cursorBlink.offInterval)"
        )

        _ = view.advanceCursorBlink()
        check(
            "cursor: the off phase uses its own period",
            !view.cursorBlink.isOn && view.cursorBlink.phaseInterval == 0.75
        )
        _ = view.advanceCursorBlink()
        check(
            "cursor: the on phase uses the on period",
            view.cursorBlink.isOn && view.cursorBlink.phaseInterval == 0.25
        )

        var moved = source.frame!
        moved.cursor?.column = 1
        source.frame = moved
        draw(view)
        check(
            "cursor: moving the cursor restarts the visible phase",
            view.cursorBlink.isOn
        )

        _ = view.advanceCursorBlink()
        view.noteInputActivity()
        check(
            "cursor: input restarts the visible phase",
            view.cursorBlink.isOn
        )

        view.cursorBlinkEnabled = false
        draw(view)
        check(
            "cursor: the setting off leaves a steady cursor",
            !view.isCursorAnimationRunning && view.lastPlan?.cursor != nil,
            "running \(view.isCursorAnimationRunning), cursor \(String(describing: view.lastPlan?.cursor))"
        )

        var programBlink = source.frame!
        programBlink.cursor = TerminalCursor(column: 0, row: 0, blinking: true)
        source.frame = programBlink
        draw(view)
        check(
            "cursor: a program blink request overrides the setting",
            view.isCursorAnimationRunning
        )

        var steady = source.frame!
        steady.cursor = TerminalCursor(
            column: 0,
            row: 0,
            shape: .bar,
            blinkOverride: .steady
        )
        source.frame = steady
        view.cursorBlinkEnabled = true
        draw(view)
        check(
            "cursor: a steady program choice overrides the setting",
            !view.isCursorAnimationRunning && view.lastPlan?.cursor?.shape == .bar
        )

        check(
            "cursor: the fallback period is half a second",
            TerminalCursorBlink().onInterval == TerminalTheme.cursorBlinkFallback
                && TerminalCursorBlink().offInterval == TerminalTheme.cursorBlinkFallback
        )
        view.isRenderVisible = false
    }

    // MARK: - Settings

    /// The cursor settings: style, force style, blink speed and Reduce Motion.
    private static func settingsChecks(_ check: (String, Bool, String) -> Void) {
        func note(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
            check(name, condition, detail())
        }
        note(
            "cursor settings: the three styles map to the engine shapes",
            TerminalCursorStyle.block.shape == .block
                && TerminalCursorStyle.bar.shape == .bar
                && TerminalCursorStyle.underline.shape == .underline
        )

        let renderer = self.renderer()
        let view = TerminalView(
            frame: bounds(renderer),
            renderer: renderer,
            imageCache: TerminalImageCache(byteBudget: 0)
        )
        let source = StubSource(frame(cursor: TerminalCursor(
            column: 0,
            row: 0,
            shape: .bar
        )))
        retainedSources.append(source)
        view.frameSource = source
        view.windowIsKeyOverride = true
        view.isCursorFocused = true
        view.cursorBlinkSpeed = TerminalCursorBlinkSpeed.off
        view.cursorStyleOverride = TerminalCursorStyle.underline
        view.cursorForceStyle = false
        draw(view)
        let programShape: CursorShape? = view.lastPlan?.cursor?.shape
        note(
            "cursor settings: a program's shape is kept without Force style",
            programShape == CursorShape.bar,
            String(describing: programShape)
        )

        view.cursorForceStyle = true
        draw(view)
        let forcedShape: CursorShape? = view.lastPlan?.cursor?.shape
        note(
            "cursor settings: Force style draws the chosen shape",
            forcedShape == CursorShape.underline,
            String(describing: forcedShape)
        )

        view.cursorStyleOverride = TerminalCursorStyle.block
        draw(view)
        let blockShape: CursorShape? = view.lastPlan?.cursor?.shape
        note(
            "cursor settings: Force style applies the block too",
            blockShape == CursorShape.block,
            String(describing: blockShape)
        )

        note(
            "cursor settings: the blink speeds keep their periods",
            TerminalCursorBlinkSpeed.off.periods == (0, 0)
                && TerminalCursorBlinkSpeed.normal.periods.on
                    == TerminalTheme.cursorBlinkFallback
                && TerminalCursorBlinkSpeed.slow.periods.on
                    > TerminalCursorBlinkSpeed.normal.periods.on
                && TerminalCursorBlinkSpeed.fast.periods.on
                    < TerminalCursorBlinkSpeed.normal.periods.on,
            "periods"
        )
        note(
            "cursor settings: the old boolean still reads and writes",
            TerminalView().cursorBlinkEnabled
                && {
                    let alias = TerminalView()
                    alias.cursorBlinkEnabled = false
                    return alias.cursorBlinkSpeed == .off
                }(),
            "alias"
        )

        view.cursorForceStyle = false
        view.cursorStyleOverride = nil
        view.cursorBlinkSpeed = TerminalCursorBlinkSpeed.normal
        view.reduceMotionOverride = true
        draw(view)
        note(
            "cursor settings: Reduce Motion stops the blink",
            !view.isCursorAnimationRunning,
            "running \(view.isCursorAnimationRunning)"
        )

        // Contrast: a failing foreground is lifted to the floor, a passing one
        // is unchanged.
        let background = RGBAColor(gray: 0.05)
        let faint = RGBAColor(red: 0.12, green: 0.13, blue: 0.14)
        let lifted = Tone.legibleText(faint, against: background)
        note(
            "cursor settings: Improve text contrast lifts a failing foreground",
            ThemeContrast.ratio(lifted, background) >= Tone.minimumTextContrast,
            "\(ThemeContrast.ratio(lifted, background))"
        )
        let readable = RGBAColor(gray: 0.9)
        note(
            "cursor settings: Improve text contrast keeps a passing foreground",
            Tone.legibleText(readable, against: background) == readable,
            "\(Tone.legibleText(readable, against: background))"
        )

        // Display P3 tags the drawn colours with the wide space.
        note(
            "cursor settings: Display P3 and sRGB select different colour spaces",
            CoreTextTerminalRenderer(displayScale: 2).colorSpace != {
                let renderer = CoreTextTerminalRenderer(displayScale: 2)
                renderer.displayP3Enabled = true
                return renderer.colorSpace
            }(),
            "colour space"
        )
        view.isRenderVisible = false
    }

    // MARK: - Selection

    private static func selectionColourChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let renderer = CoreTextTerminalRenderer(
            palette: TerminalTheme.palette(for: .dark),
            displayScale: 2
        )
        let terminal = frame(text: "abc")
        let (view, _) = view(renderer, frame: terminal)
        view.selectionHighlights = [TerminalSelectionHighlight(row: 0, column: 0, length: 2)]

        view.windowIsKeyOverride = true
        let active = view.selectionHighlightRects(for: terminal)
        check(
            "selection: the key window uses the emphasised fill",
            active.first?.color == renderer.palette.selection,
            "\(String(describing: active.first?.color))"
        )

        view.windowIsKeyOverride = false
        let inactive = view.selectionHighlightRects(for: terminal)
        check(
            "selection: an inactive window uses the unemphasised fill",
            inactive.first?.color == renderer.palette.selectionInactive,
            "\(String(describing: inactive.first?.color))"
        )
        check(
            "selection: both fills are distinct",
            renderer.palette.selection != renderer.palette.selectionInactive,
            "active \(renderer.palette.selection), inactive \(renderer.palette.selectionInactive)"
        )
    }

    private static func selectionPixelsChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let palette = TerminalPalette(
            foreground: RGBAColor(red: 0, green: 0, blue: 0),
            background: RGBAColor(red: 1, green: 1, blue: 1),
            cursor: RGBAColor(red: 0, green: 0, blue: 0),
            cursorText: RGBAColor(red: 1, green: 1, blue: 1),
            selection: RGBAColor(red: 1, green: 0, blue: 0),
            selectionInactive: RGBAColor(red: 0, green: 0, blue: 1),
            ansi: TerminalPalette.reference.ansi
        )
        let renderer = renderer(displayScale: 1)
        renderer.palette = palette
        let terminal = TerminalFrame(
            columns: 1,
            rows: 1,
            screenRows: [TerminalRow(text: "H")],
            cursor: TerminalCursor(column: 0, row: 0, visible: false)
        )
        let (view, _) = view(renderer, frame: terminal, columns: 1)
        view.windowIsKeyOverride = true
        view.selectionHighlights = [TerminalSelectionHighlight(row: 0, column: 0, length: 1)]

        guard let active = draw(view), let activeData = active.bitmapData else {
            check("selection: the active render exists", false)
            return
        }
        let activeCounts = count(activeData, rep: active)
        check(
            "selection: the emphasised fill paints",
            activeCounts.selection > 10,
            "\(activeCounts.selection) red pixels"
        )
        check(
            "selection: the glyph still paints over the selection",
            activeCounts.glyph > 10,
            "\(activeCounts.glyph) glyph pixels"
        )

        view.windowIsKeyOverride = false
        guard let inactive = draw(view), let inactiveData = inactive.bitmapData else {
            check("selection: the inactive render exists", false)
            return
        }
        let inactiveCounts = count(inactiveData, rep: inactive, inactive: true)
        check(
            "selection: the unemphasised fill paints when not key",
            inactiveCounts.selection > 10,
            "\(inactiveCounts.selection) blue pixels"
        )
        check(
            "selection: the glyph still paints when not key",
            inactiveCounts.glyph > 10,
            "\(inactiveCounts.glyph) glyph pixels"
        )
        view.isRenderVisible = false
    }

    private struct Counts {
        var selection = 0
        var glyph = 0
    }

    private static func count(
        _ data: UnsafeMutablePointer<UInt8>,
        rep: NSBitmapImageRep,
        inactive: Bool = false
    ) -> Counts {
        var counts = Counts()
        let samples = rep.samplesPerPixel
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let offset = y * rep.bytesPerRow + x * samples
                let red = CGFloat(data[offset]) / 255
                let green = CGFloat(data[offset + 1]) / 255
                let blue = CGFloat(data[offset + 2]) / 255
                let luminance = (red + green + blue) / 3
                let isSelection = inactive
                    ? (blue > 0.8 && red < 0.2 && green < 0.2)
                    : (red > 0.8 && green < 0.2 && blue < 0.2)
                if isSelection {
                    counts.selection += 1
                } else if luminance < 0.2 {
                    counts.glyph += 1
                }
            }
        }
        return counts
    }

    // MARK: - One plan per frame

    private static func planOnceChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let renderer = renderer()
        let (view, _) = view(renderer, frame: frame(text: "plan"))
        view.windowIsKeyOverride = true
        let before = renderer.planBuilds
        draw(view)
        check(
            "view: one frame builds one plan",
            renderer.planBuilds == before + 1,
            "built \(renderer.planBuilds - before)"
        )
        view.isRenderVisible = false
    }

    // MARK: - Pointer

    private static func pointerChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ condition: Bool) {
            report(name, condition, "")
        }

        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
            report(name, condition, detail())
        }

        let renderer = renderer()
        let url = "https://example.com"
        let terminal = frame(text: url)
        let (view, _) = view(renderer, frame: terminal, columns: url.count)

        let grid = view.cursorRegions()
        check(
            "pointer: the grid uses the I-beam",
            grid.count == 1 && grid.first?.cursor == .iBeam && grid.first?.rect == view.bounds
        )

        view.mouseReportingEnabled = true
        let reporting = view.cursorRegions()
        check(
            "pointer: mouse reporting uses the arrow",
            reporting.count == 1 && reporting.first?.cursor == .arrow
        )

        view.mouseReportingEnabled = false
        let point = CGPoint(
            x: view.bounds.minX + 4.5 * renderer.metrics.cellWidth,
            y: view.bounds.maxY - 0.5 * renderer.metrics.cellHeight
        )
        let hovered = view.updateHover(at: point, commandHeld: true)
        check("pointer: the Command hover resolves the link", hovered != nil)
        let hand = view.cursorRegions()
        check(
            "pointer: a Command-hovered link uses the pointing hand",
            hand.count == 1 && hand.first?.cursor == .pointingHand
        )
        let link = view.cursorRegions().first?.rect ?? .zero
        check(
            "pointer: the hand covers the link text",
            link.width > 0 && view.bounds.contains(link)
        )

        _ = view.updateHover(at: nil, commandHeld: false)
        check(
            "pointer: leaving the link restores the I-beam",
            view.cursorRegions().first?.cursor == .iBeam
        )
        view.isRenderVisible = false
    }
}
