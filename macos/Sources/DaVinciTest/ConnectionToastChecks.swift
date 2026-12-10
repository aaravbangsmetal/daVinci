import AppKit
import DaVinciKit
import Foundation

/// Checks for the in-window connection toast and the connect flow that shows
/// it. A failed connection must never leave a window behind.
@MainActor
enum ConnectionToastChecks {
    static func run(_ check: (String, Bool) -> Void) {
        appearanceChecks(check)
        layoutChecks(check)
        stateChecks(check)
        stackingChecks(check)
        failureFlowChecks(check)
    }

    private static func appearanceChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }
        let toast = ConnectionToast.showConnecting(host: "build.example", in: window)
        check("toast: connecting shows one toast", ConnectionToast.toasts(in: window).count == 1)
        check(
            "toast: connecting names the host and the action",
            toast.title == "Connecting to build.example\u{2026}"
        )
        check("toast: connecting shows a spinner", toast.showsSpinner)
        check("toast: connecting has no Retry or Close", !toast.showsRetry && !toast.showsClose)
        check(
            "toast: the group is labelled with the title",
            toast.groupAccessibilityLabel == toast.title
        )

        window.contentView?.layoutSubtreeIfNeeded()
        let connectingHeight = toast.visualView.frame.height
        let long = String(repeating: "The connection was refused. ", count: 40)
        let failure = ConnectionToast.showFailure(
            host: "build.example",
            reason: long,
            in: window,
            retry: {}
        )
        window.contentView?.layoutSubtreeIfNeeded()
        check(
            "toast: a failure replaces the connecting toast for the same host",
            ConnectionToast.toasts(in: window).count == 1
                && failure.title == "Can't reach build.example"
                && failure.reason == long
        )
        check(
            "toast: a failure offers Retry and Close",
            failure.showsRetry && failure.showsClose
        )
        check(
            "toast: the buttons are labelled",
            failure.retryAccessibilityLabel == "Retry"
                && failure.closeAccessibilityLabel == "Close"
        )
        check(
            "toast: the width is capped by the token",
            failure.visualView.frame.width <= DesignTokens.Toast.maxWidth + 0.5
                && failure.visualView.frame.width > 0
        )
        check(
            "toast: long text reaches the max width token",
            abs(failure.visualView.frame.width - DesignTokens.Toast.maxWidth) < 0.5
        )
        check(
            "toast: a normal host name is not truncated",
            failure.titleNaturalWidth <= failure.titleFrameWidth + 0.5
        )
        check(
            "toast: the subtitle keeps its full text in the tooltip",
            failure.reason == long
        )
        check(
            "toast: the capsule keeps one height between connecting and failure",
            abs(failure.visualView.frame.height - connectingHeight) < 0.5
                && connectingHeight > 0
        )
        if let content = window.contentView {
            let frame = failure.visualView.frame
            check(
                "toast: equal bottom and trailing insets inside the content",
                abs(frame.maxX - (content.bounds.maxX - DesignTokens.Space.l)) < 0.5
                    && abs(
                        frame.minY
                            - (content.safeAreaInsets.bottom + DesignTokens.Space.l)
                    ) < 0.5
            )
        }
        ConnectionToast.dismiss(host: "build.example", in: window)
        waitUntil { ConnectionToast.toasts(in: window).isEmpty }
    }

    /// A short message sits at the minimum width and a long one grows to the
    /// maximum; a control failure has no action.
    private static func layoutChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }

        let short = ConnectionToast.showFailure(
            title: "A short title",
            reason: "A short reason.",
            actionTitle: nil,
            in: window,
            cause: .control
        )
        window.contentView?.layoutSubtreeIfNeeded()
        check(
            "toast: a short message uses the minimum width",
            abs(short.visualView.frame.width - DesignTokens.Toast.minWidth) < 0.5
        )
        check(
            "toast: a control failure has close but no action",
            short.showsClose && !short.showsRetry
        )

        let long = ConnectionToast.showFailure(
            title: String(repeating: "A much longer title. ", count: 20),
            reason: String(repeating: "A much longer reason. ", count: 30),
            actionTitle: "Try Again",
            in: window,
            cause: .session,
            retry: {}
        )
        window.contentView?.layoutSubtreeIfNeeded()
        check(
            "toast: a long message grows to the maximum width",
            abs(long.visualView.frame.width - DesignTokens.Toast.maxWidth) < 0.5
        )
        check(
            "toast: an action keeps its title",
            long.showsRetry && long.retryTitle == "Try Again"
        )

        let connecting = ConnectionToast.showConnecting(
            title: "Connecting\u{2026}",
            in: window,
            cause: .session
        )
        check(
            "toast: a repeat for the same cause updates in place",
            connecting === long && ConnectionToast.toasts(in: window).count == 2
        )

        ConnectionToast.dismiss(cause: .control, in: window)
        ConnectionToast.dismiss(cause: .session, in: window)
        waitUntil { ConnectionToast.toasts(in: window).isEmpty }
    }

    private static func stateChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }

        var retries = 0
        let failure = ConnectionToast.showFailure(
            host: "web.example",
            reason: "The connection timed out.",
            in: window,
            retry: { retries += 1 }
        )
        check("toast: a failure toast does not auto-dismiss", {
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            return ConnectionToast.toasts(in: window).contains { $0 === failure }
        }())
        failure.performRetry()
        check("toast: Retry runs the same connect again", retries == 1)

        let connecting = ConnectionToast.showConnecting(host: "web.example", in: window)
        check(
            "toast: retrying turns the warning glyph back into a spinner",
            connecting === failure && connecting.showsSpinner
                && !connecting.showsRetry && !connecting.showsClose
        )
        ConnectionToast.dismiss(host: "web.example", in: window)
        waitUntil { ConnectionToast.toasts(in: window).isEmpty }
    }

    private static func stackingChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }
        let hosts = ["one.example", "two.example", "three.example", "four.example"]
        for host in hosts {
            ConnectionToast.showFailure(host: host, reason: "Unreachable.", in: window) {}
        }
        let live = ConnectionToast.toasts(in: window)
        check("toast: at most three toasts stack", live.count == 3)
        check(
            "toast: the oldest toast goes first",
            live.map(\.host) == ["two.example", "three.example", "four.example"]
        )
        for host in hosts {
            ConnectionToast.dismiss(host: host, in: window)
        }
        waitUntil { ConnectionToast.toasts(in: window).isEmpty }
    }

    private static func failureFlowChecks(_ check: (String, Bool) -> Void) {
        let controller = MachineWorkspaceController(version: "test", windowMenu: nil)
        let anchor = anchorWindow()
        controller.adopt(anchor)
        anchor.makeKeyAndOrderFront(nil)
        let before = visibleBoundWindows(controller)
        guard let host = MachineHost(rawValue: "guest;invalid@build-mac.local") else {
            check("toast flow: the test host parses", false)
            anchor.orderOut(nil)
            return
        }

        let window = controller.connect(to: host, from: anchor)
        check(
            "toast flow: the connecting window stays off screen",
            !window.isVisible
        )
        let appeared = waitUntil(timeout: 8) {
            ConnectionToast.toasts(in: anchor).contains {
                $0.host == "build-mac.local" && !$0.isConnecting
            }
        }
        check("toast flow: a failed connection shows a toast in the anchor", appeared)
        if let toast = ConnectionToast.toasts(in: anchor).first {
            check(
                "toast flow: the toast names the host and a real reason",
                toast.title == "Can't reach build-mac.local" && !toast.reason.isEmpty
            )
        }
        check(
            "toast flow: a failed connection opens no window",
            visibleBoundWindows(controller) == before
        )
        check(
            "toast flow: a failed connection is not on screen",
            !window.isVisible
        )
        check(
            "toast flow: the machine reports the failure",
            controller.machinesInOrder.first {
                $0.host == host
            }?.state != .connected
        )
        if let toast = ConnectionToast.toasts(in: anchor).first {
            toast.performRetry()
            check(
                "toast flow: Retry runs the connect again in place",
                toast.isConnecting && ConnectionToast.toasts(in: anchor).count == 1
            )
            _ = waitUntil(timeout: 8) {
                ConnectionToast.toasts(in: anchor).contains {
                    $0.host == "build-mac.local" && !$0.isConnecting
                }
            }
            check(
                "toast flow: the retry fails in the same window without a new one",
                visibleBoundWindows(controller) == before
            )
        }
        ConnectionToast.dismiss(host: "build-mac.local", in: anchor)
        waitUntil { ConnectionToast.toasts(in: anchor).isEmpty }
        anchor.orderOut(nil)
    }

    private static func visibleBoundWindows(_ controller: MachineWorkspaceController) -> Int {
        NSApp.windows.filter {
            $0.isVisible && controller.windowID(for: $0) != nil
        }.count
    }

    private static func anchorWindow() -> NSWindow {
        let window = AppWindow.make(version: "test")
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        return window
    }

    private static func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }
}
