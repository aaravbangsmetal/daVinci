import AppKit
import DaVinciKit
import Foundation
import Input
import TerminalView

@MainActor
enum TabControlChecks {
    static func run(_ check: (String, Bool) -> Void) {
        guard let server = try? TemporaryDaemon() else {
            check("tabs-app: temporary daemon starts", false)
            return
        }
        defer { server.stop() }

        guard let session = try? TerminalWindowSession(socketPath: server.path) else {
            check("tabs-app: session allocates", false)
            return
        }
        let window = AppWindow.make(version: "test")
        session.attach(to: window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        session.start()

        check(
            "tabs-app: the session reaches ready",
            wait(5) { session.isReady }
        )
        check(
            "tabs-app: the daemon opens one initial tab",
            wait(2) { session.tabCount == 1 && server.tabCount() == 1 }
        )

        let firstView = session.selectedPaneView
        check("tabs-app: the first tab has a pane view", firstView != nil)
        check(
            "tabs-app: the first pane is visible",
            firstView?.isHidden == false
        )
        check(
            "tabs-app: the tab strip is in the window",
            session.tabStripView.window === window
        )
        check(
            "tabs-app: the strip sits above the pane content",
            session.tabStripView.frame.minY
                >= session.contentView.frame.maxY - 0.5
                && session.tabStripView.frame.height == TabStripMetrics.height
        )
        guard let firstView else {
            window.orderOut(nil)
            return
        }

        firstView.surface.findHighlights = [
            TerminalFindHighlight(row: 2, column: 3, length: 4, isCurrent: true)
        ]

        session.newTab()
        check(
            "tabs-app: Command-T creates a second daemon tab",
            wait(5) { session.tabCount == 2 && server.tabCount() == 2 }
        )
        check(
            "tabs-app: the new tab is selected",
            session.selectedTabIndex == 1
        )
        let secondView = session.selectedPaneView
        check(
            "tabs-app: the new tab has its own pane view",
            secondView != nil && secondView !== firstView
        )
        check(
            "tabs-app: the new pane is the visible one",
            secondView?.isHidden == false
        )
        check(
            "tabs-app: the old pane stays in the hierarchy",
            firstView.window === window && firstView.isHiddenOrHasHiddenAncestor
        )
        check(
            "tabs-app: the daemon and app agree on the panes",
            server.paneIDs() == session.tabs.map(\.paneID)
        )

        let firstPane = session.tabs[0].paneID
        let secondPane = session.tabs[1].paneID
        check("tabs-app: each tab has a distinct pane", firstPane != secondPane)
        check(
            "tabs-app: the second pane attaches before typing",
            wait(3) { server.isAttached(secondPane) }
        )
        secondView?.send(.text("typed-in-second"))
        check(
            "tabs-app: typing reaches the second tab's pane",
            wait(3) {
                server.recorder.orderedEntries().contains { entry in
                    entry.type == 32 && entry.paneID == secondPane
                        && String(data: entry.payload, encoding: .utf8) == "typed-in-second"
                }
            }
        )

        session.selectTab(at: 0)
        check(
            "tabs-app: switching back shows the first pane",
            session.selectedPaneView === firstView && firstView.isHidden == false
        )
        check(
            "tabs-app: the second pane is hidden",
            secondView?.isHiddenOrHasHiddenAncestor == true
        )
        check(
            "tabs-app: scroll and view state survive a switch",
            firstView.surface.findHighlights.count == 1
                && firstView.surface.findHighlights[0].row == 2
        )
        firstView.send(.text("typed-in-first"))
        check(
            "tabs-app: typing reaches the first tab's pane",
            wait(3) {
                server.recorder.orderedEntries().contains { entry in
                    entry.type == 32 && entry.paneID == firstPane
                        && String(data: entry.payload, encoding: .utf8) == "typed-in-first"
                }
            }
        )
        check(
            "tabs-app: input does not cross panes",
            !server.recorder.orderedEntries().contains { entry in
                entry.paneID == firstPane
                    && String(data: entry.payload, encoding: .utf8) == "typed-in-second"
            }
        )

        let originalOrder = server.tabIDs()
        session.moveTab(from: 0, to: 1)
        check(
            "tabs-app: drag order reaches tab.move",
            wait(5) {
                server.tabIDs() == [originalOrder[1], originalOrder[0]]
            }
        )
        check(
            "tabs-app: reordering keeps the selected pane",
            session.selectedPaneView === firstView
        )

        session.closeSelectedTab()
        check(
            "tabs-app: closing a tab reaches tab.close",
            wait(5) { session.tabCount == 1 && server.tabCount() == 1 }
        )
        check(
            "tabs-app: the surviving pane becomes selected",
            session.selectedPaneView === secondView
        )
        check(
            "tabs-app: the closed pane leaves the hierarchy",
            firstView.superview == nil
        )

        window.orderOut(nil)
    }

    private static func wait(
        _ timeout: TimeInterval,
        until condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}
