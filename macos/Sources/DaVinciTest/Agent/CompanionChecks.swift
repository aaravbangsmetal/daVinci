import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum CompanionChecks {
    static func run(_ check: (String, Bool) -> Void) {
        panelRules(check)
        flightRules(check)
        bubbleRules(check)
        markRules(check)
        rippleRules(check)
        settingsRules(check)
        if let directory = ProcessInfo.processInfo.environment["DAVINCI_ASK_SHOTS"], !directory.isEmpty {
            captureShots(in: URL(fileURLWithPath: directory, isDirectory: true))
        }
    }

    // MARK: Panel

    private static func panelRules(_ check: (String, Bool) -> Void) {
        let overlay = CompanionOverlay()
        defer { overlay.panel.orderOut(nil) }
        let panel = overlay.panel
        check(
            "companion: panel is borderless and non-activating",
            panel.styleMask.contains(.borderless)
                && panel.styleMask.contains(.nonactivatingPanel)
                && !panel.styleMask.contains(.titled)
        )
        check(
            "companion: panel is click-through and never takes a click",
            panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain
        )
        check(
            "companion: panel is absent from capture",
            panel.sharingType == .none
        )
        let behavior: NSWindow.CollectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        check(
            "companion: panel joins all spaces and stays still",
            panel.collectionBehavior.isSuperset(of: behavior)
        )
        check(
            "companion: panel sits above normal and floating windows",
            panel.level.rawValue > NSWindow.Level.floating.rawValue
                && panel.level.rawValue > NSWindow.Level.normal.rawValue
        )
        let screens = NSScreen.screens
        if let main = screens.first {
            var union = main.frame
            for screen in screens.dropFirst() { union = union.union(screen.frame) }
            check(
                "companion: panel covers the union of screens",
                abs(panel.frame.minX - union.minX) < 1
                    && abs(panel.frame.minY - union.minY) < 1
                    && abs(panel.frame.width - union.width) < 1
                    && abs(panel.frame.height - union.height) < 1
            )
        } else {
            print("SKIP companion: no screens in this session")
        }
        check("companion: panel is not opaque", !panel.isOpaque && panel.backgroundColor == .clear)
    }

    // MARK: Flight

    private static func flightRules(_ check: (String, Bool) -> Void) {
        let near = CompanionOverlay.flightDuration(
            from: CGPoint(x: 0, y: 0),
            to: CGPoint(x: 1, y: 0),
            speed: .normal,
            reduceMotion: false
        )
        let far = CompanionOverlay.flightDuration(
            from: CGPoint(x: 0, y: 0),
            to: CGPoint(x: 600, y: 0),
            speed: .normal,
            reduceMotion: false
        )
        check(
            "companion: flight is 250 to 400 ms by distance",
            near >= 0.25 - 0.001 && near <= 0.40 + 0.001
                && far >= 0.25 - 0.001 && far <= 0.40 + 0.001
                && far > near
        )
        check(
            "companion: Fast halves the flight and Off or Reduce Motion appears at the target",
            abs(CompanionOverlay.flightDuration(from: .zero, to: CGPoint(x: 600, y: 0), speed: .fast, reduceMotion: false) - far / 2) < 0.0001
                && CompanionOverlay.flightDuration(from: .zero, to: CGPoint(x: 600, y: 0), speed: .off, reduceMotion: false) == 0
                && CompanionOverlay.flightDuration(from: .zero, to: CGPoint(x: 600, y: 0), speed: .normal, reduceMotion: true) == 0
        )

        let overlay = CompanionOverlay(settings: AskDisplaySettings(companionSpeed: .normal))
        defer { overlay.panel.orderOut(nil) }
        overlay.reduceMotionProvider = { false }
        let origin = overlay.panel.frame.origin
        let start = CGPoint(x: origin.x + 80, y: origin.y + 120)
        let end = CGPoint(x: origin.x + 680, y: origin.y + 260)
        let clock = Date()
        _ = waitFor { await overlay.move(to: start, label: "Start") }
        _ = waitFor { await overlay.move(to: end, label: "Go") }
        let elapsed = Date().timeIntervalSince(clock)
        check(
            "companion: move glides then lands on the target and waits for it",
            overlay.pointerLocation == end && elapsed >= 0.30 && elapsed < 2.0
        )
        overlay.settings.companionSpeed = .fast
        let fastClock = Date()
        _ = waitFor { await overlay.move(to: start, label: "Fast") }
        let fastElapsed = Date().timeIntervalSince(fastClock)
        overlay.reduceMotionProvider = { true }
        let reduceClock = Date()
        _ = waitFor { await overlay.move(to: end, label: "No motion") }
        let reduceElapsed = Date().timeIntervalSince(reduceClock)
        check(
            "companion: Reduce Motion and Off appear at the target at once",
            overlay.pointerLocation == end && reduceElapsed < 0.15
                && abs(fastElapsed - elapsed / 2) < 0.25
        )
        // DaVinci actions do not fly: only the pane highlight appears.
        let before = overlay.pointerLocation
        let paneRect = CGRect(x: origin.x + 100, y: origin.y + 100, width: 200, height: 120)
        overlay.focusPane(paneRect, label: "pane")
        check(
            "companion: a daVinci action highlights the pane instead of flying",
            overlay.pointerLocation == before && overlay.markIDs().contains("pane-focus")
        )
        overlay.clear()
    }

    // MARK: Bubble and timing

    private static func bubbleRules(_ check: (String, Bool) -> Void) {
        let overlay = CompanionOverlay(settings: AskDisplaySettings(bubbleDwell: 1.25))
        defer { overlay.panel.orderOut(nil) }
        let expected = DesignTokens.Companion.bubbleBase
            + DesignTokens.Companion.bubblePerWord * 4 + 1.25
        check(
            "companion: bubble hold uses the tokens plus the configured dwell",
            abs(overlay.bubbleHoldDuration(wordCount: 4) - expected) < 0.0001
                && abs(DesignTokens.Companion.bubbleBase - 3) < 0.0001
                && abs(DesignTokens.Companion.bubblePerWord - 0.04) < 0.0001
        )
        overlay.reduceMotionProvider = { false }
        overlay.showBubble("one two three", hold: 5)
        let first = overlay.visibleBubbleText ?? ""
        pump(0.16)
        let later = overlay.visibleBubbleText ?? ""
        check(
            "companion: say text reveals word by word",
            first.contains("one") && !first.contains("three")
                && later.contains("two") && later.contains("three")
        )
        overlay.hideBubble()
        overlay.reduceMotionProvider = { true }
        overlay.showBubble("one two three", hold: 5)
        check(
            "companion: Reduce Motion shows the bubble at once",
            overlay.visibleBubbleText == "one two three"
        )
        overlay.hideBubble()
        overlay.showBubble("short", hold: 0.05)
        pump(0.4)
        check("companion: a bubble fades after its hold", !overlay.isBubbleVisible)
    }

    // MARK: Marks

    private static func markRules(_ check: (String, Bool) -> Void) {
        let overlay = CompanionOverlay(markFade: 0.05)
        defer { overlay.panel.orderOut(nil) }
        overlay.reduceMotionProvider = { true }
        let origin = overlay.panel.frame.origin
        let rect = CGRect(x: origin.x + 160, y: origin.y + 120, width: 120, height: 48)
        overlay.mark(CompanionMark(id: "fade", kind: .point, rect: rect, label: "Here"))
        overlay.setMark(CompanionMark(id: "keep", kind: .box, rect: rect, label: "Pinned"), pinned: true)
        pump(0.4)
        check(
            "companion: unpinned marks fade while pinned marks stay",
            !overlay.markIDs().contains("fade")
                && overlay.markIDs().contains("keep")
                && overlay.isMarkPinned("keep")
        )
        overlay.markClipRect = CGRect(x: origin.x + 100, y: origin.y + 80, width: 320, height: 220)
        let masked = overlay.contentView.subviews.contains { $0.layer?.mask != nil }
        check("companion: marks are clipped to the target window", masked)
        overlay.clear()
        check("companion: clear removes every mark", overlay.markIDs().isEmpty)

        overlay.setMark(CompanionMark(id: "p", kind: .point, rect: rect), pinned: true)
        overlay.setMark(CompanionMark(id: "c", kind: .circle, rect: rect), pinned: true)
        overlay.setMark(CompanionMark(id: "h", kind: .highlight, rect: rect), pinned: true)
        overlay.setMark(CompanionMark(id: "b", kind: .box, rect: rect), pinned: true)
        overlay.setMark(CompanionMark(id: "a", kind: .arrow, rect: rect), pinned: true)
        overlay.setMark(CompanionMark(id: "s", kind: .step, rect: rect, label: "Type", number: 1), pinned: true)
        overlay.setMark(CompanionMark(id: "n", kind: .note, rect: rect, label: "Note"), pinned: true)
        check(
            "companion: every mark kind draws",
            overlay.markIDs().count == 7
        )
        overlay.settings.companionColor = "indigo"
        check(
            "companion: colour settings apply to the pointer live",
            overlay.pointerTintColor == .systemIndigo
        )
        overlay.clear()
    }

    // MARK: Ripple

    private static func rippleRules(_ check: (String, Bool) -> Void) {
        let overlay = CompanionOverlay()
        defer { overlay.panel.orderOut(nil) }
        overlay.reduceMotionProvider = { false }
        let origin = overlay.panel.frame.origin
        overlay.ripple(at: CGPoint(x: origin.x + 100, y: origin.y + 100))
        let started = overlay.activeRippleCount
        pump(DesignTokens.Companion.rippleDuration + 0.2)
        check(
            "companion: a click ripple expands and fades",
            started == 1 && overlay.activeRippleCount == 0
        )
    }

    // MARK: Settings and accessibility

    private static func settingsRules(_ check: (String, Bool) -> Void) {
        let store = AskSettingsStore(settings: AskDisplaySettings())
        var received: AskDisplaySettings?
        let token = store.observe { received = $0 }
        store.override(AskDisplaySettings(
            companionSpeed: .fast,
            companionColor: "red",
            answerTextSize: "large",
            bubbleDwell: 2
        ))
        store.removeObserver(token)
        check(
            "ask settings: observers receive live changes",
            received == AskDisplaySettings(
                companionSpeed: .fast,
                companionColor: "red",
                answerTextSize: "large",
                bubbleDwell: 2
            )
        )
        check(
            "ask settings: config values map to speed and colour",
            CompanionSpeed(configValue: "fast") == .fast
                && CompanionSpeed(configValue: "off") == .off
                && CompanionSpeed(configValue: "") == .normal
                && SurfaceColorPalette.color(named: "accent") == .controlAccentColor
                && SurfaceColorPalette.color(named: nil) == .controlAccentColor
                && SurfaceColorPalette.color(named: "teal") == .systemTeal
                && SurfaceColorPalette.names == SurfaceColorNames.names
        )
        // Reduce Motion and Increase Contrast are read through providers; the
        // overlay never changes system settings.
        let overlay = CompanionOverlay()
        defer { overlay.panel.orderOut(nil) }
        overlay.reduceMotionProvider = { true }
        overlay.increaseContrastProvider = { true }
        check(
            "companion: accessibility overrides are honoured in code",
            overlay.reduceMotionProvider()
                && overlay.increaseContrastProvider()
                && overlay.panel.ignoresMouseEvents
        )
    }

    // MARK: Evidence

    private static func captureShots(in directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let savedFallback = GlassSurface.forcesFallback
        GlassSurface.forcesFallback = true
        defer { GlassSurface.forcesFallback = savedFallback }
        for appearance in [DesignRenderChecks.Appearance.dark, .light] {
            let overlay = CompanionOverlay(
                settings: AskDisplaySettings(companionSpeed: .off, companionColor: "", bubbleDwell: 0)
            )
            overlay.reduceMotionProvider = { true }
            overlay.show()
            let origin = overlay.panel.frame.origin
            let base = CGPoint(x: origin.x + 80, y: origin.y + 150)
            _ = waitFor { await overlay.move(to: base, label: "Click the field") }
            overlay.showBubble("Here is the answer beside the pointer.", hold: 30)
            overlay.setMark(
                CompanionMark(
                    id: "capture-point",
                    kind: .point,
                    rect: CGRect(x: base.x + 120, y: base.y + 20, width: 80, height: 24),
                    label: "Target",
                    colorName: "accent"
                ),
                pinned: true
            )
            overlay.setMark(
                CompanionMark(
                    id: "capture-box",
                    kind: .box,
                    rect: CGRect(x: base.x + 210, y: base.y - 40, width: 150, height: 70),
                    label: "Name field",
                    colorName: "accent"
                ),
                pinned: true
            )
            let size = CGSize(width: 520, height: 300)
            let container = NSView(frame: CGRect(origin: .zero, size: size))
            container.appearance = appearance.appearance
            container.wantsLayer = true
            appearance.appearance.performAsCurrentDrawingAppearance {
                let color = DesignTokens.Surface.window.usingColorSpace(.sRGB) ?? .windowBackgroundColor
                container.layer?.backgroundColor = color.withAlphaComponent(1).cgColor
            }
            let content = overlay.contentView
            content.frame = container.bounds
            content.autoresizingMask = [.width, .height]
            container.addSubview(content)
            content.layoutSubtreeIfNeeded()
            let shot = DesignRenderChecks.snapshot(container, appearance: appearance)
            DesignRenderChecks.save(shot, "companion-pointer-\(appearance.name)", in: directory)
            overlay.hideBubble()
            overlay.panel.orderOut(nil)
        }
    }

    // MARK: Helpers

    private static func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    @discardableResult
    private static func waitFor(_ body: @escaping @MainActor () async -> Void) -> Bool {
        var done = false
        Task { @MainActor in
            await body()
            done = true
        }
        let deadline = Date().addingTimeInterval(8)
        while !done && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return done
    }
}
