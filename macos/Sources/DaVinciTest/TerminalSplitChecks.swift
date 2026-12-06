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
            "splits: the first tab reaches ready",
            waitUntil { session.isReady && session.tabCount == 1 }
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
            let metrics = view.surface.renderer.metrics
            let expected = WorkspacePaneSize(
                pane: placement.pane,
                rect: workspace.contentRect(for: placement),
                metrics: WorkspaceCellMetrics(
                    cellWidth: Int(metrics.cellWidth.rounded(.up)),
                    cellHeight: Int(metrics.cellHeight.rounded(.up))
                )
            )
            let sizes = daemon.attachSizes(for: placement.pane.description)
            check(
                "splits: pane \(placement.pane.description.suffix(4)) reports its rectangle",
                sizes.contains { $0.cols == expected.cols && $0.rows == expected.rows }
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

        window.orderOut(nil)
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
