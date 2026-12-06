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
        let stripInWindow = session.tabStripView.convert(session.tabStripView.bounds, to: nil)
        let bodyInWindow = session.contentView.convert(session.contentView.bounds, to: nil)
        check(
            "tabs-app: the strip sits in the title-bar band above the pane content",
            stripInWindow.minY >= bodyInWindow.maxY - 0.5
                && stripInWindow.maxY <= window.frame.height + 0.5
                && stripInWindow.height == TabStripMetrics.height
        )
        check(
            "tabs-app: the toolbar holds the strip, the machine control and the plus",
            window.toolbar?.items.map(\.itemIdentifier) == [
                TabToolbar.tabsIdentifier, TabToolbar.machineIdentifier, TabToolbar.newTabIdentifier,
            ]
        )
        check(
            "tabs-app: the strip starts after the traffic lights",
            stripInWindow.minX
                >= (window.standardWindowButton(.zoomButton).map { $0.convert($0.bounds, to: nil).maxX } ?? 0)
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

        accessibilityChecks(session: session, window: window, check)
        visibilityChecks(session: session, window: window, check)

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

    /// The strip must stay visible at the smallest and a large default
    /// window size, and in full screen, where the toolbar moves into its own
    /// window.
    private static func visibilityChecks(
        session: TerminalWindowSession,
        window: NSWindow,
        _ check: (String, Bool) -> Void
    ) {
        let strip = session.tabStripView
        func stripIsVisible() -> Bool {
            strip.window != nil && !strip.isHiddenOrHasHiddenAncestor
                && strip.visibleRect.width >= TabStripMetrics.minTabWidth
                && strip.visibleRect.height == TabStripMetrics.height
                && window.toolbar?.isVisible == true
        }
        let original = window.frame
        for size in [NSSize(width: 900, height: 588), NSSize(width: 1470, height: 923)] {
            window.setContentSize(size)
            window.layoutIfNeeded()
            let visible = wait(1) { stripIsVisible() }
            print("tabs-size: \(Int(size.width))x\(Int(size.height)) strip \(strip.convert(strip.bounds, to: nil))")
            check("tabs-size: the strip is visible at \(Int(size.width))x\(Int(size.height))", visible)
        }
        window.setFrame(original, display: true)

        window.toggleFullScreen(nil)
        let entered = wait(5) { window.styleMask.contains(.fullScreen) }
        if entered {
            check("tabs-fullscreen: the strip is visible in full screen", wait(2) { stripIsVisible() })
            window.toggleFullScreen(nil)
            _ = wait(5) { !window.styleMask.contains(.fullScreen) }
        } else {
            print("tabs-fullscreen: the window server did not enter full screen; skipped")
        }
    }

    /// Walks the window's accessibility tree the way an assistive app sees
    /// it: the toolbar must hold the tab group, the group must sit inside the
    /// title-bar band, and each tab must be a radio button.
    private static func accessibilityChecks(
        session: TerminalWindowSession,
        window: NSWindow,
        _ check: (String, Bool) -> Void
    ) {
        func children(_ element: Any) -> [Any] {
            (element as? NSAccessibilityProtocol)?.accessibilityChildren() ?? []
        }
        func role(_ element: Any) -> NSAccessibility.Role? {
            (element as? NSAccessibilityProtocol)?.accessibilityRole()
        }
        func frame(_ element: Any) -> NSRect {
            (element as? NSAccessibilityProtocol)?.accessibilityFrame() ?? .zero
        }
        func find(_ root: Any, depth: Int = 0, where match: (Any) -> Bool) -> [Any] {
            guard depth < 12 else { return [] }
            var found = match(root) ? [root] : []
            for child in children(root) {
                found += find(child, depth: depth + 1, where: match)
            }
            return found
        }

        let toolbars = find(window) { role($0) == .toolbar }
        let groups = find(window) { role($0) == .tabGroup }
        let band = NSRect(
            x: window.frame.minX,
            y: window.frame.maxY - (window.frame.height - window.contentLayoutRect.height),
            width: window.frame.width,
            height: window.frame.height - window.contentLayoutRect.height
        )
        print("tabs-ax: window \(window.frame) band \(band)")
        for toolbar in toolbars {
            print("tabs-ax: AXToolbar \(frame(toolbar)) children \(children(toolbar).count)")
        }
        let group = groups.first
        if let group {
            print("tabs-ax: AXTabGroup \(frame(group))")
            for tab in children(group) where role(tab) == .radioButton {
                let label = (tab as? NSAccessibilityProtocol)?.accessibilityLabel() ?? ""
                print("tabs-ax:   AXRadioButton \(label.count)-char label \(frame(tab))")
            }
        }
        check("tabs-ax: exactly one toolbar", toolbars.count == 1)
        check(
            "tabs-ax: the toolbar is not empty",
            toolbars.allSatisfy { !children($0).isEmpty }
        )
        check(
            "tabs-ax: the tab group is inside the toolbar",
            toolbars.contains { !find($0) { role($0) == .tabGroup }.isEmpty }
        )
        check(
            "tabs-ax: the tab group sits inside the title-bar band",
            group.map { band.insetBy(dx: 0, dy: -0.5).contains(frame($0)) } ?? false
        )
        check(
            "tabs-ax: one radio button per tab",
            group.map { children($0).filter { role($0) == .radioButton }.count } == session.tabCount
        )
        check("tabs-ax: the band is the 52 pt unified title bar", abs(band.height - 52) < 0.5)
    }
}
