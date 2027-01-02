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
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        _ = wait(3, until: { NSApp.isActive && window.isKeyWindow })

        let savedPointer = CGEvent(source: nil)?.location ?? .zero
        window.toggleFullScreen(nil)
        guard wait(8, until: { window.styleMask.contains(.fullScreen) }) else {
            print("skip: fullscreen: this session did not enter full screen")
            window.orderOut(nil)
            window.close()
            NSApp.setActivationPolicy(previousPolicy)
            return
        }

        if let screen = window.screen, let display = displayBounds(for: screen) {
            movePointer(to: CGPoint(x: display.midX, y: display.midY))
            pump(0.3)
        }

        // The system fades the detached title bar in and out rather than
        // changing its frame, so its CGWindow alpha is the hidden state.
        _ = wait(3, until: { titlebarAlpha(window) == 0 })
        check("fullscreen: the window buttons hide at rest", titlebarAlpha(window) == 0)

        let card = workspace.paneCard(leading)
        let restFrame = card.map { $0.convert($0.bounds, to: workspace) }
        let restHeader = card?.headerFrame.height

        if let screen = window.screen, let display = displayBounds(for: screen) {
            // Leave first, then approach, so the pointer is not already in
            // the reveal zone and AppKit receives a real move into it.
            movePointer(to: CGPoint(x: display.midX, y: display.midY))
            pump(0.3)
            movePointer(to: CGPoint(x: display.midX, y: display.minY + 120))
            pump(0.1)
            movePointer(to: CGPoint(x: display.midX, y: display.minY + 40))
            pump(0.1)
            let target = CGPoint(x: display.midX, y: display.minY + 5)
            movePointer(to: target)
            let revealed = wait(5, until: { (titlebarAlpha(window) ?? 0) >= 0.99 })
            if !revealed, let reason = interference(window, pointer: target) {
                print("skip: fullscreen: pointer reveal not tested, \(reason)")
            } else {
                check("fullscreen: a pointer at the top edge reveals the window buttons", revealed)
                check("fullscreen: the window stays key while the buttons show", window.isKeyWindow)

                let shownFrame = card.map { $0.convert($0.bounds, to: workspace) }
                let shownHeader = card?.headerFrame.height
                check(
                    "fullscreen: the pane layout does not move when the buttons show",
                    restFrame != nil && restFrame == shownFrame && restHeader == shownHeader
                )
                if revealed, let restFrame, let shownFrame, restFrame != shownFrame {
                    print("fullscreen: card moved from \(restFrame) to \(shownFrame)")
                }

                movePointer(to: CGPoint(x: display.midX, y: display.midY))
                pump(0.1)
                movePointer(to: CGPoint(x: display.midX, y: display.midY + 1))
                let hidden = wait(5, until: { titlebarAlpha(window) == 0 })
                check("fullscreen: the window buttons hide after the pointer leaves", hidden)
            }
        } else {
            check("fullscreen: the window has a display to reveal on", false)
        }

        CGWarpMouseCursorPosition(savedPointer)
        window.toggleFullScreen(nil)
        _ = wait(8, until: { !window.styleMask.contains(.fullScreen) })
        window.orderOut(nil)
        window.close()
        NSApp.setActivationPolicy(previousPolicy)
    }

    private static func interference(_ window: NSWindow, pointer target: CGPoint) -> String? {
        if !NSApp.isActive { return "the test app is not the active app" }
        if !window.isKeyWindow { return "the test window is not key" }
        guard let location = CGEvent(source: nil)?.location else {
            return "the pointer location is unavailable"
        }
        if abs(location.x - target.x) > 2 || abs(location.y - target.y) > 2 {
            return "the pointer is not at the top edge (moved by someone, or events are blocked)"
        }
        return nil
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
            if let event = NSApp.nextEvent(
                matching: .any,
                until: Date().addingTimeInterval(0.05),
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
