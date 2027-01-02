import AppKit
import CDavinci
import CoreText
@testable import DaVinciKit
import Darwin
import Foundation
import Input
import TerminalView
import Workspace

@MainActor
enum TerminalPaneChecks {
    static func run(_ check: (String, Bool) -> Void) {
        fontDefaultChecks(check)
        fontListChecks(check)
        frameConversionChecks(check)
        renderChecks(check)
        cursorPointerChecks(check)
        paperChecks(check)
        scrollResizeChecks(check)
        liveSocketChecks(check)
        if ProcessInfo.processInfo.environment["DAVINCI_LIVE_TEST"] == "1" {
            liveRenderChecks(check)
            liveDaemonChecks(check)
        }
    }

    /// Menlo 12 is the shipped default, and its cell height is the face's own
    /// ascent + descent + leading with nothing added.
    private static func fontDefaultChecks(_ check: (String, Bool) -> Void) {
        let config = AppConfig.default
        check(
            "pane: the default terminal font is Menlo 12 at the face's own weight",
            config.terminalFontFamily == "Menlo"
                && config.terminalFontSize == 12
                && config.terminalFontWeight == .automatic
        )
        check(
            "pane: the documented default file selects Menlo",
            ConfigLoader.defaultFile.contains("terminal.font.family = \"Menlo\"")
                && (try? ConfigLoader.parse(Data(ConfigLoader.defaultFile.utf8)))?.terminalFontFamily == "Menlo"
        )
        let choices = TerminalFontCatalog.installedChoices(current: config.terminalFontFamily)
        check(
            "pane: the default font is selectable in Settings",
            choices.contains { $0.family == "Menlo" }
        )

        let font = TerminalFont(
            family: config.terminalFontFamily,
            size: CGFloat(config.terminalFontSize),
            weight: config.terminalFontWeight
        )
        let name = CTFontCopyPostScriptName(font.regular) as String
        check("pane: the default family resolves to Menlo", name.lowercased().contains("menlo"))
        let line = CTFontGetAscent(font.regular)
            + CTFontGetDescent(font.regular)
            + CTFontGetLeading(font.regular)
        for scale in [CGFloat(1), 2] {
            let metrics = TerminalMetrics(font: font, displayScale: scale)
            let expected = (line * scale).rounded() / scale
            check(
                "pane: the default line height is the face's own at \(Int(scale))x",
                abs(metrics.cellHeight - expected) < 0.001
            )
        }
    }
    /// The installed font list is cached, rescanned only when the family set
    /// changed, and the picker keeps the configured family when the list is
    /// empty.
    private static func fontListChecks(_ check: (String, Bool) -> Void) {
        var fixtureNames = MonospacedFamilies.currentFamilyNames()
        fixtureNames.insert("daVinci Missing Test Family")
        let start = MonospacedFamilies.scanCount
        let first = MonospacedFamilies.refreshIfNeeded(familyNames: fixtureNames)
        let afterFirst = MonospacedFamilies.scanCount
        _ = MonospacedFamilies.refreshIfNeeded(familyNames: fixtureNames)
        let afterSame = MonospacedFamilies.scanCount
        var changedNames = fixtureNames
        changedNames.insert("daVinci Another Missing Test Family")
        let refreshed = MonospacedFamilies.refreshIfNeeded(familyNames: changedNames)
        let afterChanged = MonospacedFamilies.scanCount

        check(
            "pane: an unchanged font list is not rescanned",
            afterFirst == start + 1 && afterSame == afterFirst
        )
        check(
            "pane: a changed font list rescans once",
            afterChanged == afterSame + 1
        )
        check(
            "pane: the installed list contains Menlo",
            first.contains("Menlo")
        )
        check(
            "pane: every installed entry is fixed-pitch",
            refreshed.allSatisfy { MonospacedFamilies.isFixedPitch(family: $0) }
        )
        let kit = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DaVinciKit")
        func source(_ path: String) -> String {
            (try? String(contentsOf: kit.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let delegate = source("AppDelegate.swift")
        let pane = source("Settings/SettingsTerminalPane.swift")
        check(
            "pane: the app follows the font set and rebuilds every pane's faces",
            delegate.contains("TerminalFontSet.startObserving()")
                && delegate.contains("name: TerminalFontSet.didChange")
                && delegate.contains("session.reloadFonts()")
        )
        check(
            "pane: the font list refreshes on a font-set change and on each visit",
            pane.contains("publisher(for: TerminalFontSet.didChange)")
                && !pane.contains("didBecomeActiveNotification")
                && !pane.contains("MonospacedFamilies.load()")
        )
        let emptyChoices = TerminalFontCatalog.choices(installed: [], current: "Custom Face")
        check(
            "pane: an empty installed list keeps the configured family",
            emptyChoices.contains { $0.family == "Custom Face" && $0.isExtra }
        )
    }

    /// Proves the pane builds a real, drawable surface: the surface is in the
    /// window hierarchy, fills the pane, and renders a synthetic frame through
    /// the same draw path the app uses.
    private static func renderChecks(_ check: (String, Bool) -> Void) {
        guard let session = try? TerminalWindowSession() else {
            check("pane: session allocates for a render check", false)
            return
        }
        let window = AppWindow.make(version: "test")
        session.attach(to: window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // The app shows a pane only inside a workspace card. This check has
        // no daemon or workspace, so it stands in for that card itself.
        session.paneView.isHidden = false
        session.paneView.surface.isRenderVisible = true
        session.paneView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        session.paneView.layoutSubtreeIfNeeded()
        let pane = session.paneView

        check("pane: pane has the window content size", pane.bounds.width > 0 && pane.bounds.height > 0)
        check("pane: surface is a subview of the pane", pane.surface.superview === pane)
        check("pane: surface shares the pane's window", pane.surface.window === window)
        check(
            "pane: surface fills the pane",
            pane.surface.frame == pane.bounds && pane.surface.bounds.width > 0
        )
        check("pane: laid-out surface is drawable", pane.surface.renderGate.isVisible)

        window.makeFirstResponder(nil)
        let click = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: pane.bounds.midX, y: pane.bounds.midY),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
        if let click {
            pane.surface.mouseDown(with: click)
        }
        check("pane: a click on the surface focuses the pane", window.firstResponder === pane)

        let prompt = "bunny@host % ls"
        let stub = ScratchFrameSource(frame: syntheticFrame(text: prompt))
        pane.surface.frameSource = stub
        pane.surface.invalidateFrame()
        pane.surface.layoutSubtreeIfNeeded()
        pane.surface.displayIfNeeded()
        let capture = capturePixels(of: pane.surface)

        check("pane: view draw produces a plan", pane.surface.lastPlan != nil)
        check(
            "pane: plan carries the synthesized prompt",
            pane.surface.lastPlan?.textRows.first?.hasPrefix(prompt) == true
        )
        check("pane: synthetic frame draws non-background pixels", (capture?.nonBackground ?? 0) > 20)
        check(
            "pane: synthetic frame keeps its background",
            (capture?.backgroundPixels ?? 0) > (capture?.nonBackground ?? 0)
        )
        window.orderOut(nil as Any?)
    }

    /// The pane card paints the paper; a tint on the surface must never touch
    /// text, ANSI, cursor or selection colours.
    private static func paperChecks(_ check: (String, Bool) -> Void) {
        let renderer = CoreTextTerminalRenderer()
        let view = TerminalView(
            frame: NSRect(x: 0, y: 0, width: 120, height: 40),
            renderer: renderer,
            imageCache: TerminalImageCache(byteBudget: 0)
        )
        let source = ScratchFrameSource(frame: syntheticFrame(text: "abc"))
        view.frameSource = source
        let palette = renderer.palette
        view.surfaceColor = .systemBlue
        view.backgroundAlpha = 0
        check(
            "pane: a clear body lets the card paper show",
            (view.layer?.backgroundColor?.alpha ?? 1) < 0.01
        )
        check(
            "pane: a paper tint leaves the palette alone",
            view.renderer.palette.foreground == palette.foreground
                && view.renderer.palette.background == palette.background
        )
        view.backgroundAlpha = DesignTokens.Surface.paneGlassTint
        check(
            "pane: the glass alpha paints the surface paper",
            abs((view.layer?.backgroundColor?.alpha ?? 0)
                - DesignTokens.Surface.paneGlassTint) < 0.01
        )
        view.reduceTransparencyOverride = true
        check(
            "pane: reduce transparency makes the surface paper opaque",
            abs((view.layer?.backgroundColor?.alpha ?? 0) - 1) < 0.01
        )
        view.reduceTransparencyOverride = nil
        view.surfaceColor = nil
    }

    /// The surface integration: cursor colour, focus and the pointer rules on
    /// the real view the pane hosts.
    private static func cursorPointerChecks(_ check: (String, Bool) -> Void) {
        let renderer = CoreTextTerminalRenderer()
        let frame = TerminalFrame(
            columns: 4,
            rows: 1,
            screenRows: [TerminalRow(text: "abc")],
            cursor: TerminalCursor(column: 0, row: 0)
        )
        let view = TerminalView(
            frame: CGRect(
                x: 0,
                y: 0,
                width: 4 * renderer.metrics.cellWidth,
                height: renderer.metrics.cellHeight
            ),
            renderer: renderer,
            imageCache: TerminalImageCache(byteBudget: 0)
        )
        let source = ScratchFrameSource(frame: frame)
        view.frameSource = source
        view.windowIsKeyOverride = true
        view.cursorBlinkPeriods = { (0.5, 0.5) }

        _ = capturePixels(of: view)
        check(
            "pane: the default cursor uses the text colour",
            view.lastPlan?.cursor?.color == renderer.palette.foreground
        )
        check(
            "pane: a focused cursor blinks by default",
            view.isCursorAnimationRunning
        )

        view.cursorUsesAccentColor = true
        _ = capturePixels(of: view)
        check(
            "pane: the accent setting fills the cursor with the accent",
            view.lastPlan?.cursor?.color == renderer.palette.cursor
        )

        view.isCursorFocused = false
        _ = capturePixels(of: view)
        check(
            "pane: an unfocused pane shows a hollow cursor",
            view.lastPlan?.cursor?.shape == .hollowBlock
        )
        check(
            "pane: an unfocused pane does not blink",
            !view.isCursorAnimationRunning
        )

        view.isCursorFocused = true
        view.windowIsKeyOverride = false
        _ = capturePixels(of: view)
        check(
            "pane: an inactive window shows a hollow cursor",
            view.lastPlan?.cursor?.shape == .hollowBlock
        )

        check(
            "pane: the grid pointer is an I-beam",
            view.cursorRegions().first?.cursor == .iBeam
        )
        view.mouseReportingEnabled = true
        check(
            "pane: mouse reporting uses the arrow",
            view.cursorRegions().first?.cursor == .arrow
        )
        view.mouseReportingEnabled = false

        view.windowIsKeyOverride = true
        view.selectionHighlights = [TerminalSelectionHighlight(row: 0, column: 0, length: 2)]
        let active = view.selectionHighlightRects(for: frame)
        check(
            "pane: a key window selects with the emphasised fill",
            active.first?.color == renderer.palette.selection
        )
        view.windowIsKeyOverride = false
        let inactive = view.selectionHighlightRects(for: frame)
        check(
            "pane: an inactive window selects with the unemphasised fill",
            inactive.first?.color == renderer.palette.selectionInactive
        )

        view.isRenderVisible = false
    }

    /// Wheel forwarding, the resize invalidation and the scroll clamp. The
    /// pane does not need a daemon to exercise its model and its view.
    private static func scrollResizeChecks(_ check: (String, Bool) -> Void) {
        check(
            "pane: a live view stays at the bottom across a resize",
            TerminalPaneView.resizedScrollOffset(
                target: 0,
                oldViewportRows: 24,
                newViewportRows: 40,
                maxOffset: 10_000
            ) == 0
        )
        check(
            "pane: a scrolled view keeps its top line across a resize",
            TerminalPaneView.resizedScrollOffset(
                target: 40,
                oldViewportRows: 24,
                newViewportRows: 40,
                maxOffset: 10_000
            ) == 24
                && TerminalPaneView.resizedScrollOffset(
                    target: 40,
                    oldViewportRows: 24,
                    newViewportRows: 10,
                    maxOffset: 10_000
                ) == 54
        )
        check(
            "pane: a resize clamps the offset to the content limit",
            TerminalPaneView.resizedScrollOffset(
                target: 40,
                oldViewportRows: 40,
                newViewportRows: 10,
                maxOffset: 30
            ) == 30
                && TerminalPaneView.resizedScrollOffset(
                    target: -4,
                    oldViewportRows: 24,
                    newViewportRows: 40,
                    maxOffset: 30
                ) == 0
        )

        guard let client = try? DavinciClient(onWake: {}) else {
            check("pane: an unattached pane allocates", false)
            return
        }
        let pane = TerminalPaneView(client: client)
        let metrics = pane.surface.renderer.metrics
        pane.frame = NSRect(
            x: 0,
            y: 0,
            width: 20 * metrics.cellWidth,
            height: 18 * metrics.cellHeight
        )
        pane.scrollTerminal(byLines: 10)
        check(
            "pane: the wheel moves the scroll model without a stream",
            pane.scrollbackDistance == 10
        )
        pane.frame = NSRect(
            x: 0,
            y: 0,
            width: 20 * metrics.cellWidth,
            height: 30 * metrics.cellHeight
        )
        check(
            "pane: a resize invalidates the grid",
            pane.surface.renderGate.pending
        )
        check(
            "pane: a resize re-anchors the scrolled top line",
            pane.scrollbackDistance == 0
        )
    }

    /// Opt-in probe against the real daemon: attach a pane view, wait for the
    /// shell prompt to be drawn, then type a marker and require it to draw.
    private static func liveRenderChecks(_ check: (String, Bool) -> Void) {
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
            let created = try client.request(method: "window.create")
            guard let paneID = created["pane_id"] as? String else {
                check("pane: live render creates a pane", false)
                return
            }

            let window = AppWindow.make(version: "test")
            let container = NSView(frame: window.contentLayoutRect)
            let pane = TerminalPaneView(client: client)
            container.addSubview(pane)
            pane.frame = container.bounds
            pane.autoresizingMask = [.width, .height]
            window.contentView = container
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            pane.surface.isRenderVisible = true
            client.setWakeHandler { pane.refresh() }

            let stream = try client.attach(paneID: paneID, size: pane.measuredViewSize())
            pane.begin(streamID: stream)

            let prompt = waitForPlan(pane.surface, timeout: 5) { plan in
                plan.textRows.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            }
            check("pane: live daemon draws the shell prompt", prompt)
            let promptCapture = capturePixels(of: pane.surface)
            check(
                "pane: live prompt draws non-background pixels",
                (promptCapture?.nonBackground ?? 0) > 20
            )

            try client.sendText(streamID: stream, text: "echo LIVE_DRAW_OK\r")
            let marker = waitForPlan(pane.surface, timeout: 3) { plan in
                plan.textRows.contains { $0.contains("LIVE_DRAW_OK") }
            }
            check("pane: live echo redraws the marker", marker)

            try client.detach(streamID: stream)
            if let revision = created["revision"] as? NSNumber {
                _ = try? client.request(
                    method: "pane.close",
                    params: ["pane_id": paneID, "expected_revision": revision.uint64Value]
                )
            }
            window.orderOut(nil as Any?)
        } catch {
            check("pane: live render probe (\(error))", false)
        }
    }

    private static func waitForPlan(
        _ view: TerminalView,
        timeout: TimeInterval,
        where predicate: (TerminalRenderPlan) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let plan = view.lastPlan, predicate(plan) { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return view.lastPlan.map(predicate) ?? false
    }

    private struct PixelCapture {
        var nonBackground: Int
        var backgroundPixels: Int
    }

    /// Draws the view into an offscreen bitmap and compares every sample to the
    /// frame's own background, so the check does not depend on the desktop,
    /// window visibility or the window server.
    private static func capturePixels(of view: TerminalView) -> PixelCapture? {
        guard !view.bounds.isEmpty else { return nil }
        let width = max(1, Int(view.bounds.width))
        let height = max(1, Int(view.bounds.height))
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
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.draw(view.bounds)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else { return nil }
        let background = view.lastPlan?.background ?? view.renderer.palette.background
        let samples = rep.samplesPerPixel
        let rowBytes = rep.bytesPerRow
        var nonBackground = 0
        var backgroundPixels = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let offset = y * rowBytes + x * samples
                guard samples >= 3 else { continue }
                let r = CGFloat(data[offset]) / 255
                let g = CGFloat(data[offset + 1]) / 255
                let b = CGFloat(data[offset + 2]) / 255
                let distance = abs(r - background.red)
                    + abs(g - background.green)
                    + abs(b - background.blue)
                if distance > 0.15 {
                    nonBackground += 1
                } else if distance < 0.06 {
                    backgroundPixels += 1
                }
            }
        }
        return PixelCapture(
            nonBackground: nonBackground,
            backgroundPixels: backgroundPixels
        )
    }

    private static func syntheticFrame(text: String) -> TerminalFrame {
        let columns = max(text.count, 1)
        let cells = UnsafeMutablePointer<davinci_cell>.allocate(capacity: columns)
        defer { cells.deallocate() }
        let characters = Array(text)
        for index in 0..<columns {
            var cell = davinci_cell()
            cell.text = index < characters.count
                ? String(characters[index]).unicodeScalars.first!.value
                : 0x20
            cell.fg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.bg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.width = 1
            cells[index] = cell
        }

        var frame = davinci_frame()
        frame.size = MemoryLayout<davinci_frame>.size
        frame.cols = UInt32(columns)
        frame.rows = 1
        frame.row_count = 1
        frame.cursor_col = 0
        frame.cursor_visible = 0
        frame.default_fg = UInt32(DAVINCI_COLOR_DEFAULT)
        frame.default_bg = UInt32(DAVINCI_COLOR_DEFAULT)
        frame.cells = UnsafePointer(cells)
        return TerminalFrame.from(davinciFrame: &frame)
    }

    /// Opt-in probe against the account daemon. It creates its own pane, types
    /// a marker command and checks the resulting mirror, then detaches.
    private static func liveDaemonChecks(_ check: (String, Bool) -> Void) {
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
            let created = try client.request(method: "window.create")
            guard let paneID = created["pane_id"] as? String else {
                check("pane: live daemon creates a pane", false)
                return
            }
            check("pane: live daemon creates a pane", paneID.count == 32)
            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )

            let readyDeadline = Date().addingTimeInterval(3)
            while client.connectionState != 1, Date() < readyDeadline { usleep(20_000) }
            check("pane: live daemon reaches ready", client.connectionState == 1)

            let firstDeadline = Date().addingTimeInterval(3)
            var first: TerminalFrame?
            while first == nil, Date() < firstDeadline {
                first = client.acquireTerminalFrame(streamID: stream)?.0
                if first == nil { usleep(50_000) }
            }
            check("pane: live daemon delivers a frame", first != nil)
            usleep(500_000)

            var echoed = false
            for _ in 0..<3 {
                do {
                    try client.sendText(streamID: stream, text: "echo LIVE_ECHO_OK\r")
                } catch {
                    break
                }
                let echoDeadline = Date().addingTimeInterval(2)
                while !echoed, Date() < echoDeadline {
                    if let frame = client.acquireTerminalFrame(streamID: stream)?.0 {
                        echoed = frame.screenRows.contains { row in
                            row.cells.map(\.text).joined().contains("LIVE_ECHO_OK")
                        }
                    }
                    if !echoed { usleep(100_000) }
                }
                if echoed { break }
                usleep(300_000)
            }
            check("pane: live daemon echoes typed text", echoed)
            try client.detach(streamID: stream)
            if let revision = created["revision"] as? NSNumber {
                _ = try? client.request(
                    method: "pane.close",
                    params: ["pane_id": paneID, "expected_revision": revision.uint64Value]
                )
            }
        } catch {
            check("pane: live daemon probe (\(error))", false)
        }
    }

    private static func frameConversionChecks(_ check: (String, Bool) -> Void) {
        let columns = 5
        let cells = UnsafeMutablePointer<davinci_cell>.allocate(capacity: columns)
        defer { cells.deallocate() }
        for (index, scalar) in "hello".unicodeScalars.enumerated() {
            var cell = davinci_cell()
            cell.text = scalar.value
            cell.fg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.bg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.width = 1
            cells[index] = cell
        }

        var frame = davinci_frame()
        frame.size = MemoryLayout<davinci_frame>.size
        frame.cols = UInt32(columns)
        frame.rows = 1
        frame.row_count = 1
        frame.cursor_col = 4
        frame.cursor_row = 0
        frame.cursor_visible = 1
        frame.cursor_style = 1
        frame.default_fg = 0xFFFFFFFF
        frame.default_bg = 0x00000000
        frame.cells = UnsafePointer(cells)
        frame.grapheme_count = 0
        frame.codepoint_count = 0
        frame.dirty_row_count = 0

        let converted = TerminalFrame.from(davinciFrame: &frame)
        let text = converted.screenRows.first?.cells.compactMap { $0.isContinuation ? nil : $0.text }.joined()
        check("pane: C frame converts to renderer text", text == "hello")
        check("pane: C frame carries the cursor", converted.cursor?.column == 4)

        for (mode, sgr, reports) in [
            (UInt32(0), false, false),
            (UInt32(1), false, true),
            (UInt32(2), false, true),
            (UInt32(3), false, true),
            (UInt32(4), false, true),
            (UInt32(0), true, true),
        ] {
            frame.mouse_tracking_mode = mode
            frame.mouse_sgr_enabled = sgr ? 1 : 0
            let mouseFrame = TerminalFrame.from(davinciFrame: &frame)
            check(
                "pane: frame mouse mode \(mode)/SGR \(sgr) controls reporting",
                mouseFrame.mouseTrackingMode == mode
                    && mouseFrame.mouseSGREnabled == sgr
                    && mouseFrame.mouseReportingEnabled == reports
            )
            let pointerView = TerminalView(frame: .zero)
            pointerView.mouseReportingEnabled = mouseFrame.mouseReportingEnabled
            check(
                "pane: frame mouse mode \(mode)/SGR \(sgr) updates pointer",
                pointerView.cursorRegions().first?.cursor == (reports ? .arrow : .iBeam)
            )
        }

        let renderer = CoreTextTerminalRenderer()
        let plan = renderer.plan(converted, in: CGRect(x: 0, y: 0, width: 120, height: 24))
        check("pane: converted frame draws the prompt row", plan.textRows.first?.hasPrefix("hello") == true)
        check("pane: converted frame keeps a cursor plan", plan.cursor != nil)
    }

    /// Posts the window notifications directly, so the result does not depend
    /// on which app is in front while the checks run.
    private static func focusReportChecks(
        _ pane: TerminalPaneView,
        recorder: InputRecorder,
        _ check: (String, Bool) -> Void
    ) {
        func reports(after count: Int) -> [UInt8] {
            let deadline = Date().addingTimeInterval(2)
            while recorder.orderedPayloads(type: 36).count < count, Date() < deadline {
                usleep(20_000)
            }
            // Leave time for an extra report, which would be a failure.
            usleep(100_000)
            return recorder.orderedPayloads(type: 36).compactMap(\.first)
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = host
        host.addSubview(pane)
        func post(_ name: Notification.Name) {
            NotificationCenter.default.post(name: name, object: window)
        }

        pane.workspacePaneFocusChanged(true)
        post(NSWindow.didBecomeKeyNotification)
        check("pane: focus waits for a live stream", reports(after: 0).isEmpty)
        pane.streamDidBecomeLive()
        check("pane: a live focused pane reports focus", reports(after: 1) == [1])
        post(NSWindow.didResignKeyNotification)
        check("pane: losing the key window reports focus lost", reports(after: 2) == [1, 0])
        post(NSWindow.didResignKeyNotification)
        check("pane: an unchanged state is not repeated", reports(after: 2) == [1, 0])
        post(NSWindow.didBecomeKeyNotification)
        pane.workspacePaneFocusChanged(false)
        check("pane: focusing another pane reports focus lost", reports(after: 4) == [1, 0, 1, 0])
        pane.workspacePaneFocusChanged(true)
        host.isHidden = true
        check("pane: hiding the tab reports focus lost", reports(after: 6) == [1, 0, 1, 0, 1, 0])
        host.isHidden = false
        check("pane: showing the tab reports focus", reports(after: 7) == [1, 0, 1, 0, 1, 0, 1])
        // The daemon rejects other input in the middle of a paste, so a focus
        // change during a chunked paste waits for the last chunk.
        pane.sendPaste(PasteChunk(id: 900, text: "first", isLast: false))
        post(NSWindow.didResignKeyNotification)
        check(
            "pane: focus lost waits for a chunked paste",
            reports(after: 7) == [1, 0, 1, 0, 1, 0, 1]
        )
        pane.sendPaste(PasteChunk(id: 900, text: "last", isLast: true))
        check(
            "pane: the last paste chunk releases the held focus report",
            reports(after: 8) == [1, 0, 1, 0, 1, 0, 1, 0]
        )
        pane.removeFromSuperview()
    }

    private static func liveSocketChecks(_ check: (String, Bool) -> Void) {
        let server: TemporaryDaemon
        do {
            server = try TemporaryDaemon()
        } catch {
            check("pane: temporary daemon starts", false)
            return
        }
        defer { server.stop() }

        let recorder = server.recorder
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: server.path)

            let list = try client.request(method: "window.list")
            let windows = list["windows"] as? [[String: Any]] ?? []
            check("pane: live socket answers window.list", windows.isEmpty)

            let created = try client.request(method: "window.create")
            let paneID = created["pane_id"] as? String ?? ""
            check("pane: live socket creates a pane", paneID.count == 32)

            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )
            check("pane: live socket attach returns a stream", stream != 0)

            let deadline = Date().addingTimeInterval(2)
            while client.connectionState != 1, Date() < deadline {
                usleep(20_000)
            }
            check("pane: live socket reaches ready", client.connectionState == 1)
            usleep(300_000)

            let pane = TerminalPaneView(client: client)
            pane.workspacePanePaperChanged(.systemBlue, bodyAlpha: 0)
            check(
                "pane: the card paper reaches the surface",
                pane.surface.surfaceColor == .systemBlue && pane.surface.backgroundAlpha == 0
            )
            pane.begin(streamID: stream)
            pane.send(.text("echo hi\r"))
            pane.send(.key(TerminalKeyEvent(action: .press, key: 13, text: "")))
            try client.sendPaste(streamID: stream, text: "pasted")

            let inputDeadline = Date().addingTimeInterval(2)
            while recorder.inputCount < 3, Date() < inputDeadline {
                usleep(20_000)
            }
            check("pane: live socket forwards text", recorder.inputType(32))
            check("pane: live socket forwards a key", recorder.inputType(33))
            check("pane: live socket forwards a paste", recorder.inputType(35))
            check("pane: input frames carry the attached stream", recorder.streams.allSatisfy { $0 == 1 })
            check("pane: text frame carries typed bytes", recorder.payload(32).flatMap { String(data: $0, encoding: .utf8) }?.contains("echo hi") == true)
            check("pane: key frame carries the key code", recorder.payload(33)?.count == 20)
            check("pane: paste frame carries the paste bytes", recorder.payload(35)?.suffix(6) == Data("pasted".utf8))

            // A fast burst must reach the socket in the same order with every
            // character present. This is the regression for lossy input.
            let burstStart = recorder.inputCount
            var burst = ""
            for index in 0..<64 {
                let scalar = UnicodeScalar(65 + index % 26)!
                let piece = String(Character(scalar))
                burst += piece
                pane.send(.text(piece))
            }
            pane.send(.key(TerminalKeyEvent(action: .press, key: 58, text: "")))
            let burstDeadline = Date().addingTimeInterval(3)
            while recorder.inputCount < burstStart + 65, Date() < burstDeadline {
                usleep(20_000)
            }
            let burstText = recorder.orderedPayloads(type: 32)
                .dropFirst()
                .compactMap { String(data: $0, encoding: .utf8) }
                .joined()
            check("pane: a fast burst keeps every character", burstText == burst)
            check("pane: a fast burst keeps its order", burstText.hasSuffix(burst))

            focusReportChecks(pane, recorder: recorder, check)

            // The pane view is the one size authority. It measures the exact
            // grid from its drawable bounds and renderer metrics; the host
            // declares that size through the single coalesced writer (proved
            // end to end by the split checks).
            let metrics = pane.surface.renderer.metrics
            pane.frame = NSRect(
                x: 0,
                y: 0,
                width: 100 * metrics.cellWidth,
                height: 30 * metrics.cellHeight
            )
            pane.layoutSubtreeIfNeeded()
            let resized = pane.measuredViewSize()
            check(
                "pane: a resize changes the measured grid authority",
                resized.cols == 100 && resized.rows == 30
            )

            try client.detach(streamID: stream)
            check("pane: live socket detaches", true)
        } catch {
            check("pane: live socket round trip (\(error))", false)
        }
    }
}

@MainActor
private final class ScratchFrameSource: TerminalFrameSource {
    var frame: TerminalFrame
    init(frame: TerminalFrame) { self.frame = frame }
    func acquireFrame() -> TerminalFrame? { frame }
    func releaseFrame() {}
}
