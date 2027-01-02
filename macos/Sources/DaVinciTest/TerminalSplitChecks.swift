import AppKit
import DaVinciKit
import Foundation
import Input
import Workspace

/// Drives the real session against a protocol peer: it splits to three panes,
/// types through each stream, resizes the window, drags a divider, changes
/// focus and closes a pane. The assertions cover the daemon's view sizes and
/// the app-side rectangles, so a pane can never overlap another.
@MainActor
enum TerminalSplitChecks {
    static func run(_ check: (String, Bool) -> Void) {
        guard let daemon = try? TemporaryDaemon() else {
            check("splits: protocol peer starts", false)
            return
        }
        defer { daemon.stop() }

        guard let session = try? TerminalWindowSession(socketPath: daemon.path) else {
            check("splits: session allocates", false)
            return
        }
        let window = AppWindow.make(version: "test")
        session.attach(to: window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        session.start()
        check(
            "splits: no pane is shown edge to edge before the workspace exists",
            session.selectedWorkspaceView == nil && session.paneView.isHidden
        )

        check(
            "splits: the first tab reaches ready",
            waitUntil { session.isReady && session.tabCount == 1 }
        )
        check(
            "splits: the first pane appears inside its card",
            session.paneView.isHidden == false
                && session.paneView.frame != session.contentView.bounds
        )
        check(
            "splits: the first pane attaches",
            waitUntil {
                session.selectedTabPaneIDs.count == 1
                    && session.selectedPaneView?.streamID != 0
            }
        )
        guard session.selectedTabPaneIDs.count == 1 else {
            window.orderOut(nil)
            return
        }

        session.splitFocusedPane(.right)
        check(
            "splits: split right reaches two panes",
            waitUntil { session.selectedTabPaneIDs.count == 2 }
        )
        session.splitFocusedPane(.down)
        check(
            "splits: split down reaches three panes",
            waitUntil { session.selectedTabPaneIDs.count == 3 }
        )

        let paneIDs = session.selectedTabPaneIDs
        check("splits: three panes have distinct IDs", Set(paneIDs).count == 3)
        check(
            "splits: the daemon sees the same three panes",
            waitUntil { Set(daemon.panes) == Set(paneIDs) }
        )
        check(
            "splits: every pane attaches its own stream",
            waitUntil { paneIDs.allSatisfy { daemon.isAttached($0) } }
        )

        guard let workspace = session.selectedWorkspaceView else {
            check("splits: the tab has a split workspace", false)
            window.orderOut(nil)
            return
        }
        let placements = workspace.panePlacements()
        check("splits: three panes are laid out", placements.count == 3)
        check("splits: no pane overlaps", !hasOverlap(placements))
        check(
            "splits: the layout matches the daemon's panes",
            Set(placements.map(\.pane.description)) == Set(daemon.panes)
        )

        for (index, pane) in paneIDs.enumerated() {
            session.paneView(forPaneID: pane)?.send(.text("pane\(index)"))
        }
        check(
            "splits: typing uses a stream per pane",
            waitUntil { daemon.recorder.inputPanes() == Set(paneIDs) }
        )

        let beforeResize = Dictionary(
            uniqueKeysWithValues: paneIDs.map { ($0, daemon.attachCount(for: $0)) }
        )
        window.setContentSize(NSSize(width: 1_400, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        workspace.layoutSubtreeIfNeeded()
        workspace.flushResizes()
        check(
            "splits: a window resize reports every pane",
            waitUntil {
                paneIDs.allSatisfy {
                    daemon.attachCount(for: $0) > (beforeResize[$0] ?? 0)
                }
            }
        )

        for placement in workspace.panePlacements() {
            guard let view = session.paneView(forPaneID: placement.pane.description) else {
                check("splits: every placement has a view", false)
                continue
            }
            let expected = view.measuredViewSize()
            let sizes = daemon.attachSizes(for: placement.pane.description)
            check(
                "splits: pane \(placement.pane.description.suffix(4)) reports its exact grid",
                sizes.contains {
                    $0.cols == expected.cols && $0.rows == expected.rows
                        && $0.cellWidth == expected.cellWidth
                        && $0.cellHeight == expected.cellHeight
                }
            )
        }

        if let divider = workspace.dividerPlacements().first,
           let split = workspace.splitLayout.splitNode(divider.split)
        {
            let before = split.ratio
            workspace.previewDividerRatio(divider.split, ratio: 0.7)
            workspace.endDividerDrag()
            let after = workspace.splitLayout.splitNode(divider.split)?.ratio
            check(
                "splits: a divider drag updates the model fraction",
                after != nil && after != before
            )
            check(
                "splits: a divider drag never overlaps",
                !hasOverlap(workspace.panePlacements())
            )
        } else {
            check("splits: a divider is draggable", false)
        }

        let focusBefore = daemon.focusCount
        session.focusDirection(.left)
        check(
            "splits: focus direction reaches the daemon",
            waitUntil { daemon.focusCount > focusBefore }
        )
        if let focused = session.paneView(forPaneID: workspace.focusedPaneID.description) {
            check("splits: first responder follows focus", window.firstResponder === focused)
        } else {
            check("splits: first responder follows focus", false)
        }
        check("splits: the focus ring follows the same pane", workspace.isFocusRingVisible)

        session.closeFocusedPane()
        check(
            "splits: closing a pane reaches the daemon",
            waitUntil { session.selectedTabPaneIDs.count == 2 && daemon.panes.count == 2 }
        )
        check(
            "splits: closing a pane leaves no overlap",
            !hasOverlap(session.selectedWorkspaceView?.panePlacements() ?? [])
        )

        dragCoalescingChecks(check)
        do {
            try reopenChecks(check)
        } catch {
            check("splits: run pane undo checks (\(error))", false)
        }

        window.orderOut(nil)
    }

    private static func reopenChecks(_ check: (String, Bool) -> Void) throws {
        // The protocol peer has no undo history. Exercise the real close,
        // undo and window.list sequence on an isolated daemon.
        let directory = URL(fileURLWithPath: "/private/tmp/davinci-splits-\(UUID())")
        let runtime = directory.appendingPathComponent("run")
        try FileManager.default.createDirectory(
            at: runtime, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = runtime.appendingPathComponent("davincid.sock").path
        let daemon = Process()
        daemon.executableURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("zig-out/bin/davincid")
        daemon.environment = ["DAVINCI_SOCKET": socket]
        try daemon.run()
        defer {
            if daemon.isRunning { daemon.terminate() }
            check("splits: isolated daemon stops", waitUntil { !daemon.isRunning })
        }
        guard waitUntil({ FileManager.default.fileExists(atPath: socket) }) else {
            check("splits: isolated daemon starts", false)
            return
        }
        let session = try TerminalWindowSession(socketPath: socket)
        let window = AppWindow.make(version: "test")
        session.attach(to: window)
        defer { window.orderOut(nil) }
        session.start()
        guard waitUntil({ session.isReady }), let workspace = session.selectedWorkspaceView,
              let first = session.selectedPaneID else {
            check("splits: undo session starts", false)
            return
        }
        for (index, direction) in [WorkspaceDirection.right, .down, .down].enumerated() {
            if index == 2 { session.focusPane(first) }
            session.splitFocusedPane(direction)
            guard waitUntil({ session.selectedTabPaneIDs.count == index + 2 }) else {
                check("splits: create a 2x2 grid", false)
                return
            }
        }
        for (index, divider) in workspace.dividerPlacements().enumerated() {
            workspace.previewDividerRatio(divider.split, ratio: 0.38 + Double(index) * 0.09)
        }
        workspace.endDividerDrag()
        let before = workspace.splitLayout
        let survivor = session.paneView(forPaneID: first)
        session.closeFocusedPane()
        guard waitUntil({ session.selectedTabPaneIDs.count == 3 }) else {
            check("splits: one pane closes", false)
            return
        }
        session.reopenClosedItem()
        check("splits: undo restores all panes in traversal order", waitUntil {
            session.selectedTabPaneIDs == before.paneIDs.map(\.description)
        })
        check(
            "splits: undo restores both axes, divider ratios and focus",
            session.selectedWorkspaceView?.splitLayout == before
        )
        check(
            "splits: surviving terminals keep their views",
            survivor != nil && session.paneView(forPaneID: first) === survivor
        )
        check(
            "splits: reopened terminal has an attached view",
            (session.paneView(forPaneID: before.focus.description)?.streamID ?? 0) != 0
        )
    }

    /// A simulated 60-step divider drag: the coalescer bounds the traffic,
    /// never repeats a settled size, and the final value is the last one.
    private static func dragCoalescingChecks(_ check: (String, Bool) -> Void) {
        let coalescer = PaneResizeCoalescer(interval: 0.016)
        let pane = WorkspaceID.random()
        var sent: [WorkspacePaneSize] = []
        coalescer.send = { sent.append($0) }
        var time = 0.0
        var last: WorkspacePaneSize?
        for step in 0..<60 {
            let width = 280 + step * 9
            let rect = WorkspaceRect(x: 0, y: 0, width: width, height: 600)
            let size = WorkspacePaneSize(
                pane: pane,
                rect: rect,
                metrics: WorkspaceCellMetrics(cellWidth: 14, cellHeight: 28, scale: 2)
            )
            coalescer.request(size)
            last = size
            _ = coalescer.drain(at: time)
            time += 0.004
        }
        _ = coalescer.drain(at: time, force: true)

        check(
            "splits: a 60-step drag coalesces its updates",
            !sent.isEmpty && sent.count < 60
        )
        check(
            "splits: a drag's final value is its last size",
            sent.last?.rect == last?.rect && sent.last?.cols == last?.cols
        )
        check(
            "splits: a drag never repeats the previous size",
            zip(sent, sent.dropFirst()).allSatisfy { $0.cols != $1.cols || $0.rect != $1.rect }
        )
        let settled = sent
        coalescer.request(last!)
        _ = coalescer.drain(at: time + 1, force: true)
        check(
            "splits: a settled size is not sent again",
            sent.count == settled.count
        )
    }

    private static func hasOverlap(_ placements: [WorkspacePanePlacement]) -> Bool {
        for first in placements.indices {
            for second in placements.indices where second > first {
                let lhs = placements[first].rect
                let rhs = placements[second].rect
                if lhs.x < rhs.maxX, rhs.x < lhs.maxX,
                   lhs.y < rhs.maxY, rhs.y < lhs.maxY {
                    return true
                }
            }
        }
        return false
    }

    @MainActor
    private static func waitUntil(
        timeout: TimeInterval = 5,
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
