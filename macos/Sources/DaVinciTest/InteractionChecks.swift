import DaVinciKit
import Foundation

@MainActor
enum InteractionChecks {
    static func run(_ check: (String, Bool) -> Void) {
        selectionChecks(check)
        scrollChecks(check)
        pasteChecks(check)
        scrollKeepsSelectionChecks(check)
    }

    private static func line(_ id: UInt64, _ text: String, wrapped: Bool = false) -> TerminalLine {
        TerminalLine(id: LineID(id), text: text, isWrapped: wrapped)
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

    private final class FakePasteSink: PasteSink {
        var chunks: [PasteChunk] = []

        func sendPaste(_ chunk: PasteChunk) {
            chunks.append(chunk)
        }
    }
}
