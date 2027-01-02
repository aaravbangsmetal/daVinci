import AppKit
import CoreGraphics
import DaVinciKit
@testable import Workspace

/// Full screen must behave like the system: AppKit's standard window buttons
/// are gone at rest, fade in when the pointer reaches the top edge, and fade
/// out when it leaves. The app hides only its own empty toolbar; it never
/// touches a standard button.
@MainActor
enum FullScreenTitlebarChecks {
    static func run(_ check: (String, Bool) -> Void) {
        toolbarChecks(check)
        liveFullScreenChecks(check)
    }

    /// The controller hides the window's toolbar in full screen and restores
    /// its previous visibility on exit, with no toolbar change in windowed
    /// sessions.
    private static func toolbarChecks(_ check: (String, Bool) -> Void) {
        let window = AppWindow.make(version: "test")
        guard let toolbar = window.toolbar else {
            check("fullscreen: the window has the unified toolbar", false)
            window.close()
            return
        }
        check(
            "fullscreen: the window has the unified toolbar",
            window.toolbarStyle == .unified
        )

        NotificationCenter.default.post(
            name: NSWindow.didEnterFullScreenNotification,
            object: window
        )
        check("fullscreen: entering full screen hides the toolbar", !toolbar.isVisible)

        NotificationCenter.default.post(
            name: NSWindow.didExitFullScreenNotification,
            object: window
        )
        check("fullscreen: leaving full screen restores the toolbar", toolbar.isVisible)

        let plain = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let controller = FullScreenTitlebar(window: plain)
        NotificationCenter.default.post(
            name: NSWindow.didEnterFullScreenNotification,
            object: plain
        )
        NotificationCenter.default.post(
            name: NSWindow.didExitFullScreenNotification,
            object: plain
        )
        withExtendedLifetime(controller) {}
        check("fullscreen: a window without a toolbar is unaffected", plain.toolbar == nil)

        plain.close()
        window.close()
    }

    /// A real full-screen transition, with the real standard buttons. The
    /// check is skipped when the session has no window server space to enter.
    private static func liveFullScreenChecks(_ check: (String, Bool) -> Void) {
        guard NSScreen.main != nil else {
            print("skip: fullscreen: no screen to enter full screen on")
            return
        }

        // The test binary has never finished launching, so AppKit will not
        // make its window key or run the full-screen transition. Finish the
        // launch once; the rest of the suite has already run.
        if !NSApp.isRunning {
            NSApp.finishLaunching()
        }
        let previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)

        let leading = WorkspaceID(high: 0, low: 41)
        let right = WorkspaceID(high: 0, low: 42)
        var layout = SplitLayout(pane: leading)
        _ = try? layout.split(
            leading,
            direction: .right,
            newPane: right,
            splitID: WorkspaceID(high: 0, low: 101)
        )
        let window = AppWindow.make(version: "test")
        let transition = TransitionObserver(window: window)
        var movedPointer = false
        var savedPointer: CGPoint?
        defer {
            if movedPointer, let savedPointer {
                warpPointer(to: savedPointer)
            }
            if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
                let exited = wait(8, until: {
                    transition.didExitFullScreen && !window.styleMask.contains(.fullScreen)
                })
                if !exited {
                    print(
                        "fullscreen: warning: window did not finish exiting full screen during cleanup "
                            + "(\(windowStateSummary(window)))"
                    )
                }
            }
            NotificationCenter.default.removeObserver(transition)
            window.orderOut(nil)
            window.close()
            NSApp.setActivationPolicy(previousPolicy)
        }

        let workspace = SplitWorkspaceView(
            frame: NSRect(x: 0, y: 0, width: 1000, height: 600),
            splitLayout: layout
        )
        workspace.cardStyle = .standard
        workspace.headerProvider = { _ in
            WorkspacePaneHeader(title: "test", subtitle: "~")
        }
        for pane in layout.paneIDs {
            workspace.setContentView(NSView(), for: pane)
        }
        window.contentView = workspace
        window.setContentSize(NSSize(width: 1000, height: 600))
        window.center()

        guard ensureActiveAndKey(window) else {
            print(
                "skip: fullscreen: window did not become active and key before entering full screen "
                    + "(\(windowStateSummary(window)))"
            )
            return
        }

        window.toggleFullScreen(nil)
        guard wait(8, until: {
            transition.didEnterFullScreen && window.styleMask.contains(.fullScreen)
        }) else {
            print("skip: fullscreen: this session did not enter full screen")
            return
        }

        guard ensureActiveAndKey(window) else {
            print(
                "skip: fullscreen: window did not become active and key after entering full screen "
                    + "(\(windowStateSummary(window)))"
            )
            return
        }

        guard let screen = window.screen, let display = displayBounds(for: screen) else {
            check("fullscreen: the window has a display to reveal on", false)
            return
        }

        // Move away first and confirm the pointer has left the top edge, so
        // neither the rest check nor the reveal starts inside the reveal zone.
        savedPointer = pointerLocation()
        movedPointer = true
        let away = CGPoint(x: display.midX, y: display.midY)
        let leftBeforeRest = moveAwayFromRevealZone(to: away, display: display)
        check("fullscreen: the pointer leaves the reveal zone before rest", leftBeforeRest)
        if !leftBeforeRest {
            print(
                "fullscreen: pointer stayed at \(describePointer()) "
                    + "(expected y >= \(display.minY + 120))"
            )
        }

        // The system fades the detached title bar in and out rather than
        // changing its frame, so its CGWindow alpha is the hidden state.
        let hiddenAtRest = wait(3, until: { titlebarAlpha(window) == 0 })
        check("fullscreen: the window buttons hide at rest", hiddenAtRest)
        if !hiddenAtRest {
            print("fullscreen: hide-at-rest failed (\(revealDiagnostics(window)))")
        }

        let card = workspace.paneCard(leading)
        let restFrame = card.map { $0.convert($0.bounds, to: workspace) }
        let restHeader = card?.headerFrame.height

        guard ensureActiveAndKey(window) else {
            print(
                "skip: fullscreen: window did not remain active and key before pointer reveal "
                    + "(\(windowStateSummary(window)))"
            )
            return
        }

        // Ensure the pointer is still outside the reveal zone right before
        // approaching, in case another process moved it during the rest check.
        if let location = pointerLocation(), location.y < display.minY + 120 {
            let clearedAgain = moveAwayFromRevealZone(to: away, display: display)
            check("fullscreen: the pointer stays outside the reveal zone before approach", clearedAgain)
            if !clearedAgain {
                print(
                    "fullscreen: pointer stayed at \(describePointer()) "
                        + "(expected y >= \(display.minY + 120))"
                )
            }
        }

        // Approach from below the reveal zone so AppKit receives a real move into it.
        var approachDelivered = true
        for point in [
            CGPoint(x: display.midX, y: display.minY + 120),
            CGPoint(x: display.midX, y: display.minY + 40),
            CGPoint(x: display.midX, y: display.minY + 5),
        ] {
            movePointer(to: point)
            if !wait(0.5, until: { pointerIsNear(point, tolerance: 10) }) {
                approachDelivered = false
                print("fullscreen: pointer did not reach \(point) (actual \(describePointer()))")
            }
        }
        check("fullscreen: the pointer reaches the top edge", approachDelivered)
        let revealed = wait(5, until: { (titlebarAlpha(window) ?? 0) >= 0.99 })
        check("fullscreen: a pointer at the top edge reveals the window buttons", revealed)
        if !revealed {
            print("fullscreen: reveal failed (\(revealDiagnostics(window)))")
        }
        let stayedKey = window.isKeyWindow
        check("fullscreen: the window stays key while the buttons show", stayedKey)
        if !stayedKey {
            print("fullscreen: lost key while buttons shown (\(revealDiagnostics(window)))")
        }

        let shownFrame = card.map { $0.convert($0.bounds, to: workspace) }
        let shownHeader = card?.headerFrame.height
        check(
            "fullscreen: the pane layout does not move when the buttons show",
            restFrame != nil && restFrame == shownFrame && restHeader == shownHeader
        )
        if revealed, let restFrame, let shownFrame, restFrame != shownFrame {
            print("fullscreen: card moved from \(restFrame) to \(shownFrame)")
        }

        movePointer(to: away)
        let movedAwayToHide = wait(0.5, until: {
            guard let location = pointerLocation() else { return false }
            return location.y >= display.minY + 120
        })
        check("fullscreen: the pointer leaves the reveal zone after reveal", movedAwayToHide)
        if !movedAwayToHide {
            print(
                "fullscreen: pointer did not leave reveal zone to hide "
                    + "(actual \(describePointer()), expected y >= \(display.minY + 120))"
            )
        }
        movePointer(to: CGPoint(x: display.midX, y: display.midY + 1))
        let hidden = wait(5, until: { titlebarAlpha(window) == 0 })
        check("fullscreen: the window buttons hide after the pointer leaves", hidden)
        if !hidden {
            print("fullscreen: hide-after-leave failed (\(revealDiagnostics(window)))")
        }
    }

    @MainActor
    private final class TransitionObserver: NSObject {
        var didEnterFullScreen = false
        var didExitFullScreen = false

        init(window: NSWindow) {
            super.init()
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(handleEnter(_:)),
                name: NSWindow.didEnterFullScreenNotification,
                object: window
            )
            center.addObserver(
                self,
                selector: #selector(handleExit(_:)),
                name: NSWindow.didExitFullScreenNotification,
                object: window
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func handleEnter(_ note: Notification) {
            didEnterFullScreen = true
        }

        @objc private func handleExit(_ note: Notification) {
            didExitFullScreen = true
        }
    }

    private static func ensureActiveAndKey(_ window: NSWindow, timeout: TimeInterval = 3) -> Bool {
        if NSApp.isActive && window.isKeyWindow && window.isOnActiveSpace {
            return true
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return wait(timeout, until: {
            NSApp.isActive && window.isKeyWindow && window.isOnActiveSpace
        })
    }

    private static func windowStateSummary(_ window: NSWindow) -> String {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
        return "active=\(NSApp.isActive), key=\(window.isKeyWindow), "
            + "onActiveSpace=\(window.isOnActiveSpace), "
            + "fullScreen=\(window.styleMask.contains(.fullScreen)), front=\(front)"
    }

    private static func revealDiagnostics(_ window: NSWindow) -> String {
        let alpha = titlebarAlpha(window).map { String(format: "%.3f", $0) } ?? "nil"
        let toolbarVisible = window.toolbar.map { String($0.isVisible) } ?? "nil"
        return "\(windowStateSummary(window)), toolbarVisible=\(toolbarVisible), "
            + "alpha=\(alpha), pointer=\(describePointer())"
    }

    private static func describePointer() -> String {
        guard let location = pointerLocation() else { return "nil" }
        return String(format: "(%.1f, %.1f)", location.x, location.y)
    }

    /// The alpha WindowServer composites for the detached full-screen title
    /// bar. Zero means AppKit has it hidden at rest.
    private static func titlebarAlpha(_ window: NSWindow) -> Double? {
        guard let button = window.standardWindowButton(.closeButton),
              let titlebar = button.window
        else { return nil }
        if titlebar === window {
            return window.alphaValue
        }
        let number = titlebar.windowNumber
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
            as? [[String: Any]]
        else { return nil }
        for info in list where (info[kCGWindowNumber as String] as? Int) == number {
            return info[kCGWindowAlpha as String] as? Double
        }
        return 0
    }

    private static func displayBounds(for screen: NSScreen) -> CGRect? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
            as? NSNumber
        else { return nil }
        return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
    }

    private static func pointerLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    private static func pointerIsNear(_ target: CGPoint, tolerance: CGFloat) -> Bool {
        guard let location = pointerLocation() else { return false }
        return abs(location.x - target.x) <= tolerance
            && abs(location.y - target.y) <= tolerance
    }

    private static func warpPointer(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private static func moveAwayFromRevealZone(to point: CGPoint, display: CGRect) -> Bool {
        warpPointer(to: point)
        movePointer(to: point)
        return wait(1, until: {
            guard let location = pointerLocation() else { return false }
            return location.y >= display.minY + 120
        })
    }

    private static func movePointer(to point: CGPoint) {
        CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        )?.post(tap: .cghidEventTap)
    }

    /// Service AppKit's queue. A plain `RunLoop` pump does not send events to
    /// the application, so the full-screen title bar never sees the pointer.
    private static func pump(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            if let event = NSApp.nextEvent(
                matching: .any,
                until: Date().addingTimeInterval(min(0.05, remaining)),
                inMode: .default,
                dequeue: true
            ) {
                NSApp.sendEvent(event)
            }
        }
    }

    @discardableResult
    private static func wait(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            pump(0.05)
        }
        return condition()
    }
}
