import AppKit
import DaVinciKit
import Foundation
@testable import Workspace

@MainActor
enum InteractionChecks {
    static func run(_ check: (String, Bool) -> Void) {
        selectionChecks(check)
        keyboardSelectionChecks(check)
        selectionGestureChecks(check)
        selectionGestureDragChecks(check)
        selectionScrollbackChecks(check)
        scrollChecks(check)
        pasteChecks(check)
        pasteSafetyChecks(check)
        scrollKeepsSelectionChecks(check)
        commandChecks(check)
        paneHeaderChecks(check)
    }

    private static func line(
        _ id: UInt64,
        _ text: String,
        wrapped: Bool = false,
        semantic: TerminalLineSemantic = .output
    ) -> TerminalLine {
        TerminalLine(id: LineID(id), text: text, isWrapped: wrapped, semantic: semantic)
    }

    private static func point(_ id: UInt64, _ column: Int) -> SelectionPoint {
        SelectionPoint(line: LineID(id), column: column)
    }

    private static func approx(_ lhs: Double, _ rhs: Double, _ epsilon: Double = 1e-9) -> Bool {
        abs(lhs - rhs) < epsilon
    }

    private static func selectionChecks(_ check: (String, Bool) -> Void) {
        var model = SelectionModel()
        let row = [line(1, "hello world")]
        model.begin(at: point(1, 0))
        model.extend(to: point(1, 5))
        model.endDrag()
        check("selection: same-line range", model.text(in: row) == "hello")

        var reverse = SelectionModel()
        reverse.begin(at: point(1, 5))
        reverse.extend(to: point(1, 0))
        reverse.endDrag()
        check("selection: reverse drag normalizes", reverse.text(in: row) == "hello")

        var multi = SelectionModel()
        let rows = [line(1, "abc"), line(2, "def")]
        multi.begin(at: point(1, 1))
        multi.extend(to: point(2, 2))
        multi.endDrag()
        check("selection: multi-line joins with newline", multi.text(in: rows) == "bc\nde")

        var trailing = SelectionModel()
        let padded = [line(1, "ab   ")]
        trailing.begin(at: point(1, 0))
        trailing.extend(to: point(1, padded[0].cells.count))
        trailing.endDrag()
        check("selection: trailing blank cells trimmed", trailing.text(in: padded) == "ab")

        var wrapped = SelectionModel()
        let wrappedRows = [line(1, "abc", wrapped: true), line(2, "def")]
        wrapped.begin(at: point(1, 0))
        wrapped.extend(to: point(2, 3))
        wrapped.endDrag()
        check("selection: wrapped lines join without newline", wrapped.text(in: wrappedRows) == "abcdef")

        var wide = SelectionModel()
        let wideLine = TerminalLine(
            id: LineID(1),
            cells: [
                TerminalCell(text: "a", width: 1),
                TerminalCell(text: "世", width: 2),
                .continuation,
                TerminalCell(text: "b", width: 1),
            ]
        )
        wide.begin(at: point(1, 2))
        wide.extend(to: point(1, 4))
        wide.endDrag()
        check("selection: start snaps out of a wide glyph", wide.text(in: [wideLine]) == "世b")

        var half = SelectionModel()
        half.begin(at: point(1, 0))
        half.extend(to: point(1, 2))
        half.endDrag()
        check("selection: end snaps out of a wide glyph", half.text(in: [wideLine]) == "a世")

        var all = SelectionModel()
        let allRows = [line(1, "a"), line(2, "b"), line(3, "c")]
        all.selectAll(in: allRows)
        check("selection: select all", all.text(in: allRows) == "a\nb\nc")

        var empty = SelectionModel()
        empty.begin(at: point(1, 2))
        empty.endDrag()
        check("selection: zero length is empty text", empty.text(in: row) == "")

        var missing = SelectionModel()
        missing.begin(at: point(9, 0))
        missing.extend(to: point(9, 2))
        missing.endDrag()
        check("selection: missing endpoint yields nil", missing.text(in: row) == nil)

        var cleared = SelectionModel()
        cleared.begin(at: point(1, 0))
        cleared.extend(to: point(1, 2))
        cleared.clear()
        check("selection: clear removes the range", cleared.text(in: row) == nil)
    }

    private static func selectionGestureChecks(_ check: (String, Bool) -> Void) {
        let words = [line(1, "hello world")]

        var word = SelectionModel()
        word.begin(at: point(1, 0), clickCount: 2, in: words)
        check("selection word: first word", word.text(in: words) == "hello")
        word.begin(at: point(1, 7), clickCount: 2, in: words)
        check("selection word: second word", word.text(in: words) == "world")

        let paths = [line(1, "foo-bar/baz.txt:1")]
        var pathWord = SelectionModel()
        pathWord.begin(at: point(1, 0), clickCount: 2, in: paths)
        check(
            "selection word: slash, dot and hyphen stay in a word",
            pathWord.text(in: paths) == "foo-bar/baz.txt"
        )
        pathWord.begin(at: point(1, 16), clickCount: 2, in: paths)
        check("selection word: colon ends the word", pathWord.text(in: paths) == "1")
        pathWord.begin(at: point(1, 15), clickCount: 2, in: paths)
        check("selection word: punctuation run is selectable", pathWord.text(in: paths) == ":")

        var space = SelectionModel()
        space.begin(at: point(1, 5), clickCount: 2, in: words)
        check(
            "selection word: whitespace resolves to its run",
            space.anchor == point(1, 5) && space.focus == point(1, 6)
        )

        var gesture = SelectionGesture()
        check(
            "selection gesture: default click table",
            gesture.kind(forClickCount: 1) == .character
                && gesture.kind(forClickCount: 2) == .word
                && gesture.kind(forClickCount: 3) == .line
                && gesture.kind(forClickCount: 9) == .line
        )
        gesture.doubleClick = .line
        gesture.tripleClick = .word
        check(
            "selection gesture: caller table replaces the defaults",
            gesture.kind(forClickCount: 2) == .line
                && gesture.kind(forClickCount: 3) == .word
        )

        let acrossWrap = [line(1, "hel", wrapped: true), line(2, "lo world")]
        var wrapWord = SelectionModel()
        wrapWord.begin(at: point(1, 0), clickCount: 2, in: acrossWrap)
        check("selection word: crosses a soft wrap", wrapWord.text(in: acrossWrap) == "hello")
        wrapWord.begin(at: point(2, 1), clickCount: 2, in: acrossWrap)
        check("selection word: continuation line resolves the whole word", wrapWord.text(in: acrossWrap) == "hello")
        wrapWord.begin(at: point(2, 7), clickCount: 2, in: acrossWrap)
        check("selection word: second word after a wrap", wrapWord.text(in: acrossWrap) == "world")

        let classChange = [line(1, "foo", wrapped: true), line(2, " bar")]
        var classWord = SelectionModel()
        classWord.begin(at: point(2, 2), clickCount: 2, in: classChange)
        check("selection word: wrap does not merge unlike classes", classWord.text(in: classChange) == "bar")
        classWord.begin(at: point(1, 1), clickCount: 2, in: classChange)
        check("selection word: reverse wrap stops at the class change", classWord.text(in: classChange) == "foo")

        let hardBreak = [line(1, "hel"), line(2, "lo")]
        var hardWord = SelectionModel()
        hardWord.begin(at: point(1, 0), clickCount: 2, in: hardBreak)
        check("selection word: hard break ends the word", hardWord.text(in: hardBreak) == "hel")

        let manyWraps = [
            line(1, "ab", wrapped: true),
            line(2, "cd", wrapped: true),
            line(3, "ef"),
        ]
        var manyWrapWord = SelectionModel()
        manyWrapWord.begin(at: point(3, 1), clickCount: 2, in: manyWraps)
        check("selection word: crosses several soft wraps", manyWrapWord.text(in: manyWraps) == "abcdef")

        let wide = TerminalLine(
            id: LineID(1),
            cells: [
                TerminalCell(text: "a", width: 1),
                TerminalCell(text: "世", width: 2),
                .continuation,
                TerminalCell(text: "b", width: 1),
            ]
        )
        var wideWord = SelectionModel()
        wideWord.begin(at: point(1, 2), clickCount: 2, in: [wide])
        check("selection word: continuation cell resolves the whole glyph", wideWord.text(in: [wide]) == "a世b")

        let logical = [
            line(1, "abc", wrapped: true),
            line(2, "def"),
            line(3, "ghi", wrapped: true),
            line(4, "jkl"),
        ]
        var lineSelection = SelectionModel()
        lineSelection.begin(at: point(2, 1), clickCount: 3, in: logical)
        check("selection line: first logical line", lineSelection.text(in: logical) == "abcdef")
        lineSelection.begin(at: point(3, 0), clickCount: 3, in: logical)
        check("selection line: second logical line", lineSelection.text(in: logical) == "ghijkl")
        lineSelection.begin(at: point(4, 2), clickCount: 4, in: logical)
        check("selection line: repeats stay on the last line", lineSelection.text(in: logical) == "ghijkl")

        let padded = [line(1, "ab   ")]
        var paddedLine = SelectionModel()
        paddedLine.begin(at: point(1, 0), clickCount: 3, in: padded)
        check("selection line: trailing blanks trimmed", paddedLine.text(in: padded) == "ab")

        var wideLine = SelectionModel()
        wideLine.begin(at: point(1, 0), clickCount: 3, in: [wide])
        check("selection line: wide cells kept whole", wideLine.text(in: [wide]) == "a世b")

        let blockRows = [
            line(1, "abcdef"),
            TerminalLine(
                id: LineID(2),
                cells: [
                    TerminalCell(text: "1", width: 1),
                    TerminalCell(text: "2", width: 1),
                    TerminalCell(text: "世", width: 2),
                    .continuation,
                    TerminalCell(text: "世", width: 2),
                    .continuation,
                ]
            ),
        ]
        var block = SelectionModel()
        block.begin(at: point(1, 1), kind: .block, in: blockRows)
        block.drag(to: point(2, 5), in: blockRows)
        block.endDrag()
        check("selection block: rectangle across rows and wide cells", block.text(in: blockRows) == "bcde\n2世世")

        var reverseBlock = SelectionModel()
        reverseBlock.begin(at: point(2, 5), kind: .block, in: blockRows)
        reverseBlock.drag(to: point(1, 1), in: blockRows)
        reverseBlock.endDrag()
        check("selection block: corners normalize", reverseBlock.text(in: blockRows) == "bcde\n2世世")

        let blockPadded = [line(1, "ab  "), line(2, "cd  ")]
        var paddedBlock = SelectionModel()
        paddedBlock.begin(at: point(1, 0), kind: .block, in: blockPadded)
        paddedBlock.drag(to: point(2, 4), in: blockPadded)
        paddedBlock.endDrag()
        check("selection block: each row trims its own blanks", paddedBlock.text(in: blockPadded) == "ab\ncd")

        let blockWrap = [line(1, "abcd", wrapped: true), line(2, "efgh")]
        var wrappedBlock = SelectionModel()
        wrappedBlock.begin(at: point(1, 0), kind: .block, in: blockWrap)
        wrappedBlock.drag(to: point(2, 2), in: blockWrap)
        wrappedBlock.endDrag()
        check("selection block: wraps stay physical rows", wrappedBlock.text(in: blockWrap) == "ab\nef")

        var wideStartBlock = SelectionModel()
        wideStartBlock.begin(at: point(1, 2), kind: .block, in: [wide])
        wideStartBlock.drag(to: point(1, 4), in: [wide])
        wideStartBlock.endDrag()
        check("selection block: edge snaps out of a wide glyph", wideStartBlock.text(in: [wide]) == "世b")

        let threeLines = [line(1, "aa"), line(2, "bb"), line(3, "cc")]

        var shift = SelectionModel()
        shift.begin(at: point(1, 0))
        shift.extend(to: point(1, 2))
        shift.endDrag()
        shift.begin(at: point(1, 5), clickCount: 1, modifiers: .shift, in: words)
        check("selection shift: extends a character anchor", shift.text(in: words) == "hello")
        shift.begin(at: point(1, 3), clickCount: 1, modifiers: .shift, in: words)
        check("selection shift: second extend keeps the anchor", shift.text(in: words) == "hel")

        var shiftWordBack = SelectionModel()
        shiftWordBack.begin(at: point(1, 7), clickCount: 2, in: words)
        shiftWordBack.begin(at: point(1, 1), clickCount: 1, modifiers: .shift, in: words)
        check("selection shift: backward keeps the original word whole", shiftWordBack.text(in: words) == "hello world")

        var shiftWordForward = SelectionModel()
        shiftWordForward.begin(at: point(1, 0), clickCount: 2, in: words)
        shiftWordForward.begin(at: point(1, 8), clickCount: 1, modifiers: .shift, in: words)
        check("selection shift: forward selects whole words", shiftWordForward.text(in: words) == "hello world")

        var shiftLineBack = SelectionModel()
        shiftLineBack.begin(at: point(2, 0), clickCount: 3, in: threeLines)
        shiftLineBack.begin(at: point(1, 1), clickCount: 1, modifiers: .shift, in: threeLines)
        check("selection shift: backward keeps lines whole", shiftLineBack.text(in: threeLines) == "aa\nbb")

        var shiftLineForward = SelectionModel()
        shiftLineForward.begin(at: point(2, 0), clickCount: 3, in: threeLines)
        shiftLineForward.begin(at: point(3, 1), clickCount: 1, modifiers: .shift, in: threeLines)
        check("selection shift: forward selects whole lines", shiftLineForward.text(in: threeLines) == "bb\ncc")

        let outputLines = [
            line(1, "$ ", semantic: .prompt),
            line(2, "make", semantic: .input),
            line(3, "out one ", wrapped: true),
            line(4, "two"),
            line(5, "$ ", semantic: .prompt),
            line(6, "ls", semantic: .input),
            line(7, "file"),
        ]
        var output = SelectionModel()
        output.begin(at: point(3, 1), kind: .output, in: outputLines)
        check("selection output: stops at prompt bounds", output.text(in: outputLines) == "out one two")
        output.begin(at: point(7, 1), kind: .output, in: outputLines)
        check("selection output: selects the next command output", output.text(in: outputLines) == "file")
        output.begin(at: point(6, 0), kind: .output, in: outputLines)
        check(
            "selection output: a non-output line falls back to a character",
            output.kind == .character && output.text(in: outputLines) == ""
        )

        var defaultOutput = SelectionModel()
        defaultOutput.begin(at: point(1, 1), kind: .output, in: words)
        check("selection output: unmarked lines default to output", defaultOutput.text(in: words) == "hello world")
    }

    private static func selectionGestureDragChecks(_ check: (String, Bool) -> Void) {
        let words = [line(1, "hello world")]

        var wordDrag = SelectionModel()
        wordDrag.begin(at: point(1, 0), clickCount: 2, in: words)
        wordDrag.drag(to: point(1, 7), in: words)
        wordDrag.endDrag()
        check("selection drag word: forward spans both words", wordDrag.text(in: words) == "hello world")

        var wordDragBack = SelectionModel()
        wordDragBack.begin(at: point(1, 7), clickCount: 2, in: words)
        wordDragBack.drag(to: point(1, 1), in: words)
        wordDragBack.endDrag()
        check("selection drag word: backward spans both words", wordDragBack.text(in: words) == "hello world")

        var overSeparator = SelectionModel()
        overSeparator.begin(at: point(1, 0), clickCount: 2, in: words)
        overSeparator.drag(to: point(1, 5), in: words)
        check("selection drag word: separator does not collapse the range", overSeparator.text(in: words) == "hello")
        overSeparator.drag(to: point(1, 7), in: words)
        check("selection drag word: resumes past the separator", overSeparator.text(in: words) == "hello world")

        let wrapWords = [line(1, "hel", wrapped: true), line(2, "lo world")]
        var wrapDrag = SelectionModel()
        wrapDrag.begin(at: point(1, 1), clickCount: 2, in: wrapWords)
        wrapDrag.drag(to: point(2, 7), in: wrapWords)
        wrapDrag.endDrag()
        check("selection drag word: crosses a soft wrap", wrapDrag.text(in: wrapWords) == "hello world")

        let threeLines = [line(1, "aa"), line(2, "bb"), line(3, "cc")]
        var lineDrag = SelectionModel()
        lineDrag.begin(at: point(2, 0), clickCount: 3, in: threeLines)
        lineDrag.drag(to: point(1, 1), in: threeLines)
        check("selection drag line: backward keeps lines whole", lineDrag.text(in: threeLines) == "aa\nbb")
        lineDrag.drag(to: point(3, 1), in: threeLines)
        check("selection drag line: forward keeps lines whole", lineDrag.text(in: threeLines) == "bb\ncc")

        let shuffled = [line(100, "hello ", wrapped: true), line(5, "world")]
        var shuffledDrag = SelectionModel()
        shuffledDrag.begin(at: point(100, 0), clickCount: 2, in: shuffled)
        shuffledDrag.drag(to: point(5, 3), in: shuffled)
        shuffledDrag.endDrag()
        check("selection drag: direction follows row order, not line ID", shuffledDrag.text(in: shuffled) == "hello world")

        var auto = SelectionModel()
        check(
            "selection autoscroll: hidden without a drag",
            auto.autoscroll(forViewportRow: 0, viewportRows: 10) == .none
        )
        auto.begin(at: point(1, 0))
        check("selection autoscroll: top edge scrolls up", auto.autoscroll(forViewportRow: 0, viewportRows: 10) == .up)
        check("selection autoscroll: bottom edge scrolls down", auto.autoscroll(forViewportRow: 9, viewportRows: 10) == .down)
        check("selection autoscroll: middle does nothing", auto.autoscroll(forViewportRow: 5, viewportRows: 10) == .none)
        check("selection autoscroll: empty viewport does nothing", auto.autoscroll(forViewportRow: 0, viewportRows: 0) == .none)
        check(
            "selection autoscroll: wider edge band",
            auto.autoscroll(forViewportRow: 1, viewportRows: 10, edgeRows: 2) == .up
                && auto.autoscroll(forViewportRow: 8, viewportRows: 10, edgeRows: 2) == .down
                && auto.autoscroll(forViewportRow: 5, viewportRows: 10, edgeRows: 2) == .none
        )
        auto.endDrag()
        check(
            "selection autoscroll: hidden after release",
            auto.autoscroll(forViewportRow: 0, viewportRows: 10) == .none
        )
    }

    private static func selectionScrollbackChecks(_ check: (String, Bool) -> Void) {
        var lines = [line(1, "old line"), line(2, "live output")]
        var selection = SelectionModel()
        selection.begin(at: point(1, 0))
        selection.extend(to: point(1, 8))
        selection.endDrag()
        check("selection scrollback: initial text", selection.text(in: lines) == "old line")

        for id in 3...8 {
            lines.append(line(UInt64(id), "line\(id)"))
        }
        check("selection scrollback: text survives new live output", selection.text(in: lines) == "old line")

        lines.insert(line(0, "backfilled history"), at: 0)
        check("selection scrollback: text survives history backfill", selection.text(in: lines) == "old line")

        var word = SelectionModel()
        word.begin(at: point(2, 5), clickCount: 2, in: lines)
        check("selection scrollback: word selection on live text", word.text(in: lines) == "output")
        lines[2] = line(2, "live output grew")
        check("selection scrollback: word follows its line's new text", word.text(in: lines) == "output")

        lines.removeAll { $0.id == LineID(1) }
        check("selection scrollback: evicted endpoint yields nil", selection.text(in: lines) == nil)

        var missing = SelectionModel()
        missing.begin(at: point(99, 0), clickCount: 2, in: lines)
        check(
            "selection failure: missing word line falls back to a character",
            missing.kind == .character && missing.text(in: lines) == nil
        )

        var emptyCells = SelectionModel()
        let empty = TerminalLine(id: LineID(50), cells: [])
        emptyCells.begin(at: point(50, 0), clickCount: 2, in: [empty])
        check(
            "selection failure: empty line falls back to a character",
            emptyCells.kind == .character && emptyCells.text(in: [empty]) == ""
        )

        var emptyAll = SelectionModel()
        emptyAll.begin(at: point(1, 0))
        emptyAll.extend(to: point(1, 2))
        emptyAll.endDrag()
        emptyAll.selectAll(in: [])
        check("selection failure: select all of nothing clears", emptyAll.isEmpty)
    }

    private static func key(
        _ key: SelectionKeyEvent.Key,
        command: Bool = false,
        option: Bool = false,
        shift: Bool = false,
        control: Bool = false
    ) -> SelectionKeyEvent {
        SelectionKeyEvent(
            key: key,
            command: command,
            option: option,
            shift: shift,
            control: control
        )
    }

    private static func keyboardSelectionChecks(_ check: (String, Bool) -> Void) {
        let rows = [line(1, "hello world"), line(2, "second line")]
        let entry = point(1, 0)

        var idle = KeyboardSelection()
        check(
            "keyboard select: an ordinary arrow stays with the program",
            idle.handle(key(.rightArrow), at: entry, in: rows) == .ignored && !idle.isActive
        )
        check(
            "keyboard select: a plain space stays with the program",
            idle.handle(key(.space), at: entry, in: rows) == .ignored && !idle.isActive
        )
        check(
            "keyboard select: one chord enters",
            idle.handle(.entry, at: entry, in: rows) == .entered && idle.isActive
        )
        check(
            "keyboard select: entry starts an empty range at the caret",
            idle.anchor == point(1, 0) && idle.focus == point(1, 0) && !idle.hasRange
        )

        check(
            "keyboard select: arrows extend the range",
            idle.handle(key(.rightArrow), at: entry, in: rows) == .consumed
                && idle.focus == point(1, 1)
        )
        _ = idle.handle(key(.rightArrow), at: entry, in: rows)
        check("keyboard select: character range text", idle.text(in: rows) == "he")

        check(
            "keyboard select: Escape leaves and keeps the range",
            idle.handle(key(.escape), at: entry, in: rows) == .left && !idle.isActive
        )
        check("keyboard select: leaving keeps the text", idle.text(in: rows) == "he")
        check(
            "keyboard select: Escape while inactive reaches the program",
            idle.handle(key(.escape), at: entry, in: rows) == .ignored
        )

        var missing = KeyboardSelection()
        check(
            "keyboard select: entry on an evicted line is ignored",
            missing.handle(.entry, at: point(99, 0), in: rows) == .ignored && !missing.isActive
        )

        var empty = KeyboardSelection()
        check(
            "keyboard select: entry into no content is ignored",
            empty.handle(.entry, at: entry, in: []) == .ignored && !empty.isActive
        )

        let wrapped = [line(1, "abc", wrapped: true), line(2, "def")]
        var across = KeyboardSelection()
        _ = across.handle(.entry, at: point(1, 2), in: wrapped)
        _ = across.handle(key(.rightArrow), at: entry, in: wrapped)
        _ = across.handle(key(.rightArrow), at: entry, in: wrapped)
        check("keyboard select: character crosses a soft wrap", across.focus == point(2, 0))
        _ = across.handle(key(.rightArrow), at: entry, in: wrapped)
        check("keyboard select: range across a wrap joins the text", across.text(in: wrapped) == "cd")

        let wideLine = TerminalLine(
            id: LineID(1),
            cells: [
                TerminalCell(text: "a", width: 1),
                TerminalCell(text: "世", width: 2),
                .continuation,
                TerminalCell(text: "b", width: 1),
            ]
        )
        var wide = KeyboardSelection()
        _ = wide.handle(.entry, at: point(1, 2), in: [wideLine])
        check("keyboard select: entry snaps out of a wide glyph", wide.focus == point(1, 1))
        _ = wide.handle(key(.rightArrow), at: entry, in: [wideLine])
        check("keyboard select: right steps over a whole wide glyph", wide.focus == point(1, 3))
        _ = wide.handle(key(.leftArrow), at: entry, in: [wideLine])
        check("keyboard select: left snaps before the wide glyph", wide.focus == point(1, 1))
        _ = wide.handle(key(.rightArrow), at: entry, in: [wideLine])
        _ = wide.handle(key(.rightArrow), at: entry, in: [wideLine])
        check("keyboard select: wide glyph range is whole", wide.text(in: [wideLine]) == "世b")

        var word = KeyboardSelection()
        _ = word.handle(.entry, at: entry, in: rows)
        _ = word.handle(key(.rightArrow, option: true), at: entry, in: rows)
        check("keyboard select: word motion stops at the word end", word.focus == point(1, 5))
        check("keyboard select: word motion selects a whole word", word.text(in: rows) == "hello")
        _ = word.handle(key(.rightArrow, option: true), at: entry, in: rows)
        check("keyboard select: a second word motion reaches the next word end", word.focus == point(1, 11))
        _ = word.handle(key(.leftArrow, option: true), at: entry, in: rows)
        check("keyboard select: backward word motion returns to the word start", word.focus == point(1, 6))

        let wordRows = [line(1, "hello world again")]
        var wordAction = KeyboardSelection()
        _ = wordAction.handle(.entry, at: point(1, 7), in: wordRows)
        _ = wordAction.handle(key(.character("w")), at: entry, in: wordRows)
        check(
            "keyboard select: w selects the word under the focus",
            wordAction.granularity == .word && wordAction.text(in: wordRows) == "world"
        )
        _ = wordAction.handle(key(.rightArrow), at: entry, in: wordRows)
        check(
            "keyboard select: word granularity keeps words whole",
            wordAction.text(in: wordRows) == "world again"
        )

        let paths = [line(1, "foo-bar/baz.txt:1")]
        var path = KeyboardSelection()
        _ = path.handle(.entry, at: point(1, 0), in: paths)
        _ = path.handle(key(.rightArrow, option: true), at: entry, in: paths)
        check(
            "keyboard select: slashes, dots and hyphens stay in a word",
            path.text(in: paths) == "foo-bar/baz.txt"
        )
        _ = path.handle(key(.rightArrow, option: true), at: entry, in: paths)
        check("keyboard select: colon ends the word", path.text(in: paths) == "foo-bar/baz.txt:1")

        var lineAction = KeyboardSelection()
        _ = lineAction.handle(.entry, at: point(2, 1), in: wrapped)
        _ = lineAction.handle(key(.character("l")), at: entry, in: wrapped)
        check(
            "keyboard select: l selects the logical line across a wrap",
            lineAction.granularity == .line && lineAction.text(in: wrapped) == "abcdef"
        )

        let lines = [line(1, "aa"), line(2, "bb"), line(3, "cc")]
        var lineGrow = KeyboardSelection()
        _ = lineGrow.handle(.entry, at: point(2, 0), in: lines)
        _ = lineGrow.handle(key(.character("l")), at: entry, in: lines)
        _ = lineGrow.handle(key(.downArrow), at: entry, in: lines)
        check("keyboard select: line granularity grows by whole lines", lineGrow.text(in: lines) == "bb\ncc")

        var block = KeyboardSelection()
        _ = block.handle(.entry, at: point(1, 1), in: rows)
        _ = block.handle(key(.character("b")), at: entry, in: rows)
        check("keyboard select: b starts a block", block.granularity == .block)
        _ = block.handle(key(.rightArrow), at: entry, in: rows)
        _ = block.handle(key(.downArrow), at: entry, in: rows)
        check(
            "keyboard select: block motions make a rectangle",
            block.text(in: rows) == "e\ne"
        )
        _ = block.handle(key(.character("b")), at: entry, in: rows)
        check("keyboard select: b again returns to characters", block.granularity == .character)

        let outputLines = [
            line(1, "$ ", semantic: .prompt),
            line(2, "make", semantic: .input),
            line(3, "out one ", wrapped: true),
            line(4, "two"),
            line(5, "$ ", semantic: .prompt),
            line(6, "ls", semantic: .input),
            line(7, "file"),
        ]
        var output = KeyboardSelection()
        _ = output.handle(.entry, at: point(3, 1), in: outputLines)
        _ = output.handle(key(.character("o")), at: entry, in: outputLines)
        check(
            "keyboard select: o selects command output",
            output.granularity == .output && output.text(in: outputLines) == "out one two"
        )

        var all = KeyboardSelection()
        _ = all.handle(.entry, at: point(2, 1), in: rows)
        _ = all.handle(key(.character("a"), command: true), at: entry, in: rows)
        check(
            "keyboard select: Command-A selects all",
            all.text(in: rows) == "hello world\nsecond line"
        )

        var copy = KeyboardSelection()
        _ = copy.handle(.entry, at: entry, in: rows)
        _ = copy.handle(key(.rightArrow), at: entry, in: rows)
        check(
            "keyboard select: Command-C copies the range",
            copy.handle(key(.character("c"), command: true), at: entry, in: rows) == .copied("h")
        )

        var edges = KeyboardSelection()
        _ = edges.handle(.entry, at: point(1, 5), in: rows)
        _ = edges.handle(key(.leftArrow, command: true), at: entry, in: rows)
        check("keyboard select: Command-Left goes to the line start", edges.focus == point(1, 0))
        _ = edges.handle(key(.rightArrow, command: true), at: entry, in: rows)
        check("keyboard select: Command-Right goes to the line end", edges.focus == point(1, 11))
        _ = edges.handle(key(.upArrow, command: true), at: entry, in: rows)
        check("keyboard select: Command-Up goes to the start", edges.focus == point(1, 0))
        _ = edges.handle(key(.downArrow, command: true), at: entry, in: rows)
        check("keyboard select: Command-Down goes to the end", edges.focus == point(2, 11))
        _ = edges.handle(key(.home), at: entry, in: rows)
        check("keyboard select: Home goes to the line start", edges.focus == point(2, 0))
        _ = edges.handle(key(.end), at: entry, in: rows)
        check("keyboard select: End goes to the line end", edges.focus == point(2, 11))

        let shortRows = [line(1, "abcdef"), line(2, "xy")]
        var vertical = KeyboardSelection()
        _ = vertical.handle(.entry, at: point(1, 4), in: shortRows)
        _ = vertical.handle(key(.downArrow), at: entry, in: shortRows)
        check("keyboard select: down clamps to a short line", vertical.focus == point(2, 2))
        _ = vertical.handle(key(.upArrow), at: entry, in: shortRows)
        check("keyboard select: up restores the preferred column", vertical.focus == point(1, 4))

        let many = (1...10).map { line(UInt64($0), "abcdef") }
        var paging = KeyboardSelection()
        _ = paging.handle(.entry, at: point(1, 0), in: many)
        _ = paging.handle(key(.pageDown), at: entry, in: many, viewportRows: 4)
        check("keyboard select: page down moves a viewport", paging.focus == point(4, 0))
        _ = paging.handle(key(.pageUp), at: entry, in: many, viewportRows: 4)
        check("keyboard select: page up returns a viewport", paging.focus == point(1, 0))

        let logical = [line(1, "abc", wrapped: true), line(2, "def"), line(3, "ghi")]
        var logicalMove = KeyboardSelection()
        _ = logicalMove.handle(.entry, at: point(2, 1), in: logical)
        _ = logicalMove.handle(key(.upArrow, option: true), at: entry, in: logical)
        check(
            "keyboard select: Option-Up goes to the logical line start",
            logicalMove.focus == point(1, 0)
        )
        _ = logicalMove.handle(key(.downArrow, option: true), at: entry, in: logical)
        check(
            "keyboard select: Option-Down reaches the logical line end",
            logicalMove.focus == point(2, 3)
        )
        _ = logicalMove.handle(key(.downArrow, option: true), at: entry, in: logical)
        check(
            "keyboard select: Option-Down again starts the next logical line",
            logicalMove.focus == point(3, 0)
        )

        var reset = KeyboardSelection()
        _ = reset.handle(.entry, at: point(1, 2), in: rows)
        reset.cancel()
        check(
            "keyboard select: cancel leaves the mode and clears the range",
            !reset.isActive && reset.isEmpty && reset.text(in: rows) == nil
        )

        var bounded = KeyboardSelection()
        _ = bounded.handle(.entry, at: point(1, 99), in: [line(1, "ab")])
        check("keyboard select: entry clamps a column past the line end", bounded.focus == point(1, 2))
        _ = bounded.handle(key(.rightArrow), at: entry, in: [line(1, "ab")])
        check("keyboard select: right at the document end stays", bounded.focus == point(1, 2))
        _ = bounded.handle(key(.leftArrow), at: entry, in: [line(1, "ab")])
        check("keyboard select: left steps back one cell", bounded.focus == point(1, 1))
        _ = bounded.handle(key(.leftArrow), at: entry, in: [line(1, "ab")])
        check("keyboard select: left reaches the document start", bounded.focus == point(1, 0))
        _ = bounded.handle(key(.leftArrow), at: entry, in: [line(1, "ab")])
        check("keyboard select: repeated left at the document start stays", bounded.focus == point(1, 0))

        var live = KeyboardSelection()
        var liveLines = [line(1, "old line")]
        _ = live.handle(.entry, at: point(1, 0), in: liveLines)
        _ = live.handle(key(.rightArrow), at: entry, in: liveLines)
        _ = live.handle(key(.rightArrow), at: entry, in: liveLines)
        liveLines.append(line(2, "new output"))
        check("keyboard select: range survives live output", live.text(in: liveLines) == "ol")
        liveLines.removeAll { $0.id == LineID(1) }
        check("keyboard select: an evicted focus yields no text", live.text(in: liveLines) == nil)
    }

    private static func scrollChecks(_ check: (String, Bool) -> Void) {
        var scroll = ScrollModel(viewportLines: 10, totalLines: 100)
        check("scroll: starts at bottom", scroll.isAtBottom)
        check("scroll: max offset", scroll.maxOffset == 90)

        scroll.scroll(byLines: 20)
        check("scroll: target clamped to content", scroll.target == 20)

        for _ in 0..<600 {
            scroll.advance(bySeconds: 1.0 / 60.0)
        }
        let settled = !scroll.advance(bySeconds: 1.0 / 60.0)
        check("scroll: eases toward target", scroll.offset == 20 && settled)

        scroll.scroll(byLines: 10_000)
        check("scroll: clamps past the top", scroll.target == 90)
        scroll.scroll(byLines: -10_000)
        check("scroll: clamps past the bottom", scroll.target == 0)

        var scrolledBack = ScrollModel(viewportLines: 10, totalLines: 100)
        scrolledBack.scroll(toOffset: 30)
        for _ in 0..<600 {
            scrolledBack.advance(bySeconds: 1.0 / 60.0)
        }
        scrolledBack.userTyped()
        check("scroll: typing jumps to bottom", scrolledBack.isAtBottom && scrolledBack.offset == 0)
    }

    private static func pasteChecks(_ check: (String, Bool) -> Void) {
        let ascii = String(repeating: "a", count: 10)
        let chunks = PasteChunker.chunks(of: ascii, maxBytes: 4)
        check("paste: splits on the byte limit", chunks.map(\.text) == ["aaaa", "aaaa", "aa"])
        check("paste: only the final chunk is marked last", chunks.map(\.isLast) == [false, false, true])
        check("paste: ids are consecutive", chunks.map(\.id) == [1, 2, 3])
        check("paste: split text reassembles exactly", chunks.map(\.text).joined() == ascii)

        let family = "a👨‍👩‍👧‍👦b"
        let familyChunks = PasteChunker.chunks(of: family, maxBytes: 4)
        check("paste: never splits a grapheme", familyChunks.map(\.text).joined() == family)
        check("paste: oversized grapheme is sent whole", familyChunks.contains { $0.text.count == 1 && $0.text.unicodeScalars.count > 1 })

        let exact = PasteChunker.chunks(of: "abcd", maxBytes: 4)
        check("paste: exact boundary is one chunk", exact.count == 1 && exact[0].isLast)

        check("paste: empty text sends nothing", PasteChunker.chunks(of: "").isEmpty)

        let numbered = PasteChunker.chunks(of: "abcdef", startingAt: 7, maxBytes: 2)
        check("paste: ids start where asked", numbered.map(\.id) == [7, 8, 9])

        let escapeLike = "\u{1b}[200~hi\u{1b}[201~"
        check(
            "paste: client passes text raw so the daemon owns bracketed paste",
            PasteChunker.chunks(of: escapeLike).map(\.text).joined() == escapeLike
        )

        let sink = FakePasteSink()
        let sent = Paste.send(ascii, to: sink, startingAt: 4, maxBytes: 4)
        check("paste: sends each chunk to the sink", sent == 3 && sink.chunks.map(\.id) == [4, 5, 6])
        check("paste: sink receives the final flag", sink.chunks.last?.isLast == true)
    }

    private static func pasteSafetyChecks(_ check: (String, Bool) -> Void) {
        let safe = PasteSafety.assess("hello", bracketedPaste: false)
        check(
            "paste safety: single safe line sends directly",
            !safe.requiresPreview && safe.lineCount == 1 && safe.byteCount == 5
        )

        let bracketed = PasteSafety.assess("a\nb", bracketedPaste: true)
        check(
            "paste safety: bracketed multiline needs no preview",
            !bracketed.requiresPreview && bracketed.isMultiline
        )

        let multiline = PasteSafety.assess("a\nb", bracketedPaste: false)
        check(
            "paste safety: raw multiline asks for a preview",
            multiline.requiresPreview && multiline.lineCount == 2
        )

        let control = PasteSafety.assess("a\u{1b}b", bracketedPaste: false)
        check(
            "paste safety: raw control characters ask for a preview",
            control.requiresPreview && control.controlCharacterCount == 1
        )

        let bracketedControl = PasteSafety.assess("a\u{1b}b", bracketedPaste: true)
        check(
            "paste safety: bracketed control paste needs no preview",
            !bracketedControl.requiresPreview
        )

        let empty = PasteSafety.assess("", bracketedPaste: false)
        check(
            "paste safety: empty paste is direct",
            !empty.requiresPreview && empty.lineCount == 0 && !empty.isLarge
        )

        let large = PasteSafety.assess("abcd", bracketedPaste: false, largeAt: 4)
        check("paste safety: size threshold is inclusive", large.isLarge)

        let preview = PasteSafety.preview(of: "a\nb\tc\u{1b}d", maxCharacters: 64)
        check("paste safety: preview replaces newlines and controls", preview.text == "a⏎b⇥c␛d")
        check(
            "paste safety: preview has no raw control bytes",
            preview.text.unicodeScalars.allSatisfy {
                $0.value >= 0x20 && !(0x7F...0x9F).contains($0.value)
            }
        )
        check(
            "paste safety: preview summary counts lines and controls",
            preview.lineCount == 2
                && preview.controlCharacterCount == 2
                && preview.summary == "7 B · 2 lines · 2 control characters"
        )

        let truncated = PasteSafety.preview(of: "abcdef", maxCharacters: 4)
        check(
            "paste safety: preview truncates with an ellipsis",
            truncated.text == "abcd…" && truncated.isTruncated
        )
        check("paste safety: short preview is not truncated", !preview.isTruncated)
        check("paste safety: byte counts are compact", PasteSafety.byteCount(1024) == "1.0 KiB")

        let riskySink = FakePasteSink()
        let risky = PasteSession(text: "a\nb", bracketedPaste: false, to: riskySink, maxBytes: 2)
        check(
            "paste safety: risky paste waits for confirmation",
            risky.state == .awaitingConfirmation && risky.preview != nil
        )
        check(
            "paste safety: no chunk leaves before confirmation",
            risky.sendNext() == 0 && riskySink.chunks.isEmpty
        )
        check(
            "paste safety: Escape cancels the preview",
            risky.handleEscape() && risky.state == .cancelled && riskySink.chunks.isEmpty
        )
        check("paste safety: Escape after cancel reaches the terminal", !risky.handleEscape())

        let confirmedSink = FakePasteSink()
        let confirmed = PasteSession(text: "a\nb", bracketedPaste: false, to: confirmedSink, maxBytes: 1)
        check("paste safety: confirm starts sending", confirmed.confirm() && confirmed.state == .sending)
        check(
            "paste safety: one chunk per UI turn",
            confirmed.sendNext() == 1 && confirmedSink.chunks.map(\.id) == [1]
        )
        check("paste safety: progress follows sent bytes", approx(confirmed.progress.fractionCompleted, 1.0 / 3.0))
        _ = confirmed.sendNext()
        let unsent = confirmed.cancel()
        check(
            "paste safety: Escape cancels only the unsent rest",
            unsent == 1
                && confirmed.state == .cancelled
                && confirmedSink.chunks.map(\.text) == ["a", "\n"]
        )
        check("paste safety: cancel sends no further chunks", confirmed.sendNext() == 0)

        let huge = String(repeating: "x", count: 10 * 1024 * 1024)
        let largeSink = FakePasteSink()
        let largeSession = PasteSession(text: huge, bracketedPaste: true, to: largeSink)
        check(
            "paste safety: large bracketed paste sends directly",
            largeSession.state == .sending
                && largeSession.preview == nil
                && largeSession.progress.isLarge
        )
        check(
            "paste safety: large paste exposes progress",
            largeSession.sendNext() == 1
                && approx(
                    largeSession.progress.fractionCompleted,
                    Double(PasteChunker.maxChunkBytes) / Double(huge.utf8.count)
                )
        )
        let largeUnsent = largeSession.cancel()
        check(
            "paste safety: large paste cancels the rest",
            largeUnsent == huge.utf8.count - PasteChunker.maxChunkBytes
                && largeSession.progress.remainingBytes == largeUnsent
        )

        let emptySink = FakePasteSink()
        let emptySession = PasteSession(text: "", bracketedPaste: false, to: emptySink)
        check(
            "paste safety: empty session completes at once",
            emptySession.state == .completed
                && !emptySession.handleEscape()
                && emptySink.chunks.isEmpty
        )

        let delimiter = PasteSafety.assess("a\u{7F}b\u{85}c", bracketedPaste: false)
        check(
            "paste safety: DEL and C1 controls are risky",
            delimiter.requiresPreview && delimiter.controlCharacterCount == 2
        )

        let separator = PasteSafety.assess("a\u{2028}b", bracketedPaste: false)
        check(
            "paste safety: line separator counts as multiline",
            separator.isMultiline && separator.lineCount == 2 && separator.requiresPreview
        )

        let previewAtZero = PasteSafety.preview(of: "ab", maxCharacters: 0)
        check(
            "paste safety: zero preview width still shows one symbol",
            previewAtZero.text == "a…" && previewAtZero.isTruncated
        )

        let emptyPreview = PasteSafety.preview(of: "")
        check(
            "paste safety: empty preview has no summary of its own",
            emptyPreview.text.isEmpty && !emptyPreview.isTruncated && emptyPreview.lineCount == 0
        )

        let progressSink = FakePasteSink()
        let progressSession = PasteSession(
            text: "abc",
            bracketedPaste: true,
            to: progressSink,
            startingAt: 7,
            maxBytes: 1
        )
        let progressFirst = progressSession.sendNext()
        check(
            "paste safety: progress names the sent and total bytes",
            progressFirst == 1
                && progressSession.progress.percentCompleted == 33
                && progressSession.progress.displayText == "1 B of 3 B"
                && progressSession.progress.accessibilityText == "Pasting, 33 percent, 1 B of 3 B"
        )
        check(
            "paste safety: send all preserves starting ids",
            progressSession.sendAll() == 2
                && progressSink.chunks.map(\.id) == [7, 8, 9]
                && progressSession.state == .completed
                && progressSession.progress.percentCompleted == 100
        )
        check(
            "paste safety: a completed session lets Escape through",
            !progressSession.handleEscape() && progressSession.cancel() == 0
        )
        check(
            "paste safety: confirming after completion is refused",
            !progressSession.confirm()
        )

        let confirmSink = FakePasteSink()
        let confirmTwice = PasteSession(text: "a\nb", bracketedPaste: false, to: confirmSink)
        check(
            "paste safety: confirmation happens once",
            confirmTwice.confirm() && !confirmTwice.confirm()
                && confirmTwice.cancel() == 3
                && confirmSink.chunks.isEmpty
        )
    }

    /// The P7.3 acceptance criterion: a selection anchored to text must not move
    /// when more output arrives and the viewport follows the live bottom.
    private static func scrollKeepsSelectionChecks(_ check: (String, Bool) -> Void) {
        var lines = (1...5).map { line(UInt64($0), "line\($0)") }
        var scroll = ScrollModel(viewportLines: 3, totalLines: lines.count)
        var selection = SelectionModel()
        selection.begin(at: point(3, 0))
        selection.extend(to: point(3, 4))
        selection.endDrag()
        check("scroll+selection: initial selection text", selection.text(in: lines) == "line")

        for id in 6...12 {
            lines.append(line(UInt64(id), "line\(id)"))
            scroll.update(viewportLines: 3, totalLines: lines.count)
        }
        check("scroll+selection: selection keeps its text as output scrolls", selection.text(in: lines) == "line")
        check("scroll+selection: live viewport stays at the bottom", scroll.isAtBottom)

        // A scrolled-back viewport must keep the same top line while output
        // arrives, so the selection also stays under the user's eyes.
        var back = ScrollModel(viewportLines: 3, totalLines: 20)
        back.scroll(toOffset: 10)
        for _ in 0..<600 {
            back.advance(bySeconds: 1.0 / 60.0)
        }
        let topBefore = back.topLineIndex
        back.update(viewportLines: 3, totalLines: 25)
        check("scroll+selection: scrolled viewport keeps its top line", approx(back.topLineIndex, topBefore))
        check("scroll+selection: scrolled viewport is not forced to the bottom", !back.isAtBottom)
    }

    private static func commandChecks(_ check: (String, Bool) -> Void) {
        let commandLines = [
            line(1, "user@host project % ", semantic: .prompt),
            line(2, "git status", semantic: .input),
            line(3, "On branch main", semantic: .output),
            line(4, "nothing to commit", semantic: .output),
            line(5, "user@host project % ", semantic: .prompt),
            line(6, "echo hi", semantic: .input),
            line(7, "hi", semantic: .output),
        ]

        var blocks = CommandBlocks()
        blocks.synchronize(with: commandLines)
        check("commands: groups prompt, input and output", blocks.blocks.count == 2)
        check(
            "commands: first block spans its lines",
            blocks.blocks[0].prompt == [LineID(1)]
                && blocks.blocks[0].input == [LineID(2)]
                && blocks.blocks[0].output == [LineID(3), LineID(4)]
        )
        check(
            "commands: second block follows the next prompt",
            blocks.blocks[1].prompt == [LineID(5)]
                && blocks.blocks[1].input == [LineID(6)]
                && blocks.blocks[1].output == [LineID(7)]
        )
        check(
            "commands: lookup by any line in the block",
            blocks.block(at: LineID(3))?.id == blocks.blocks[0].id
                && blocks.block(at: LineID(6))?.id == blocks.blocks[1].id
        )

        check(
            "commands: previous from inside output reaches its prompt",
            blocks.block(preceding: LineID(3), in: commandLines)?.id == blocks.blocks[0].id
        )
        check(
            "commands: next from inside output reaches the next prompt",
            blocks.block(following: LineID(3), in: commandLines)?.id == blocks.blocks[1].id
        )
        check(
            "commands: previous at the first prompt has nowhere to go",
            blocks.block(preceding: LineID(1), in: commandLines) == nil
        )
        check(
            "commands: next after the last output has nowhere to go",
            blocks.block(following: LineID(7), in: commandLines) == nil
        )
        check(
            "commands: jump without a line starts at an edge",
            blocks.jump(from: nil, direction: .previous, in: commandLines)?.id == blocks.blocks[1].id
                && blocks.jump(from: nil, direction: .next, in: commandLines)?.id == blocks.blocks[0].id
        )
        check(
            "commands: jump from the second prompt reaches the first",
            blocks.jump(from: LineID(5), direction: .previous, in: commandLines)?.id == blocks.blocks[0].id
        )
        check(
            "commands: prompt point starts at column zero",
            blocks.promptPoint(for: blocks.blocks[1], in: commandLines) == point(5, 0)
        )

        let multiLinePrompt = [
            line(10, "~/src % ", semantic: .prompt),
            line(11, "| continued > ", semantic: .prompt),
            line(12, "make test", semantic: .input),
            line(13, "ok", semantic: .output),
        ]
        var promptBlocks = CommandBlocks()
        promptBlocks.synchronize(with: multiLinePrompt)
        check("commands: a multi-line prompt is one block", promptBlocks.blocks.count == 1)
        check("commands: every prompt line stays in the prompt", promptBlocks.blocks[0].prompt == [LineID(10), LineID(11)])
        check(
            "commands: prompt point lands on the first prompt line",
            promptBlocks.promptPoint(for: promptBlocks.blocks[0], in: multiLinePrompt) == point(10, 0)
        )
        check(
            "commands: input after a multi-line prompt is not prompt text",
            promptBlocks.blocks[0].input == [LineID(12)]
        )

        let wrappedOutput = [
            line(20, "$ ", semantic: .prompt),
            line(21, "print", semantic: .input),
            line(22, "out one ", wrapped: true, semantic: .output),
            line(23, "two", semantic: .output),
            line(24, "$ ", semantic: .prompt),
        ]
        var wrapped = CommandBlocks()
        wrapped.synchronize(with: wrappedOutput)
        check(
            "commands: output copy joins a soft wrap",
            wrapped.outputText(for: wrapped.blocks[0], in: wrappedOutput) == "out one two"
        )

        let wideOutput = TerminalLine(
            id: LineID(34),
            cells: [
                TerminalCell(text: "a", width: 1),
                TerminalCell(text: "世", width: 2),
                .continuation,
                TerminalCell(text: " ", width: 1),
                TerminalCell(text: " ", width: 1),
            ],
            semantic: .output
        )
        let wideLines = [
            line(30, "$ ", semantic: .prompt),
            line(31, "echo wide", semantic: .input),
            wideOutput,
        ]
        var wide = CommandBlocks()
        wide.synchronize(with: wideLines)
        check(
            "commands: output copy trims blanks and keeps wide cells whole",
            wide.outputText(for: wide.blocks[0], in: wideLines) == "a世"
        )

        var copied = SelectionModel()
        check("commands: select output reports a selection", wide.selectOutput(of: wide.blocks[0], in: &copied, lines: wideLines))
        check("commands: select output uses the output range", copied.text(in: wideLines) == "a世")

        let noOutput = [
            line(40, "$ ", semantic: .prompt),
            line(41, "true", semantic: .input),
            line(42, "$ ", semantic: .prompt),
        ]
        var empty = CommandBlocks()
        empty.synchronize(with: noOutput)
        check("commands: a command without output copies nothing", empty.outputText(for: empty.blocks[0], in: noOutput) == nil)
        var noSelection = SelectionModel()
        check(
            "commands: a command without output does not select",
            !empty.selectOutput(of: empty.blocks[0], in: &noSelection, lines: noOutput) && noSelection.isEmpty
        )

        check(
            "commands: earlier unfinished command becomes unknown",
            blocks.blocks[0].status == .unknown && blocks.blocks[1].status == .running
        )
        check("commands: active command is the newest running one", blocks.activeCommandID == blocks.blocks[1].id)

        let second = blocks.blocks[1].id
        check("commands: finish a captured id", blocks.finish(second, exitCode: 0, duration: 1.24))
        check("commands: success shows only a duration", blocks.block(with: second)?.summary?.text == "1.2s")
        check(
            "commands: success is subtle and accessible",
            blocks.block(with: second)?.summary?.emphasis == .subtle
                && blocks.block(with: second)?.summary?.accessibilityText == "Command succeeded in 1.2 seconds."
        )

        let first = blocks.blocks[0].id
        check("commands: finish an older block", blocks.finish(first, exitCode: 1, duration: 0.34))
        check("commands: failure shows duration and exit code", blocks.block(with: first)?.summary?.text == "340ms · exit 1")
        check(
            "commands: failure is marked but readable",
            blocks.block(with: first)?.summary?.emphasis == .failure
                && blocks.block(with: first)?.summary?.accessibilityText
                    == "Command failed with exit code 1 after 340 milliseconds."
        )
        check("commands: an unknown id is ignored", !blocks.finish(CommandID(999), exitCode: 0, duration: 0))
        check("commands: finishActive after a result does nothing", !blocks.finishActive(exitCode: 0, duration: 0))

        check("commands: failure without a duration keeps the exit code", blocks.finish(second, exitCode: 2, duration: nil))
        check("commands: failure without a duration has no invented time", blocks.block(with: second)?.summary?.text == "exit 2")

        check("commands: a negative duration is discarded", blocks.finish(second, exitCode: 0, duration: -1))
        check("commands: no duration means no summary", blocks.block(with: second)?.summary == nil)
        check("commands: an infinite duration is discarded", blocks.finish(second, exitCode: 0, duration: .infinity))
        check("commands: infinite duration means no summary", blocks.block(with: second)?.summary == nil)
        check("commands: a NaN duration is discarded", blocks.finish(second, exitCode: 0, duration: .nan))
        check("commands: NaN duration means no summary", blocks.block(with: second)?.summary == nil)
        check("commands: zero duration is shown", blocks.finish(second, exitCode: 0, duration: 0))
        check("commands: zero duration text", blocks.block(with: second)?.summary?.text == "0ms")

        check("commands: finish accepts a missing exit status", blocks.finish(second, exitCode: nil, duration: 2))
        check(
            "commands: unknown status still reports duration quietly",
            blocks.block(with: second)?.summary?.text == "2.0s"
                && blocks.block(with: second)?.summary?.emphasis == .subtle
        )

        var stale = CommandBlocks()
        stale.synchronize(with: commandLines)
        guard let staleID = stale.block(at: LineID(2))?.id else {
            check("commands: stale setup produced a block", false)
            return
        }
        check("commands: stale block starts", stale.finish(staleID, exitCode: 0, duration: 9.9))
        let clearedLines = [
            line(100, "after clear % ", semantic: .prompt),
            line(101, "ls", semantic: .input),
            line(102, "file", semantic: .output),
        ]
        stale.synchronize(with: clearedLines)
        check("commands: a clear drops the old blocks", stale.blocks.count == 1)
        check("commands: a clear does not move old status to the new prompt", stale.blocks[0].summary == nil)
        check("commands: a clear keeps the new output", stale.outputText(for: stale.blocks[0], in: clearedLines) == "file")

        var retained = CommandBlocks()
        retained.synchronize(with: commandLines)
        guard let retainedID = retained.block(at: LineID(2))?.id else {
            check("commands: retained setup produced a block", false)
            return
        }
        check("commands: retained block finishes", retained.finish(retainedID, exitCode: 1, duration: 3))
        retained.synchronize(with: commandLines + [line(8, "next % ", semantic: .prompt)])
        check("commands: older blocks survive while retained", retained.blocks.count == 3)
        check(
            "commands: a retained block keeps its result",
            retained.block(with: retainedID)?.summary?.text == "3.0s · exit 1"
        )

        retained.reset()
        check("commands: reset drops every block", retained.isEmpty)
    }

    /// Every header control reaches the same command path as the menus. The
    /// header's context menu is the pointer home for Zoom Pane and New Window.
    private static func paneHeaderChecks(_ check: (String, Bool) -> Void) {
        let card = WorkspacePaneCardView(
            pane: WorkspaceID(high: 0, low: 1),
            style: WorkspacePaneCardStyle.standard
        )
        card.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
        var commands: [WorkspacePaneHeaderCommand] = []
        card.onCommand = { commands.append($0) }
        card.apply(header: WorkspacePaneHeader(title: "zsh", subtitle: "~"), zoomed: false)
        card.layoutSubtreeIfNeeded()

        let buttons = card.headerControlButtons
        for button in buttons {
            button.performClick(nil)
        }
        check(
            "interaction: header split, zoom and close buttons send their commands",
            commands == [.splitRight, .splitDown, .toggleZoom, .close]
        )

        let menu = card.headerContextMenu
        for item in menu.items {
            guard let action = item.action else { continue }
            NSApp.sendAction(action, to: item.target, from: item)
        }
        check(
            "interaction: the header context menu sends zoom and new window",
            commands == [.splitRight, .splitDown, .toggleZoom, .close, .toggleZoom, .newWindow]
        )
    }

    private final class FakePasteSink: PasteSink {
        var chunks: [PasteChunk] = []

        func sendPaste(_ chunk: PasteChunk) {
            chunks.append(chunk)
        }
    }
}
