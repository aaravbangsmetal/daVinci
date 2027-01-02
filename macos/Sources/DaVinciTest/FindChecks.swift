import AppKit
@testable import DaVinciKit
import Darwin
import Foundation
import struct TerminalView.TerminalFindHighlight
import struct TerminalView.TerminalFrame

@MainActor
enum FindChecks {
    static func run(_ check: (String, Bool) -> Void) {
        modelChecks(check)
        boundaryChecks(check)
        indexedMatchChecks(check)
        menuChecks(check)
        barChecks(check)
        tenMiBHistoryChecks(check)
    }

    private static func line(_ id: UInt64, _ text: String) -> FindLine {
        FindLine(id: LineID(id), text: text)
    }

    private static func search(
        _ session: inout FindSession,
        budget: Double = 60
    ) -> Bool {
        session.searchStep(budgetSeconds: budget, now: { 0 })
    }

    private static func modelChecks(_ check: (String, Bool) -> Void) {
        let lines = [
            line(1, "hello world"),
            line(2, "HELLO again"),
            line(3, "nothing here"),
        ]
        var session = FindSession()
        session.setContent(lines, version: 1)
        check("find: starts idle", session.phase == .idle)
        check("find: changing the query resets without scanning", session.update(query: "hello"))
        check("find: update does not scan", session.scannedLineCount == 0)

        _ = search(&session)
        check("find: case-insensitive by default", session.matchCount == 2)
        check("find: phase finishes", session.phase == .finished)
        check("find: first match is selected", session.currentIndex == 0)
        check("find: match start column", session.matches.first?.startColumn == 0)
        check("find: match end column", session.matches.first?.endColumn == 5)
        check("find: match keeps its stable line ID", session.matches.first?.lineID == LineID(1))

        let first = session.currentMatch
        let second = session.next()
        check("find: next advances", second?.lineID == LineID(2) && session.currentIndex == 1)
        let wrapped = session.next()
        check("find: next wraps", wrapped == first && session.currentIndex == 0)
        let back = session.previous()
        check("find: previous wraps backward", back?.lineID == LineID(2) && session.currentIndex == 1)

        session.update(query: "hello", options: FindOptions(caseSensitive: true))
        _ = search(&session)
        check("find: case-sensitive option", session.matchCount == 1)

        session.clear()
        check(
            "find: clear empties the session",
            session.query.isEmpty && session.matchCount == 0 && session.phase == .idle
        )
    }

    private static func boundaryChecks(_ check: (String, Bool) -> Void) {
        var empty = FindSession()
        empty.setContent([line(1, "abc")], version: 1)
        empty.update(query: "")
        check("find: empty query does not search", !search(&empty) && empty.matchCount == 0)

        var missing = FindSession()
        missing.setContent([line(1, "abc")], version: 1)
        missing.update(query: "zzz")
        check("find: no matches finishes cleanly", !search(&missing) && missing.matchCount == 0)
        check("find: no matches has no current", missing.currentMatch == nil && missing.next() == nil)

        let wideLine = FindLine(
            line: TerminalLine(
                id: LineID(7),
                cells: [
                    TerminalCell(text: "a", width: 1),
                    TerminalCell(text: "世", width: 2),
                    .continuation,
                    TerminalCell(text: "b", width: 1),
                ]
            )
        )
        var wide = FindSession()
        wide.setContent([wideLine], version: 1)
        wide.update(query: "世b")
        _ = search(&wide)
        check(
            "find: wide glyph columns span both cells",
            wide.currentMatch?.startColumn == 1 && wide.currentMatch?.endColumn == 4
        )

        var capped = FindSession(maxStoredMatches: 2)
        capped.setContent([line(1, "a a a")], version: 1)
        capped.update(query: "a")
        _ = search(&capped)
        check("find: count stays exact past the storage cap", capped.matchCount == 3)
        check("find: stored matches are bounded", capped.matches.count == 2 && capped.matchesTruncated)

        var ordered = FindSession()
        ordered.setContent([line(1, "x"), line(2, "x"), line(3, "x"), line(4, "x")], version: 1)
        ordered.update(query: "x")
        var clock: TimeInterval = 0
        let more = ordered.searchStep(budgetSeconds: 0.006) {
            clock += 0.003
            return clock
        }
        check(
            "find: a time slice stops before the whole snapshot",
            more && ordered.scannedLineCount > 0 && ordered.scannedLineCount < 4
        )
        check(
            "find: the next slice finishes the rest",
            !ordered.searchStep(budgetSeconds: 60, now: { 0 })
                && ordered.scannedLineCount == 4
        )

        let initial = [line(1, "keep one"), line(2, "keep two")]
        var resumed = FindSession()
        resumed.setContent(initial, version: 1)
        resumed.update(query: "keep")
        _ = search(&resumed)
        let scannedBefore = resumed.scannedLineCount
        var appended = initial
        appended.append(line(3, "keep three"))
        resumed.setContent(appended, version: 2)
        check("find: appended rows keep the scanned prefix", resumed.scannedLineCount == scannedBefore)
        _ = search(&resumed)
        check("find: appended rows are searched", resumed.matchCount == 3)

        var restarted = FindSession()
        restarted.setContent(initial, version: 1)
        restarted.update(query: "keep")
        _ = search(&restarted)
        let reordered = [line(9, "new first"), line(1, "keep one"), line(2, "keep two")]
        restarted.setContent(reordered, version: 2)
        check("find: a reordered prefix restarts the scan", restarted.scannedLineCount == 0)
        _ = search(&restarted)
        check("find: restart still reports matches", restarted.matchCount == 2)
    }

    private static func indexedMatchChecks(_ check: (String, Bool) -> Void) {
        // The first occurrence of each ID is its frame row. Results still
        // follow search order, and navigation uses the original match index.
        func projected(_ session: FindSession, _ ids: [UInt64]) -> [TerminalFindHighlight] {
            let frame = TerminalFrame(
                columns: 2, rows: ids.count,
                screenRows: ids.map { _ in .init(text: "xx") }, rowIDs: ids
            )
            return TerminalFrameContent(frame: frame).findHighlights(for: session)
        }

        func hit(_ row: Int, _ column: Int, length: Int = 1, current: Bool = false) -> TerminalFindHighlight {
            TerminalFindHighlight(row: row, column: column, length: length, isCurrent: current)
        }

        var session = FindSession()
        let original = [line(1, "x"), line(2, "xx"), line(3, "x")]
        session.setContent(original, version: 1)
        session.update(query: "x")
        _ = search(&session, budget: 0)
        check("find: unscanned rows have no highlights", projected(session, [2, 3]).isEmpty)
        _ = search(&session)
        check(
            "find: reordered and repeated frame IDs preserve search order",
            projected(session, [3, 2, 2]) == [hit(1, 0), hit(1, 1), hit(0, 0)]
        )
        _ = session.next()
        check(
            "find: navigation keeps the current hit when earlier matches are offscreen",
            projected(session, [2]) == [hit(0, 0, current: true), hit(0, 1)]
        )
        session.setContent([line(1, "x"), line(2, "done"), line(3, "x")], version: 2)
        check(
            "find: a rewritten line immediately drops stale results and preserves the prefix",
            session.scannedLineCount == 1 && session.matchCount == 1
                && session.currentIndex == 0 && projected(session, [2, 3]).isEmpty
        )
        _ = search(&session)
        check("find: rewritten suffix is rescanned", projected(session, [3]) == [hit(0, 0)])
        session.setContent([line(1, "x"), FindLine(id: LineID(2), text: "x", columns: [0, 2])], version: 3)
        _ = search(&session)
        check("find: a new hit can replace a miss", projected(session, [2]) == [hit(0, 0, length: 2)])
        session.setContent([line(1, "x"), line(2, "x")], version: 4)
        _ = search(&session)
        check("find: changed widths invalidate columns", projected(session, [2]) == [hit(0, 0)])
        session.clear()
        check("find: clear drops indexed results", projected(session, [1, 2]).isEmpty)

        var capped = FindSession(maxStoredMatches: 2)
        capped.setContent(original, version: 1)
        capped.update(query: "x")
        _ = search(&capped)
        check(
            "find: a partial row is indexed only up to the cap",
            capped.matchCount == 4 && capped.matchesTruncated
                && projected(capped, [2, 3]) == [hit(0, 0)]
        )
        capped.setContent([line(1, "x"), line(2, "x")], version: 2)
        _ = search(&capped)
        check("find: truncated edit restores exact count", capped.matchCount == 2 && !capped.matchesTruncated)

        var repeated = FindSession()
        repeated.setContent([line(1, "x"), line(2, "x"), line(1, " x")], version: 1)
        repeated.update(query: "x")
        _ = search(&repeated)
        check(
            "find: disjoint matches with the same ID are all visible",
            projected(repeated, [1]) == [hit(0, 0, current: true), hit(0, 1)]
        )
    }

    private static func menuChecks(_ check: (String, Bool) -> Void) {
        let menu = MainMenuBuilder.make(appName: "daVinci")
        let edit = menu.items.first { $0.submenu?.title == "Edit" }?.submenu
        let findMenu = edit?.items.first { $0.title == "Find" }?.submenu
        let find = findMenu?.items.first { $0.title == "Find…" }
        check("find: Edit menu has a Find submenu", find != nil)
        check("find: Find uses Command-F", find?.keyEquivalent == "f")
        check("find: Find has no extra modifiers", find?.keyEquivalentModifierMask == [.command])
        check("find: Find routes to the find bar", find?.action == #selector(FindBarController.showFind(_:)))
    }

    private static func barChecks(_ check: (String, Bool) -> Void) {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let source = FakeFindSource(
            version: 1,
            lines: [line(1, "alpha"), line(2, "beta alpha"), line(3, "gamma")]
        )
        let controller = FindBarController(host: host, source: source)
        controller.show()
        check(
            "find: show installs the bar",
            controller.isVisible && controller.barView.superview === host
        )
        host.layoutSubtreeIfNeeded()

        let order = controller.controlOrderForChecks
        check("find: the bar is one row of five controls", order.count == 5)
        check(
            "find: the field leads the row",
            order.first === controller.searchFieldForChecks
        )
        check(
            "find: the match count follows the field",
            order.count > 1 && order[1] === controller.countLabelForChecks
        )
        check(
            "find: previous and next follow the count",
            order.count > 3
                && order[2] === controller.previousButtonForChecks
                && order[3] === controller.nextButtonForChecks
        )
        check(
            "find: close ends the row",
            order.last === controller.closeButtonForChecks
        )

        for (name, button) in [
            ("previous", controller.previousButtonForChecks),
            ("next", controller.nextButtonForChecks),
            ("close", controller.closeButtonForChecks),
        ] {
            check(
                "find: \(name) is a borderless symbol button with hover and press",
                button.title.isEmpty
                    && button.image != nil
                    && button.isBordered
                    && button.bezelStyle == .accessoryBarAction
                    && button.showsBorderOnlyWhileMouseInside
            )
        }
        check(
            "find: close never takes Return from the field",
            controller.closeButtonForChecks.keyEquivalent != "\r"
        )
        let field = controller.searchFieldForChecks
        let fieldCell = field.cell as? NSSearchFieldCell
        check(
            "find: the field has no bezel, fill or focus ring of its own",
            !field.isBezeled && !field.isBordered && !field.drawsBackground
                && field.focusRingType == .none
        )
        check(
            "find: the field has no magnifier or clear button",
            fieldCell?.searchButtonCell == nil && fieldCell?.cancelButtonCell == nil
        )
        check(
            "find: the bar keeps its token height",
            abs(controller.barView.frame.height - DesignTokens.Find.barHeight) < 0.5
        )
        let barMidY = controller.glassContent.bounds.midY
        check(
            "find: every control is centred on the bar",
            order.allSatisfy { view in
                abs(controller.glassContent.convert(view.bounds, from: view).midY - barMidY) < 1
            }
        )
        check(
            "find: opening puts the caret in the field",
            window.firstResponder === controller.searchFieldForChecks.currentEditor()
                && controller.searchFieldForChecks.currentEditor() != nil
        )
        check(
            "find: the bar keeps its token width",
            controller.barView.frame.width > 0
                && controller.barView.frame.width <= DesignTokens.Find.barWidth + 0.5
        )
        check(
            "find: the bar uses the system glass",
            DesignRenderChecks.glassProblems(
                in: controller.barView,
                content: controller.glassContent,
                radius: DesignTokens.Radius.capsule(height: DesignTokens.Find.barHeight)
            ).isEmpty
        )
        check(
            "find: the bar draws no hand-made border",
            DesignRenderChecks.borderProblems(in: controller.barView).isEmpty
        )

        GlassSurface.forcesFallback = true
        let fallback = FindBarController(host: host, source: source)
        check(
            "find: the fallback is a popover material",
            DesignRenderChecks.glassProblems(
                in: fallback.barView,
                content: fallback.glassContent,
                radius: DesignTokens.Radius.capsule(height: DesignTokens.Find.barHeight)
            ).isEmpty
        )
        GlassSurface.forcesFallback = false

        controller.setQuery("alpha")
        check("find: bar query starts unscanned", controller.session.scannedLineCount == 0)
        var searching = controller.searchStep(budgetSeconds: 60)
        var guardCount = 0
        while searching, guardCount < 100 {
            searching = controller.searchStep(budgetSeconds: 60)
            guardCount += 1
        }
        check("find: bar finds every match", !searching && controller.session.matchCount == 2)
        check("find: bar shows the count", controller.countText == "1/2")

        controller.nextMatch()
        check("find: bar next updates count", controller.countText == "2/2")
        controller.previousMatch()
        check("find: bar previous updates count", controller.countText == "1/2")

        let beforeReturn = controller.session.currentIndex
        if let event = returnEvent(shift: false) {
            controller.searchFieldForChecks.keyDown(with: event)
        }
        check(
            "find: Return moves to the next match",
            controller.session.currentIndex == ((beforeReturn ?? 0) + 1) % 2
        )
        if let event = returnEvent(shift: true) {
            controller.searchFieldForChecks.keyDown(with: event)
        }
        check(
            "find: Shift-Return moves to the previous match",
            controller.session.currentIndex == beforeReturn
        )

        controller.nextButtonForChecks.performClick(nil)
        check(
            "find: a control click keeps the field focused",
            window.firstResponder === controller.searchFieldForChecks.currentEditor()
        )

        controller.searchFieldForChecks.cancelOperation(nil)
        check("find: Escape closes the bar", !controller.isVisible)

        controller.hide()
        check(
            "find: hide removes the bar and clears the session",
            !controller.isVisible && controller.barView.superview == nil
                && controller.session.matchCount == 0
        )
    }

    /// The P9.3 acceptance criterion: changing the query over 10 MiB of
    /// history returns immediately, and every search slice stays bounded.
    private static func tenMiBHistoryChecks(_ check: (String, Bool) -> Void) {
        let rowBytes = 1024
        let rowCount = (10 * 1024 * 1024) / rowBytes
        let needle = "zqxjk-needle"
        let alphabet = "abcdefghijklmnopqrstuvwxyz0123456789"
        let base = String(String(repeating: alphabet, count: rowBytes / alphabet.count + 1).prefix(rowBytes))

        var lines: [FindLine] = []
        lines.reserveCapacity(rowCount)
        for index in 0..<rowCount {
            var text = base
            if index == rowCount - 1 {
                text = String(base.prefix(rowBytes - needle.count)) + needle
            }
            lines.append(line(UInt64(index), text))
        }

        var session = FindSession()
        session.setContent(lines, version: 1)

        let updateStart = cpuTime()
        session.update(query: needle)
        let updateElapsed = cpuTime() - updateStart
        check(
            "find: 10 MiB query update never scans",
            updateElapsed < 0.05 && session.scannedLineCount == 0
        )

        var maxStep: TimeInterval = 0
        var steps = 0
        var searching = session.isSearching
        while searching, steps < 5000 {
            let stepStart = cpuTime()
            searching = session.searchStep(budgetSeconds: 0.004)
            maxStep = max(maxStep, cpuTime() - stepStart)
            steps += 1
        }
        check(
            "find: 10 MiB search completes in slices",
            !searching && session.phase == .finished && steps > 1
        )
        check("find: 10 MiB search finds the trailing needle", session.matchCount == 1)
        check(
            "find: each 10 MiB slice stays near its budget",
            maxStep < 0.05
        )
    }

    private static func returnEvent(shift: Bool) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: shift ? [.shift] : [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        )
    }

    private static func cpuTime() -> TimeInterval {
        var value = timespec()
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &value)
        return TimeInterval(value.tv_sec) + TimeInterval(value.tv_nsec) / 1_000_000_000
    }

    @MainActor
    private final class FakeFindSource: FindContentSource {
        var findContentVersion: UInt64
        var lines: [FindLine]

        init(version: UInt64, lines: [FindLine]) {
            self.findContentVersion = version
            self.lines = lines
        }

        func findContentLines() -> [FindLine] {
            lines
        }
    }
}
