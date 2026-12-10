import AppKit
import DaVinciKit
import Foundation
import TerminalView

/// The stream never strands a pane: a deferred acknowledgement cannot outlive
/// the queue that blocked it, and a hidden card becomes drawable again on the
/// next frame even when AppKit reports no unhide. The live stress check is
/// opt-in with `DAVINCI_LIVE_STRESS=1` because it runs for ten minutes against
/// a real daemon.
@MainActor
enum StreamStallChecks {
    static func run(_ check: (String, Bool) -> Void) {
        // Hiding and showing a card must reach the terminal's gate. AppKit
        // delivers both callbacks to a nested view, so a structural animation
        // cannot leave a pane permanently paused.
        probeAppKitVisibility(check)
        if ProcessInfo.processInfo.environment["DAVINCI_LIVE_STRESS"] == "1" {
            liveStress(check)
        }
    }

    private static func probeAppKitVisibility(_ check: (String, Bool) -> Void) {
        let window = AppWindow.make(version: "probe")
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let nested = NSView(frame: host.bounds)
        let terminal = TerminalView(frame: nested.bounds)
        nested.addSubview(terminal)
        host.addSubview(nested)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let hidesBefore = terminal.visibilityHideCount
        let unhidesBefore = terminal.visibilityUnhideCount
        host.isHidden = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let hiddenNotice = terminal.visibilityHideCount - hidesBefore
        host.isHidden = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let shownNotice = terminal.visibilityUnhideCount - unhidesBefore
        print("probe: ancestor hide callbacks=\(hiddenNotice), unhide callbacks=\(shownNotice)")
        check("stream probe: AppKit reports one hide to a nested view", hiddenNotice == 1)
        check("stream probe: AppKit reports one unhide to a nested view", shownNotice == 1)
        window.orderOut(nil as Any?)
    }

    /// Six panes, three of them writing continuously, while dividers move, the
    /// window resizes and a large paste is delivered. Every two seconds each
    /// busy pane's drawn plan must not be more than about a second behind the
    /// daemon's authoritative plain-text screen.
    private static func liveStress(_ check: (String, Bool) -> Void) {
        let duration = Double(ProcessInfo.processInfo.environment["DAVINCI_STRESS_SECONDS"] ?? "")
            .map { max(10, $0) } ?? 600
        guard let session = try? TerminalWindowSession(forceNewWindow: true) else {
            check("stream: live stress allocates a session", false)
            return
        }
        let window = AppWindow.make(version: "stress")
        session.attach(to: window)
        window.setContentSize(NSSize(width: 1_800, height: 900))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        var disconnects = 0
        session.onConnectionStateChange = { state in
            if case .disconnected = state { disconnects += 1 }
        }
        session.start()
        check(
            "stream: live stress reaches the first pane",
            waitUntil { session.isReady && session.selectedTabPaneIDs.count == 1 }
        )
        for _ in 0..<5 {
            let expected = session.selectedTabPaneIDs.count + 1
            session.splitFocusedPane(.right)
            _ = waitUntil { session.selectedTabPaneIDs.count == expected }
        }
        let paneIDs = session.selectedTabPaneIDs
        guard paneIDs.count == 6, let workspace = session.selectedWorkspaceView else {
            check("stream: live stress opens six panes", false)
            window.orderOut(nil as Any?)
            return
        }
        check("stream: live stress opens six panes", true)
        check(
            "stream: live stress attaches six streams",
            waitUntil { paneIDs.allSatisfy { session.paneView(forPaneID: $0)?.streamID != 0 } }
        )

        // The program must see exactly the columns the renderer fits.
        let measuredPane = paneIDs[0]
        if let view = session.paneView(forPaneID: measuredPane) {
            view.send(.text("tput cols\r"))
            var reported: Int?
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                if let text = liveText(session: session, paneID: measuredPane),
                   let value = lastNumberLine(text)
                {
                    reported = value
                    break
                }
            }
            let expected = view.measuredViewSize().cols
            print("stress: tput cols=\(reported.map(String.init) ?? "none") expected=\(expected)")
            check(
                "stream: tput cols equals floor(drawable width / cell width)",
                reported == expected
            )
        }


        for (index, paneID) in paneIDs.enumerated() {
            session.paneView(forPaneID: paneID)?.surface.isRenderVisible = true
            let command: String
            switch index {
            case 0, 1, 2:
                command = "while :; do echo STAMP$(date +%s); sleep 0.2; done\r"
            case 3:
                command = "cat > /dev/null\r"
            default:
                command = ""
            }
            if !command.isEmpty {
                session.paneView(forPaneID: paneID)?.send(.text(command))
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))

        let stressPanes = Array(paneIDs.prefix(3))
        let pastePane = paneIDs[3]
        let pasteBody = String(repeating: "paste-line\n", count: 4_000)
        var pasteBytes = 0
        var sizeChanges = 0
        var samples = 0
        var staleSamples = 0
        var draws = Dictionary(uniqueKeysWithValues: paneIDs.map { ($0, 0) })
        let started = Date()
        var nextSample = Date().addingTimeInterval(2)
        var ratioStep = 0.0

        while Date().timeIntervalSince(started) < duration {
            ratioStep += 0.07
            if let divider = workspace.dividerPlacements().first {
                let ratio = 0.25 + (sin(ratioStep) + 1) * 0.25
                workspace.previewDividerRatio(divider.split, ratio: ratio)
                workspace.endDividerDrag()
                sizeChanges += 1
            }
            let width = 1_700 + Int((sin(ratioStep * 1.7) * 300).rounded())
            window.setContentSize(NSSize(width: width, height: 880))
            window.contentView?.layoutSubtreeIfNeeded()
            workspace.layoutSubtreeIfNeeded()
            workspace.flushResizes()
            sizeChanges += 1

            if let view = session.paneView(forPaneID: pastePane) {
                var pasteID = UInt32.random(in: 1...UInt32.max)
                let chunk = 32 * 1024
                let bytes = Array(pasteBody.utf8)
                var offset = 0
                while offset < bytes.count {
                    let end = min(bytes.count, offset + chunk)
                    let text = String(decoding: bytes[offset..<end], as: UTF8.self)
                    try? view.client.sendPaste(
                        streamID: view.streamID,
                        pasteID: pasteID,
                        text: text,
                        isLast: end == bytes.count
                    )
                    pasteBytes += end - offset
                    offset = end
                    pasteID &+= 1
                }
            }

            RunLoop.main.run(until: min(nextSample, Date().addingTimeInterval(0.2)))
            guard Date() >= nextSample else { continue }
            nextSample = Date().addingTimeInterval(2)
            for paneID in stressPanes {
                guard let view = session.paneView(forPaneID: paneID) else { continue }
                draws[paneID, default: 0] = view.surface.renderer.planBuilds
                let drawn = stamp(in: mirrorText(view))
                guard let daemon = liveStamp(session: session, paneID: paneID) else { continue }
                samples += 1
                if let drawn, drawn >= daemon - 1 { continue }
                staleSamples += 1
                if staleSamples <= 5 {
                    print(
                        "stale: pane=\(paneID.suffix(4)) mirror=\(drawn.map(String.init) ?? "none") "
                            + "daemon=\(daemon)"
                    )
                }
            }
        }

        let plans = draws.values.reduce(0, +)
        print(
            "stress: \(Int(duration))s, \(samples) samples, \(staleSamples) stale, "
                + "\(plans) render plans, \(sizeChanges) size changes, "
                + "\(pasteBytes) pasted bytes, \(disconnects) disconnects"
        )
        check("stream: live stress keeps every sampled mirror current", samples > 0 && staleSamples == 0)
        check("stream: live stress never loses a connection", disconnects == 0)
        check("stream: live stress keeps drawing", plans > 0)

        for paneID in paneIDs {
            if let view = session.paneView(forPaneID: paneID) {
                if view.streamID != 0 { try? view.client.detach(streamID: view.streamID) }
            }
        }
        window.orderOut(nil as Any?)
    }

    /// The client mirror the view draws from, without the window's occlusion
    /// gate: this is where a lost acknowledgement freezes the pane.
    private static func mirrorText(_ view: TerminalPaneView) -> String {
        guard view.streamID != 0,
              let frame = view.client.acquireTerminalFrame(streamID: view.streamID)?.0
        else { return "" }
        return frame.screenRows.map { $0.cells.map(\.text).joined() }.joined(separator: "\n")
    }

    private static func liveStamp(session: TerminalWindowSession, paneID: String) -> Int? {
        guard let text = liveText(session: session, paneID: paneID) else { return nil }
        return stamp(in: text)
    }

    private static func liveText(session: TerminalWindowSession, paneID: String) -> String? {
        guard let result = try? session.client.request(
            method: "pane.read",
            params: ["pane_id": paneID, "source": "screen", "limit_bytes": 65_536]
        ) else { return nil }
        return result["text"] as? String
    }

    private static func lastNumberLine(_ text: String) -> Int? {
        for line in text.split(separator: "\n").reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let value = Int(trimmed) { return value }
        }
        return nil
    }

    private static func stamp(in text: String) -> Int? {
        // A wrapped line splits the stamp across rows and pads the tail with
        // spaces. Remove the whitespace first so the digits join again.
        var best: Int?
        var rest = text.filter { !$0.isWhitespace }[...]
        while let range = rest.range(of: "STAMP") {
            let digits = rest[range.upperBound...].prefix { $0.isNumber }
            if let value = Int(digits) {
                best = max(best ?? value, value)
            }
            rest = rest[range.upperBound...]
        }
        return best
    }

    @MainActor
    private static func waitUntil(
        timeout: TimeInterval = 10,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}