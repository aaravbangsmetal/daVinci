import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum FailureChecks {
    static func run(_ check: (String, Bool) -> Void) {
        stateChecks(check)
        testHookChecks(check)
        DesignRenderChecks.paneTranslucencyChecks(check)
        voiceOverChecks(check)
        overlayChecks(check)
        controllerChecks(check)
        sessionWindowChecks(check)
    }

    private static func stateChecks(_ check: (String, Bool) -> Void) {
        let running = PaneFailureState.running
        check("failure: running has no presentation", running.presentation == .none)
        check("failure: running has no action", running.action == nil)
        check("failure: running shows no text", running.visibleText.isEmpty)

        let exited = PaneFailureState.exited(.exited(code: 0))
        check("failure: exit uses a banner", exited.presentation == .banner)
        check("failure: exit keeps final output visible", exited.presentation.keepsFinalOutputVisible)
        check("failure: exit title", exited.title == "Program exited")
        check("failure: exit status includes the code", exited.detail.contains("code 0"))
        check("failure: exit offers restart", exited.action == .restart)
        check("failure: restart title", exited.actionTitle == "Return to restart")

        let failed = PaneFailureState.exited(.exited(code: 7))
        check("failure: nonzero exit code is shown", failed.detail.contains("7"))

        let signaled = PaneFailureState.exited(.signaled(signal: 15))
        check("failure: signal status is shown", signaled.detail.contains("15"))

        let lost = PaneFailureState.daemonLost
        check("failure: daemon lost fills the pane", lost.presentation == .fullPane)
        check("failure: daemon lost says sessions ended", lost.title == "Sessions ended")
        check("failure: daemon lost offers layout restore", lost.action == .restoreLayout)
        check("failure: restore title", lost.actionTitle == "Restore Layout")

        for state in [exited, failed, signaled, lost] {
            check("failure: \(state.title) never blank", !state.visibleText.isEmpty)
        }
    }

    private static func testHookChecks(_ check: (String, Bool) -> Void) {
        check(
            "hook: force exited reaches the exited state",
            PaneFailureState.testHook(.forceExited(code: 3)) == .exited(.exited(code: 3))
        )
        check(
            "hook: force signal reaches the signaled state",
            PaneFailureState.testHook(.forceSignaled(signal: 9)) == .exited(.signaled(signal: 9))
        )
        check(
            "hook: force daemon lost reaches the lost state",
            PaneFailureState.testHook(.forceDaemonLost) == .daemonLost
        )
        check(
            "hook: reset returns to running",
            PaneFailureState.testHook(.reset) == .running
        )
    }

    private static func voiceOverChecks(_ check: (String, Bool) -> Void) {
        let exited = PaneFailureState.exited(.exited(code: 0))
        let signaled = PaneFailureState.exited(.signaled(signal: 15))
        let lost = PaneFailureState.daemonLost

        for state in [exited, signaled, lost] {
            check("voiceover: \(state.title) has a label", !state.accessibilityLabel.isEmpty)
            check("voiceover: \(state.title) has a value", !state.accessibilityValue.isEmpty)
            check("voiceover: \(state.title) has help", !state.accessibilityHelp.isEmpty)
        }

        check(
            "voiceover: exited and lost have different labels",
            exited.accessibilityLabel != lost.accessibilityLabel
        )
        check(
            "voiceover: restart help names Return",
            exited.accessibilityHelp.localizedCaseInsensitiveContains("return")
        )
        check(
            "voiceover: daemon help names restore",
            lost.accessibilityHelp.localizedCaseInsensitiveContains("restore")
        )
        check(
            "voiceover: running stays silent",
            PaneFailureState.running.accessibilityLabel.isEmpty
                && PaneFailureState.running.accessibilityValue.isEmpty
                && PaneFailureState.running.accessibilityHelp.isEmpty
        )
    }

    private static func overlayChecks(_ check: (String, Bool) -> Void) {
        let overlay = PaneFailureOverlay()
        check("overlay: starts hidden", overlay.isHidden)
        check("overlay: starts without an accessibility element", !overlay.isAccessibilityElement())
        check(
            "overlay: failure uses the system glass",
            DesignRenderChecks.glassProblems(
                in: overlay,
                content: overlay.glassContentView,
                radius: DesignTokens.Radius.overlay
            ).isEmpty
        )
        check(
            "overlay: failure draws no hand-made border",
            DesignRenderChecks.borderProblems(in: overlay).isEmpty
        )

        GlassSurface.forcesFallback = true
        let fallback = TerminalStatusOverlay()
        check(
            "overlay: status fallback is a popover material",
            DesignRenderChecks.glassProblems(
                in: fallback,
                content: fallback.glassContentView,
                radius: DesignTokens.Radius.overlay
            ).isEmpty
        )
        check(
            "overlay: status fallback draws no hand-made border",
            DesignRenderChecks.borderProblems(in: fallback).isEmpty
        )
        GlassSurface.forcesFallback = false

        overlay.apply(.exited(.exited(code: 0)))
        check("overlay: exited becomes visible", !overlay.isHidden)
        check("overlay: exited title text", overlay.titleLabel.stringValue == "Program exited")
        check("overlay: exited status text", overlay.detailLabel.stringValue.contains("code 0"))
        check("overlay: exited button title", overlay.actionButton.title == "Return to restart")
        check("overlay: exited binds Return", overlay.actionButton.keyEquivalent == "\r")
        check("overlay: exited exposes a label", overlay.accessibilityLabel() == "Program exited")
        check("overlay: exited exposes a value", (overlay.accessibilityValue() as? String)?.contains("code 0") == true)
        check("overlay: exited exposes help", overlay.accessibilityHelp()?.isEmpty == false)

        let bounds = NSRect(x: 0, y: 0, width: 800, height: 600)
        check(
            "overlay: exited is a bottom banner",
            overlay.frameForSuperview(bounds: bounds) == NSRect(x: 0, y: 0, width: 800, height: PaneFailureOverlay.bannerHeight)
        )
        check(
            "overlay: banner leaves the output above",
            overlay.frameForSuperview(bounds: bounds).height < bounds.height
        )

        overlay.apply(.daemonLost)
        check("overlay: lost title text", overlay.titleLabel.stringValue == "Sessions ended")
        check("overlay: lost says sessions ended", overlay.detailLabel.stringValue.contains("no longer running"))
        check("overlay: lost button title", overlay.actionButton.title == "Restore Layout")
        check("overlay: lost does not bind Return", overlay.actionButton.keyEquivalent.isEmpty)
        check("overlay: lost exposes a label", overlay.accessibilityLabel() == "Sessions ended")
        check("overlay: lost exposes help", overlay.accessibilityHelp()?.localizedCaseInsensitiveContains("restore") == true)
        check(
            "overlay: lost fills the pane",
            overlay.frameForSuperview(bounds: bounds) == bounds
        )

        overlay.apply(.running)
        check("overlay: running hides again", overlay.isHidden)
        check("overlay: running clears accessibility", !overlay.isAccessibilityElement())
        check("overlay: running clears text", overlay.titleLabel.stringValue.isEmpty && overlay.detailLabel.stringValue.isEmpty)
    }

    /// Closing the last session closes the window and never shows an empty
    /// page. The last frames are not replaced by any window-level surface.
    private static func sessionWindowChecks(_ check: (String, Bool) -> Void) {
        guard let daemon = try? TemporaryDaemon() else {
            check("window empty: the protocol peer starts", false)
            return
        }
        defer { daemon.stop() }
        guard let session = try? TerminalWindowSession(socketPath: daemon.path) else {
            check("window empty: the session allocates", false)
            return
        }
        let window = AppWindow.make(version: "test")
        session.attach(to: window)
        var emptied = false
        session.onWindowEmpty = { emptied = true }
        window.makeKeyAndOrderFront(nil)
        session.start()

        check(
            "window empty: the session reaches its first tab",
            waitUntil { session.isReady && session.tabCount == 1 }
        )
        session.closeSelectedTab()
        check("window empty: the last close reports the empty window", waitUntil { emptied })
        check("window empty: the window closes", !window.isVisible)
        check(
            "window empty: no empty-session page appears",
            !containsLabel("No sessions", in: window.contentView)
        )
    }

    private static func containsLabel(_ text: String, in view: NSView?) -> Bool {
        guard let view else { return false }
        if let label = view as? NSTextField, label.stringValue == text { return true }
        return view.subviews.contains { containsLabel(text, in: $0) }
    }

    private static func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    private static func controllerChecks(_ check: (String, Bool) -> Void) {
        let status = TerminalStatusOverlay()
        check(
            "overlay: status uses the system glass",
            DesignRenderChecks.glassProblems(
                in: status,
                content: status.glassContentView,
                radius: DesignTokens.Radius.overlay
            ).isEmpty
        )
        check(
            "overlay: status draws no hand-made border",
            DesignRenderChecks.borderProblems(in: status).isEmpty
        )

        let controller = PaneFailureController()
        var restarts = 0
        var restores = 0
        controller.onRestart = { restarts += 1 }
        controller.onRestoreLayout = { restores += 1 }

        check("controller: starts running", controller.state == .running)
        check("controller: running hides the overlay", !controller.isFailureVisible && controller.overlay.isHidden)

        controller.applyTestHook(.forceExited(code: 0))
        check("controller: hook shows the exited state", controller.state == .exited(.exited(code: 0)))
        check("controller: exited is visible", controller.isFailureVisible && !controller.overlay.isHidden)
        controller.overlay.actionButton.performClick(nil)
        check("controller: restart action fires", restarts == 1)

        controller.applyTestHook(.forceDaemonLost)
        check("controller: hook shows daemon lost", controller.state == .daemonLost)
        controller.overlay.actionButton.performClick(nil)
        check("controller: restore action fires", restores == 1)

        controller.applyTestHook(.reset)
        check("controller: reset hides the overlay", controller.state == .running && controller.overlay.isHidden)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        controller.install(over: container)
        check("controller: installs above the pane", controller.overlay.superview === container)

        controller.applyTestHook(.forceExited(code: 0))
        container.layoutSubtreeIfNeeded()
        check("controller: banner sits at the bottom", controller.overlay.frame.minY == 0)
        check(
            "controller: banner leaves room for final output",
            controller.overlay.frame.height == PaneFailureOverlay.bannerHeight
                && controller.overlay.frame.height < container.bounds.height
        )

        controller.applyTestHook(.forceDaemonLost)
        container.layoutSubtreeIfNeeded()
        check("controller: lost covers the pane", controller.overlay.frame == container.bounds)

        check(
            "controller: the status overlay uses the system glass",
            DesignRenderChecks.glassProblems(
                in: controller.overlay,
                content: controller.overlay.glassContentView,
                radius: DesignTokens.Radius.overlay
            ).isEmpty
        )
    }
}
