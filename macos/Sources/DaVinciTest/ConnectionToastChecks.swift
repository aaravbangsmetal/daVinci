import AppKit
@testable import DaVinciKit
import Foundation
import TerminalView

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
        terminalCoverChecks(check)
        keyboardChecks(check)
        stateChecks(check)
        stackingChecks(check)
        failureFlowChecks(check)
        remoteDropChecks(check)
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

    /// The toast is the title over one detail line at their measured
    /// heights. A detail longer than the line truncates at its tail and keeps
    /// its full text in the tooltip and the accessibility value.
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
        let lineHeight = measuredReasonHeight("A", width: textWidth)
        let insets = DesignTokens.Space.m * 2

        check(
            "toast: the detail is one line that truncates at its tail",
            reason.maximumNumberOfLines == 1
                && reason.usesSingleLineMode
                && reason.lineBreakMode == .byTruncatingTail
                && reason.frame.height <= lineHeight + 0.5
        )
        check(
            "toast: the title is one line",
            title.maximumNumberOfLines == 1
        )
        check(
            "toast: the height fits the title and one detail line",
            abs(
                toast.visualView.frame.height
                    - (insets + title.frame.height + DesignTokens.Space.xxs + reason.frame.height)
            ) < 1
        )
        check(
            "toast: the glass keeps the measured reserved height",
            abs(toast.visualView.frame.height - toast.reservedContentHeight) < 0.5
        )
        check(
            "toast: the full detail stays in the tooltip and accessibility value",
            reason.toolTip == standardReason
                && reason.accessibilityValue() == standardReason
        )

        ConnectionToast.dismiss(host: "build.example", in: window)
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
    }

    /// Retry and Close are real buttons: a click at each centre hit-tests to
    /// the button and invoking that view runs its action. The message never
    /// covers either frame, and the capsule keeps the arrow.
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
        let messageCentre = toast.reasonView.convert(
            NSPoint(x: toast.reasonView.bounds.midX, y: toast.reasonView.bounds.midY),
            to: glass
        )
        let retryCentre = retry.convert(
            NSPoint(x: retry.bounds.midX, y: retry.bounds.midY),
            to: glass
        )
        check(
            "toast: the capsule, controls included, takes the arrow",
            toast.cursor(at: messageCentre) === NSCursor.arrow
                && toast.cursor(at: retryCentre) === NSCursor.arrow
        )

        (retryHit as? NSButton)?.performClick(nil)
        check("toast: invoking the hit Retry runs its action", retries == 1)

        (closeHit as? NSButton)?.performClick(nil)
        check(
            "toast: invoking the hit Close dismisses the toast",
            waitUntil { ConnectionToast.toasts(in: window).isEmpty }
        )
    }

    /// Over a terminal, the toast owns its rect: the window's own hit test
    /// at each button centre finds the button, and the terminal's I-beam
    /// cursor rects leave the capsule out so the arrow is never overridden.
    private static func terminalCoverChecks(_ check: (String, Bool) -> Void) {
        let window = anchorWindow()
        defer { window.orderOut(nil) }
        guard let content = window.contentView else {
            check("toast cover: the window has a content view", false)
            return
        }
        let terminal = TerminalView(frame: content.bounds)
        terminal.autoresizingMask = [.width, .height]
        content.addSubview(terminal)
        let toast = ConnectionToast.showFailure(
            host: "build.example",
            reason: standardReason,
            in: window,
            retry: {}
        )
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        content.layoutSubtreeIfNeeded()

        // The frame view is what NSWindow hit-tests for a click; its frame
        // sits at the window origin, so window coordinates are its own.
        let root = content.superview ?? content
        let retry = toast.retryButtonView
        let close = toast.closeButtonView
        check(
            "toast cover: the window's hit test at Retry finds Retry over a terminal",
            root.hitTest(centre(retry, in: nil)) === retry
        )
        check(
            "toast cover: the window's hit test at Close finds Close over a terminal",
            root.hitTest(centre(close, in: nil)) === close
        )

        let capsule = toast.visualView.convert(toast.visualView.bounds, to: terminal)
        let regions = terminal.installedCursorRegions()
        check(
            "toast cover: the terminal's I-beam rects leave the capsule out",
            !regions.isEmpty
                && regions.allSatisfy { !$0.rect.intersects(capsule.insetBy(dx: 0.5, dy: 0.5)) }
        )
        check(
            "toast cover: the terminal keeps its I-beam beside the capsule",
            regions.contains { $0.cursor == .iBeam && $0.rect.contains(NSPoint(x: 1, y: 1)) }
        )

        ConnectionToast.dismiss(host: "build.example", in: window)
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
        check(
            "toast cover: the terminal gets its whole I-beam back once the toast goes",
            terminal.installedCursorRegions() == terminal.cursorRegions()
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

    private static func remoteDropChecks(_ check: (String, Bool) -> Void) {
        guard let host = MachineHost(rawValue: "guest;invalid@build-mac.local") else {
            check("toast drop: the test host parses", false)
            return
        }
        guard let session = try? TerminalWindowSession(endpoint: .remote(host)) else {
            check("toast drop: remote session initializes", false)
            return
        }
        let window = anchorWindow()
        session.attach(to: window)
        window.makeKeyAndOrderFront(nil)
        defer {
            ConnectionToast.dismiss(host: host.displayName, in: window)
            _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
            window.orderOut(nil)
        }

        var states: [MachineConnectionState] = []
        session.onConnectionStateChange = { states.append($0) }

        session.handleConnectionState(isConnected: true)
        session.handleConnectionState(isConnected: false)

        let dropToast = ConnectionToast.toasts(in: window).first
        check(
            "toast drop: established remote drop shows a failure toast in its window",
            dropToast != nil
                && dropToast?.host == host.displayName
                && dropToast?.title == "Can't reach \(host.displayName)"
                && dropToast?.showsRetry == true
                && dropToast?.showsClose == true
                && window.isVisible
        )
        check(
            "toast drop: remote drop reports disconnected state once",
            states == [.disconnected(reason: .network)]
        )

        // Recovery clears the failure toast and restores connected state.
        session.handleConnectionState(isConnected: true)
        _ = waitUntil { ConnectionToast.toasts(in: window).isEmpty }
        check(
            "toast drop: recovery dismisses the toast and restores connected state",
            ConnectionToast.toasts(in: window).isEmpty
                && states.last == .connected
        )

        // Direct remote interruption normalises the SSH cause via connectionReason.
        session.presentFailure(.interrupted(detail: "ssh: Connection refused"))
        let reasonToast = ConnectionToast.toasts(in: window).first
        check(
            "toast drop: remote failure normalises the SSH reason",
            reasonToast?.title == "Can't reach \(host.displayName)"
                && reasonToast?.reason == "The connection was refused."
        )

        // Retry updates the toast in place to connecting without closing the window.
        reasonToast?.performRetry()
        check(
            "toast drop: Retry turns the toast into connecting in place",
            reasonToast?.isConnecting == true
                && ConnectionToast.toasts(in: window).count == 1
                && window.isVisible
        )
        _ = waitUntil(timeout: 8) {
            ConnectionToast.toasts(in: window).contains {
                $0.host == host.displayName && !$0.isConnecting
            }
        }
        check(
            "toast drop: a failed retry keeps the remote window open with a failure toast",
            window.isVisible
                && ConnectionToast.toasts(in: window).first?.title == "Can't reach \(host.displayName)"
        )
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

    private static func centre(_ view: NSView, in ancestor: NSView?) -> NSPoint {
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
