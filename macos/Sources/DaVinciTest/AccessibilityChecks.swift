import AppKit
import DaVinciKit
import Foundation

@MainActor
private final class RecordingAnnouncer: AccessibilityAnnouncer {
    var announced: [AccessibilityAnnouncement] = []

    func announce(_ announcement: AccessibilityAnnouncement) {
        announced.append(announcement)
    }
}

@MainActor
private final class ManualScheduler: AccessibilityAnnouncementScheduler {
    private struct Item {
        let delay: TimeInterval
        let action: @MainActor @Sendable () -> Void
    }

    private var items: [Item] = []

    var pendingCount: Int { items.count }
    var nextDelay: TimeInterval? { items.first?.delay }

    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        items.append(Item(delay: delay, action: action))
    }

    func runNext() {
        guard !items.isEmpty else { return }
        items.removeFirst().action()
    }
}

@MainActor
private final class TestClock {
    var now: TimeInterval

    init(now: TimeInterval) {
        self.now = now
    }
}

@MainActor
enum AccessibilityChecks {
    static func run(_ check: (String, Bool) -> Void) {
        textProjectionChecks(check)
        cursorChecks(check)
        selectionChecks(check)
        boundChecks(check)
        announcementChecks(check)
        bridgeChecks(check)
        paneChecks(check)
        displayChecks(check)
    }

    private static func line(_ id: UInt64, _ text: String, wrapped: Bool = false) -> TerminalLine {
        TerminalLine(id: LineID(id), text: text, isWrapped: wrapped)
    }

    private static func point(_ id: UInt64, _ column: Int) -> SelectionPoint {
        SelectionPoint(line: LineID(id), column: column)
    }

    private static func wideLine() -> TerminalLine {
        TerminalLine(
            id: LineID(1),
            cells: [
                TerminalCell(text: "a", width: 1),
                TerminalCell(text: "世", width: 2),
                .continuation,
                TerminalCell(text: "b", width: 1),
            ]
        )
    }

    private static func textProjectionChecks(_ check: (String, Bool) -> Void) {
        let rows = [line(1, "abc"), line(2, "de")]
        let projection = AccessibleTerminalText(lines: rows)
        check("accessibility: lines join with a newline", projection.text == "abc\nde")
        check(
            "accessibility: first line range",
            projection.range(of: LineID(1)) == NSRange(location: 0, length: 3)
        )
        check(
            "accessibility: second line range follows the newline",
            projection.range(of: LineID(2)) == NSRange(location: 4, length: 2)
        )
        check("accessibility: line text at an offset", projection.lineText(at: 4) == "de")
        check("accessibility: line number at an offset", projection.lineNumber(at: 4) == 1)
        check("accessibility: missing line has no range", projection.range(of: LineID(9)) == nil)

        let wrapped = AccessibleTerminalText(
            lines: [line(1, "abc", wrapped: true), line(2, "def")]
        )
        check("accessibility: soft wrap joins without a newline", wrapped.text == "abcdef")
        check(
            "accessibility: wrapped line range",
            wrapped.range(of: LineID(1)) == NSRange(location: 0, length: 3)
        )
        check(
            "accessibility: continuation range",
            wrapped.range(of: LineID(2)) == NSRange(location: 3, length: 3)
        )

        let wide = AccessibleTerminalText(lines: [wideLine()])
        check("accessibility: wide glyph projects its text", wide.text == "a世b")
        check(
            "accessibility: wide glyph range is UTF-16 length",
            wide.range(of: LineID(1)) == NSRange(location: 0, length: 3)
        )

        let trimmed = AccessibleTerminalText(lines: [line(1, "ab   ")])
        check("accessibility: trailing blank cells are trimmed", trimmed.text == "ab")
        check(
            "accessibility: trimmed range excludes padding",
            trimmed.range(of: LineID(1)) == NSRange(location: 0, length: 2)
        )

        let blankCells = TerminalLine(
            id: LineID(1),
            cells: [
                TerminalCell(text: "a", width: 1),
                TerminalCell(text: "b", width: 1),
                .blank,
                .blank,
            ],
            isWrapped: true
        )
        let wrappedBlanks = AccessibleTerminalText(
            lines: [blankCells, line(2, "cd")]
        )
        check(
            "accessibility: blanks inside a soft wrap are real text",
            wrappedBlanks.text == "ab  cd"
        )

        let emoji = TerminalLine(
            id: LineID(1),
            cells: [
                TerminalCell(text: "👍", width: 2),
                .continuation,
                TerminalCell(text: "x", width: 1),
            ]
        )
        let emojiText = AccessibleTerminalText(lines: [emoji])
        check("accessibility: surrogate pair projects once", emojiText.text == "👍x")
        check(
            "accessibility: offset inside a surrogate pair is the cell start",
            emojiText.point(atOffset: 1) == point(1, 0)
        )
    }

    private static func cursorChecks(_ check: (String, Bool) -> Void) {
        let rows = [line(1, "abc"), line(2, "de")]
        let atStart = AccessibleTerminalText(
            lines: rows,
            cursor: AccessibleCursor(line: LineID(1), column: 0)
        )
        check("accessibility: cursor at line start", atStart.cursorOffset == 0)

        let onSecond = AccessibleTerminalText(
            lines: rows,
            cursor: AccessibleCursor(line: LineID(2), column: 1)
        )
        check("accessibility: cursor maps through the newline", onSecond.cursorOffset == 5)

        let missing = AccessibleTerminalText(
            lines: rows,
            cursor: AccessibleCursor(line: LineID(9), column: 0)
        )
        check("accessibility: cursor on a missing line is absent", missing.cursorOffset == nil)

        let wide = AccessibleTerminalText(
            lines: [wideLine()],
            cursor: AccessibleCursor(line: LineID(1), column: 2)
        )
        check("accessibility: wide cursor sits after the glyph", wide.cursorOffset == 2)

        let clamped = AccessibleTerminalText(
            lines: [line(1, "ab")],
            cursor: AccessibleCursor(line: LineID(1), column: 99)
        )
        check("accessibility: cursor past the end is clamped", clamped.cursorOffset == 2)
    }

    private static func selectionChecks(_ check: (String, Bool) -> Void) {
        let rows = [line(1, "hello world")]
        var model = SelectionModel()
        model.begin(at: point(1, 0))
        model.extend(to: point(1, 5))
        model.endDrag()
        let sameLine = AccessibleTerminalText(lines: rows, selection: model)
        check("accessibility: same-line selection text", sameLine.selectedText == "hello")
        check(
            "accessibility: same-line selection range",
            sameLine.selectionRange == NSRange(location: 0, length: 5)
        )

        let multiRows = [line(1, "abc"), line(2, "def")]
        var multi = SelectionModel()
        multi.begin(at: point(1, 1))
        multi.extend(to: point(2, 2))
        multi.endDrag()
        let multiText = AccessibleTerminalText(lines: multiRows, selection: multi)
        check(
            "accessibility: selection matches the model",
            multiText.selectedText == multi.text(in: multiRows)
        )
        check("accessibility: multi-line selection text", multiText.selectedText == "bc\nde")
        check(
            "accessibility: multi-line selection range",
            multiText.selectionRange == NSRange(location: 1, length: 5)
        )

        var reverse = SelectionModel()
        reverse.begin(at: point(2, 2))
        reverse.extend(to: point(1, 1))
        reverse.endDrag()
        let reversed = AccessibleTerminalText(lines: multiRows, selection: reverse)
        check(
            "accessibility: reverse selection matches the model",
            reversed.selectedText == reverse.text(in: multiRows)
        )

        let wrappedRows = [line(1, "abc", wrapped: true), line(2, "def")]
        var wrapped = SelectionModel()
        wrapped.begin(at: point(1, 0))
        wrapped.extend(to: point(2, 3))
        wrapped.endDrag()
        let wrappedText = AccessibleTerminalText(lines: wrappedRows, selection: wrapped)
        check(
            "accessibility: wrapped selection matches the model",
            wrappedText.selectedText == wrapped.text(in: wrappedRows)
        )
        check("accessibility: wrapped selection text", wrappedText.selectedText == "abcdef")

        let wideRows = [wideLine()]
        var wide = SelectionModel()
        wide.begin(at: point(1, 2))
        wide.extend(to: point(1, 4))
        wide.endDrag()
        let wideText = AccessibleTerminalText(lines: wideRows, selection: wide)
        check(
            "accessibility: wide selection matches the model",
            wideText.selectedText == wide.text(in: wideRows)
        )
        check("accessibility: wide selection starts outside the glyph", wideText.selectedText == "世b")

        var wideStart = SelectionModel()
        wideStart.begin(at: point(1, 0))
        wideStart.extend(to: point(1, 2))
        wideStart.endDrag()
        let wideStartText = AccessibleTerminalText(lines: wideRows, selection: wideStart)
        check(
            "accessibility: wide selection end snaps past the glyph",
            wideStartText.selectedText == wideStart.text(in: wideRows)
        )

        var trailing = SelectionModel()
        trailing.selectAll(in: [line(1, "ab   ")])
        let trailingText = AccessibleTerminalText(
            lines: [line(1, "ab   ")],
            selection: trailing
        )
        check(
            "accessibility: selection trims trailing padding",
            trailingText.selectedText == "ab"
        )

        var missing = SelectionModel()
        missing.begin(at: point(1, 0))
        missing.extend(to: point(9, 2))
        missing.endDrag()
        let missingText = AccessibleTerminalText(lines: rows, selection: missing)
        check(
            "accessibility: selection with a missing endpoint is absent",
            missingText.selectionRange == nil && missingText.selectedText == nil
        )

        let noSelection = AccessibleTerminalText(lines: rows)
        check("accessibility: empty selection has no range", noSelection.selectionRange == nil)
    }

    private static func boundChecks(_ check: (String, Bool) -> Void) {
        let rows = (1...5).map { index in line(UInt64(index), "line\(index)") }
        let bounded = AccessibleTerminalText(lines: rows, maxLines: 2)
        check("accessibility: keeps the newest lines", bounded.text == "line4\nline5")
        check("accessibility: drops old ranges", bounded.range(of: LineID(1)) == nil)

        let cursor = AccessibleTerminalText(
            lines: rows,
            cursor: AccessibleCursor(line: LineID(1), column: 0),
            maxLines: 2
        )
        check("accessibility: cursor outside the window is absent", cursor.cursorOffset == nil)

        let all = AccessibleTerminalText(lines: rows, maxLines: 0)
        check("accessibility: maxLines zero keeps everything", all.range(of: LineID(1)) != nil)
    }

    private static func announcementChecks(_ check: (String, Bool) -> Void) {
        let sanitized = AccessibilityAnnouncementText.sanitized("  a\nb\tc  ")
        check("accessibility: control characters become spaces", sanitized == "a b c")

        let long = String(repeating: "x", count: AccessibilityAnnouncementText.maxCharacters + 20)
        let truncated = AccessibilityAnnouncementText.sanitized(long)
        check(
            "accessibility: announcements are bounded",
            truncated.count == AccessibilityAnnouncementText.maxCharacters + 3
                && truncated.hasSuffix("...")
        )

        let empty = AccessibilityAnnouncement(text: "\u{0}\n")
        check("accessibility: blank announcement is empty", empty.isEmpty)

        var limiter = AccessibilityAnnouncementLimiter(minimumInterval: 0.5)
        let first = limiter.offer(
            AccessibilityAnnouncement(text: "one", priority: .medium),
            at: 10
        )
        check("accessibility: first announcement is immediate", first?.text == "one")
        check("accessibility: nothing pending after an immediate offer", limiter.pendingAnnouncement == nil)

        let coalesced = limiter.offer(
            AccessibilityAnnouncement(text: "two", priority: .medium),
            at: 10.1
        )
        check("accessibility: a rapid announcement coalesces", coalesced == nil)
        check("accessibility: newest announcement replaces the pending one", limiter.pendingAnnouncement?.text == "two")
        check("accessibility: deadline is one interval after delivery", limiter.nextDeadline == 10.5)

        check("accessibility: pending waits for the interval", limiter.takePending(at: 10.4) == nil)
        check("accessibility: pending flushes at the interval", limiter.takePending(at: 10.5)?.text == "two")
        check("accessibility: nothing pending after flush", limiter.pendingAnnouncement == nil)

        _ = limiter.offer(AccessibilityAnnouncement(text: "three"), at: 10.6)
        _ = limiter.offer(
            AccessibilityAnnouncement(text: "low", priority: .low),
            at: 10.7
        )
        check("accessibility: lower priority does not replace pending", limiter.pendingAnnouncement?.text == "three")
        _ = limiter.offer(
            AccessibilityAnnouncement(text: "high", priority: .high),
            at: 10.8
        )
        check("accessibility: higher priority replaces pending", limiter.pendingAnnouncement?.text == "high")

        limiter.reset()
        check("accessibility: reset clears the limit", limiter.offer(
            AccessibilityAnnouncement(text: "again"),
            at: 11
        )?.text == "again")
    }

    private static func bridgeChecks(_ check: (String, Bool) -> Void) {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let announcer = RecordingAnnouncer()
        let scheduler = ManualScheduler()
        let clock = TestClock(now: 100)
        let bridge = TerminalAccessibilityBridge(
            view: view,
            minimumAnnouncementInterval: 0.5,
            announcer: announcer,
            scheduler: scheduler,
            clock: { clock.now }
        )

        check("accessibility: view is a text area", view.accessibilityRole() == .textArea)
        check("accessibility: view is enabled", view.isAccessibilityEnabled())
        check("accessibility: view carries the label", view.accessibilityLabel() == "Terminal output")

        let rows = [line(1, "hello world")]
        var model = SelectionModel()
        model.begin(at: point(1, 0))
        model.extend(to: point(1, 5))
        model.endDrag()
        bridge.update(
            lines: rows,
            cursor: AccessibleCursor(line: LineID(1), column: 11),
            selection: model
        )
        check("accessibility: view value is the projected text", view.accessibilityValue() as? String == "hello world")
        check("accessibility: view selection range", view.accessibilitySelectedTextRange() == NSRange(location: 0, length: 5))
        check("accessibility: view selected text", view.accessibilitySelectedText() == "hello")

        bridge.update(
            lines: rows,
            cursor: AccessibleCursor(line: LineID(1), column: 3),
            selection: SelectionModel()
        )
        check(
            "accessibility: cursor shows as a zero-length range",
            view.accessibilitySelectedTextRange() == NSRange(location: 3, length: 0)
        )
        check("accessibility: cursor clears selected text", view.accessibilitySelectedText() == "")

        bridge.label = "build shell"
        check("accessibility: label updates the view", view.accessibilityLabel() == "build shell")

        let options = AccessibilityDisplayOptions(reduceMotion: true, increaseContrast: true)
        bridge.setOptions(options)
        check("accessibility: options are stored", bridge.options == options)

        check("accessibility: first announcement is spoken", bridge.announce("first", priority: .medium))
        check("accessibility: first announcement reaches the announcer", announcer.announced.map(\.text) == ["first"])

        check("accessibility: rapid announcement is deferred", bridge.announce("second", priority: .medium) == false)
        check("accessibility: deferred announcement is not spoken", announcer.announced.count == 1)
        check("accessibility: deferred announcement is scheduled", scheduler.pendingCount == 1)
        check("accessibility: schedule uses the remaining interval", scheduler.nextDelay == 0.5)

        clock.now = 100.5
        scheduler.runNext()
        check("accessibility: deferred announcement flushes", announcer.announced.map(\.text) == ["first", "second"])

        let focusBridge = TerminalAccessibilityBridge(
            view: NSView(),
            announcer: RecordedFocusAnnouncer(announcer),
            scheduler: ManualScheduler(),
            clock: { 0 }
        )
        var registry = PaneAccessibilityRegistry(entries: [
            PaneAccessibilityEntry(
                id: PaneAccessibilityID("a"),
                label: PaneAccessibilityLabel(title: "shell")
            ),
            PaneAccessibilityEntry(
                id: PaneAccessibilityID("b"),
                label: PaneAccessibilityLabel(title: "server")
            ),
        ])
        let focus = registry.moveNext()!
        check("accessibility: focus announcement is spoken", focusBridge.announceFocus(focus))
        check(
            "accessibility: focus announcement names the pane",
            announcer.announced.last?.text == focus.spokenLabel
        )

        let container = NSView()
        PaneAccessibilityApplier.applyContainer(
            PaneAccessibilityDescriptor(
                id: PaneAccessibilityID("a"),
                index: 0,
                total: 2,
                label: PaneAccessibilityLabel(title: "shell", status: "running")
            ),
            to: container
        )
        check("accessibility: container is a group", container.accessibilityRole() == .group)
        check(
            "accessibility: container label is positional",
            container.accessibilityLabel() == "Terminal 1 of 2, shell, running"
        )
        check("accessibility: container value carries status", container.accessibilityValue() as? String == "running")
        check(
            "accessibility: container help explains panes",
            (container.accessibilityHelp() ?? "").contains("terminal")
        )

        let textArea = NSView()
        PaneAccessibilityApplier.applyTextArea(
            PaneAccessibilityDescriptor(
                id: PaneAccessibilityID("b"),
                index: 1,
                total: 2,
                label: PaneAccessibilityLabel(title: "docs", isTerminal: false)
            ),
            to: textArea
        )
        check("accessibility: pane text area role", textArea.accessibilityRole() == .textArea)
        check(
            "accessibility: pane text area help",
            (textArea.accessibilityHelp() ?? "").contains("Web page")
        )
    }

    private static func paneChecks(_ check: (String, Bool) -> Void) {
        func entry(_ id: String, _ title: String, terminal: Bool = true) -> PaneAccessibilityEntry {
            PaneAccessibilityEntry(
                id: PaneAccessibilityID(id),
                label: PaneAccessibilityLabel(title: title, isTerminal: terminal)
            )
        }

        var registry = PaneAccessibilityRegistry(entries: [
            entry("a", "shell"),
            entry("b", "server"),
            entry("c", "docs", terminal: false),
        ])
        check("accessibility: pane total", registry.total == 3)
        check("accessibility: no pane is focused yet", registry.focused == nil)

        let first = registry.moveNext()
        check(
            "accessibility: next from nothing starts at the first pane",
            first?.id == PaneAccessibilityID("a") && first?.index == 0
        )
        check("accessibility: spoken label names position", first?.spokenLabel == "Terminal 1 of 3, shell")
        check("accessibility: focus announcement is high priority", first?.announcement.priority == .high)

        check("accessibility: next moves forward", registry.moveNext()?.id == PaneAccessibilityID("b"))
        check("accessibility: next wraps at the end", registry.moveNext()?.id == PaneAccessibilityID("c"))
        check("accessibility: previous wraps at the start", registry.movePrevious()?.id == PaneAccessibilityID("b"))
        check("accessibility: focus by id", registry.focus(PaneAccessibilityID("a"))?.index == 0)
        check("accessibility: unknown focus is rejected", registry.focus(PaneAccessibilityID("z")) == nil)
        check("accessibility: rejected focus keeps the old pane", registry.focused == PaneAccessibilityID("a"))
        check("accessibility: browser role is spoken", registry.spokenLabel(at: 2) == "Browser 3 of 3, docs")
        check("accessibility: label out of range", registry.spokenLabel(at: 9) == nil)

        registry.setEntries([entry("b", "server")])
        check("accessibility: removing the focused pane clears focus", registry.focused == nil)
        check("accessibility: focused index follows entries", registry.focusedIndex == nil)

        var empty = PaneAccessibilityRegistry()
        check("accessibility: empty registry cannot move", empty.moveNext() == nil && empty.movePrevious() == nil)

        let label = PaneAccessibilityLabel(title: "shell", detail: "/tmp", status: "running")
        check(
            "accessibility: label joins name, detail and status",
            label.spoken(index: 1, total: 1) == "Terminal 1 of 1, shell, /tmp, running"
        )

        let descriptor = PaneAccessibilityDescriptor(
            id: PaneAccessibilityID("a"),
            index: 0,
            total: 1,
            label: label
        )
        check(
            "accessibility: descriptor help names the pane kind",
            descriptor.containerHelp.contains("terminal")
        )
        check(
            "accessibility: terminal help explains typing",
            descriptor.textAreaHelp.contains("Type to send a command")
        )
    }

    private static func displayChecks(_ check: (String, Bool) -> Void) {
        let standard = AccessibilityDisplayOptions.standard
        check(
            "accessibility: reduced motion zeroes duration",
            AccessibilityMotion.duration(0.25, options: .init(reduceMotion: true)) == 0
        )
        check(
            "accessibility: motion duration is kept",
            AccessibilityMotion.duration(0.25, options: standard) == 0.25
        )
        check(
            "accessibility: negative duration is clamped",
            AccessibilityMotion.duration(-1, options: standard) == 0
        )

        let light = AccessibleColor(red: 0.75, green: 0.75, blue: 0.75)
        let enhanced = light.enhanced(against: .white)
        check(
            "accessibility: contrast reaches the minimum",
            enhanced.contrastRatio(with: .white) >= 7
        )
        check(
            "accessibility: contrast improves",
            enhanced.contrastRatio(with: .white) > light.contrastRatio(with: .white)
        )
        check(
            "accessibility: already legible colours are unchanged",
            AccessibleColor.black.enhanced(against: .white) == .black
        )

        let dark = AccessibleColor(red: 0.2, green: 0.2, blue: 0.2)
        check(
            "accessibility: dark text is lightened on a dark background",
            dark.enhanced(against: .black).contrastRatio(with: .black) >= 7
        )

        let clamped = AccessibleColor(red: 2, green: -1, blue: .nan)
        check(
            "accessibility: colour components are clamped",
            clamped == AccessibleColor(red: 1, green: 0, blue: 0)
        )
    }
}

@MainActor
private final class RecordedFocusAnnouncer: AccessibilityAnnouncer {
    private let target: RecordingAnnouncer

    init(_ target: RecordingAnnouncer) {
        self.target = target
    }

    func announce(_ announcement: AccessibilityAnnouncement) {
        target.announce(announcement)
    }
}
