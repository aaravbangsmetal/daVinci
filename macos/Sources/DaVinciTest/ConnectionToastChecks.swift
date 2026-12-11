import AppKit
@testable import DaVinciKit
import Foundation

/// Checks for the in-window connection toast and the connect flow that shows
/// it. A failed connection must never leave a window behind.
@MainActor
enum ConnectionToastChecks {
    /// The standard remote failure the daemon reports when SSH cannot start.
    private static let standardReason =
        "The SSH connection could not be started. Check the host, the user name and Remote Login."

    static func run(_ check: (String, Bool) -> Void) {
        appearanceChecks(check)
        layoutChecks(check)
        heightChecks(check)
        controlChecks(check)
        keyboardChecks(check)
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
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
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
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
    }

    /// The toast reserves the title and two detail lines at their measured
    /// heights. The standard host error must read in full; a longer message
    /// may truncate only on its second line.
    private static func heightChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }

        let toast = ConnectionToast.showFailure(
            host: "build.example",
            reason: standardReason,
            in: window,
            retry: {}
        )
        window.contentView?.layoutSubtreeIfNeeded()

        let title = toast.titleView
        let reason = toast.reasonView
        let textWidth = reason.alignmentRect(forFrame: reason.bounds).width
        let neededHeight = measuredReasonHeight(standardReason, width: textWidth)
        let lineHeight = measuredReasonHeight("A", width: textWidth)
        let titleHeight = title.frame.height
        let insets = DesignTokens.Space.m * 2

        check(
            "toast: the message needs two lines at the toast width",
            neededHeight > lineHeight * 1.5 && neededHeight <= lineHeight * 2.5
        )
        check(
            "toast: the reserved height fits the title and two-line message",
            toast.visualView.frame.height + 0.5
                >= insets + titleHeight + DesignTokens.Space.xxs + neededHeight
        )
        check(
            "toast: the glass keeps the measured reserved height",
            abs(toast.visualView.frame.height - toast.reservedContentHeight) < 0.5
        )
        check(
            "toast: the standard host error is not truncated",
            reason.frame.height + 0.5 >= neededHeight
        )

        let longer = ConnectionToast.showFailure(
            host: "long.example",
            reason: String(repeating: standardReason + " ", count: 8),
            in: window,
            retry: {}
        )
        window.contentView?.layoutSubtreeIfNeeded()
        check(
            "toast: a longer message grows no taller and stops at the second line",
            abs(longer.visualView.frame.height - toast.visualView.frame.height) < 0.5
                && longer.reasonView.frame.height <= lineHeight * 2 + 0.5
        )

        ConnectionToast.dismiss(host: "build.example", in: window)
        ConnectionToast.dismiss(host: "long.example", in: window)
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
    }

    /// Retry and Close are real buttons: a click at each centre hit-tests to
    /// the button, invoking that view runs its action, and the cursor over
    /// both is the pointing hand. The message never covers either frame and
    /// keeps the arrow instead of the terminal's I-beam.
    private static func controlChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }
        var retries = 0
        let toast = ConnectionToast.showFailure(
            host: "build.example",
            reason: standardReason,
            in: window,
            retry: { retries += 1 }
        )
        window.contentView?.layoutSubtreeIfNeeded()
        // The entry fade ends before a pointer can use the toast.
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        window.contentView?.layoutSubtreeIfNeeded()

        let retry = toast.retryButtonView
        let close = toast.closeButtonView
        check(
            "toast: Retry is a button with a target and action",
            retry.target != nil && retry.action != nil
        )
        check(
            "toast: Close is a button with a target and action",
            close.target != nil && close.action != nil
        )

        guard let content = window.contentView else {
            check("toast: the window has a content view", false)
            return
        }
        let retryHit = content.hitTest(centre(retry, in: content))
        let closeHit = content.hitTest(centre(close, in: content))
        check(
            "toast: a click at the Retry centre hit-tests to Retry",
            retryHit === retry
        )
        check(
            "toast: a click at the Close centre hit-tests to Close",
            closeHit === close
        )

        let glass = toast.visualView
        // Compare the labels' and controls' alignment rects, which are the
        // areas they draw and act in, not the cell's transparent padding.
        let messageFrame = alignmentRect(of: toast.reasonView, in: glass)
        let retryFrame = alignmentRect(of: retry, in: glass)
        let closeFrame = alignmentRect(of: close, in: glass)
        check(
            "toast: the message never covers a control",
            !messageFrame.intersects(retryFrame) && !messageFrame.intersects(closeFrame)
        )
        check(
            "toast: the glass installs a cursor-update area",
            glass.trackingAreas.contains { $0.options.contains(.cursorUpdate) }
        )
        let retryCentre = retry.convert(
            NSPoint(x: retry.bounds.midX, y: retry.bounds.midY),
            to: glass
        )
        let closeCentre = close.convert(
            NSPoint(x: close.bounds.midX, y: close.bounds.midY),
            to: glass
        )
        let messageCentre = toast.reasonView.convert(
            NSPoint(x: toast.reasonView.bounds.midX, y: toast.reasonView.bounds.midY),
            to: glass
        )
        check(
            "toast: Retry takes the pointing-hand cursor",
            toast.cursor(at: retryCentre) === NSCursor.pointingHand
        )
        check(
            "toast: Close takes the pointing-hand cursor",
            toast.cursor(at: closeCentre) === NSCursor.pointingHand
        )
        check(
            "toast: the message takes the arrow, not an I-beam",
            toast.cursor(at: messageCentre) === NSCursor.arrow
        )

        (retryHit as? NSButton)?.performClick(nil)
        check("toast: invoking the hit Retry runs its action", retries == 1)

        (closeHit as? NSButton)?.performClick(nil)
        check(
            "toast: invoking the hit Close dismisses the toast",
            waitUntil { ConnectionToast.toasts(in: window).isEmpty }
        )
    }

    /// Return runs Retry and Escape closes while keyboard focus is inside the
    /// toast; with focus outside, the terminal keeps both keys.
    private static func keyboardChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }
        var retries = 0
        let toast = ConnectionToast.showFailure(
            host: "build.example",
            reason: standardReason,
            in: window,
            retry: { retries += 1 }
        )
        window.contentView?.layoutSubtreeIfNeeded()

        check(
            "toast: Return belongs to the terminal while the toast is unfocused",
            !toast.handleKey(keyCode: 36, modifiers: [])
        )

        let focused = window.makeFirstResponder(toast.retryButtonView)
        check(
            "toast: a control takes keyboard focus",
            focused && toast.holdsKeyboardFocus
        )
        check(
            "toast: Return runs Retry while the toast is focused",
            toast.handleKey(keyCode: 36, modifiers: []) && retries == 1
        )
        check(
            "toast: Escape closes while the toast is focused",
            toast.handleKey(keyCode: 53, modifiers: [])
                && waitUntil { ConnectionToast.toasts(in: window).isEmpty }
        )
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
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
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
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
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
        _ = waitUntil { ConnectionToast.toasts(in: anchor).isEmpty }
        anchor.orderOut(nil)
    }

    private static func visibleBoundWindows(_ controller: MachineWorkspaceController) -> Int {
        NSApp.windows.filter {
            $0.isVisible && controller.windowID(for: $0) != nil
        }.count
    }

    private static func alignmentRect(of view: NSView, in ancestor: NSView) -> NSRect {
        let rect = view.alignmentRect(forFrame: view.bounds)
        return view.convert(rect, to: ancestor)
    }

    private static func measuredReasonHeight(_ text: String, width: CGFloat) -> CGFloat {
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: DesignTokens.Font.callout]
        )
        return ceil(rect.height)
    }

    private static func centre(_ view: NSView, in ancestor: NSView) -> NSPoint {
        view.convert(
            NSPoint(x: view.bounds.midX, y: view.bounds.midY),
            to: ancestor
        )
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
