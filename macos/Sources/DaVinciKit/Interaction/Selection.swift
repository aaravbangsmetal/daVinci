import Foundation

/// A caret position in retained content. The column is a cell boundary: the
/// point sits before the cell at `column`.
public struct SelectionPoint: Equatable, Sendable {
    public var line: LineID
    public var column: Int

    public init(line: LineID, column: Int) {
        self.line = line
        self.column = column
    }
}

/// One painted run of a selection on a single row. The view resolves the line
/// ID to its current viewport row, so the rectangle follows the text while
/// output scrolls.
public struct SelectionRange: Equatable, Sendable {
    public var line: LineID
    public var startColumn: Int
    public var endColumn: Int

    public init(line: LineID, startColumn: Int, endColumn: Int) {
        self.line = line
        self.startColumn = startColumn
        self.endColumn = max(startColumn, endColumn)
    }

    public var length: Int { max(0, endColumn - startColumn) }
}

/// What a selection gesture selects.
public enum SelectionKind: UInt32, Sendable, Equatable {
    case none = 0
    case character = 1
    case word = 2
    case line = 3
    case block = 4
    /// Semantic command output, bounded by prompt and command marks.
    case output = 5
}

/// Granularity chosen for a click sequence. The defaults match the engine's
/// gesture table: cell, word, line.
public struct SelectionGesture: Sendable, Equatable {
    public var singleClick: SelectionKind
    public var doubleClick: SelectionKind
    public var tripleClick: SelectionKind

    public init(
        singleClick: SelectionKind = .character,
        doubleClick: SelectionKind = .word,
        tripleClick: SelectionKind = .line
    ) {
        self.singleClick = singleClick
        self.doubleClick = doubleClick
        self.tripleClick = tripleClick
    }

    /// Repeats past a triple click stay on the triple-click behavior.
    public func kind(forClickCount count: Int) -> SelectionKind {
        switch count {
        case ...1: singleClick
        case 2: doubleClick
        default: tripleClick
        }
    }
}

/// Modifiers that change one gesture without changing the gesture table.
public struct SelectionGestureModifiers: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Extend the existing selection instead of starting a new one.
    public static let shift = SelectionGestureModifiers(rawValue: 1 << 0)
    /// Select a rectangular block instead of text flow.
    public static let block = SelectionGestureModifiers(rawValue: 1 << 1)
}

/// Direction a drag near a viewport edge asks the view to scroll.
public enum SelectionAutoscroll: Sendable, Equatable {
    case none
    case up
    case down
}

/// Drag selection anchored to stable line IDs.
///
/// The anchor and focus are not tied to viewport rows, so output scrolling
/// through the pane does not change which text is selected. Word, line and
/// output gestures resolve against the cells around an anchor; a drag then
/// moves only the logical end while keeping the anchor word or line whole.
public struct SelectionModel: Sendable {
    public private(set) var anchor: SelectionPoint?
    public private(set) var focus: SelectionPoint?
    public private(set) var kind: SelectionKind = .none
    public private(set) var isDragging = false
    /// Replaces the click-count table for callers that offer a different one.
    public var gesture = SelectionGesture()

    private struct Span: Sendable {
        var start: SelectionPoint
        var end: SelectionPoint
    }

    private struct Base: Sendable {
        var point: SelectionPoint
        var span: Span
    }

    private var base: Base?

    public init() {}

    public var isEmpty: Bool {
        anchor == nil || focus == nil
    }

    public var hasRange: Bool {
        guard let anchor, let focus else { return false }
        return anchor != focus
    }

    // MARK: - Gestures

    /// Begin a character selection. Kept for callers that already resolved a
    /// cell and do not need the line content.
    public mutating func begin(at point: SelectionPoint) {
        begin(at: point, clickCount: 1, modifiers: [], in: [])
    }

    /// Begin a gesture for a click count. Double and triple clicks resolve the
    /// word or logical line under `point`; a block modifier forces a
    /// rectangular drag. Shift keeps an existing anchor and only moves the
    /// focus, so it extends instead of restarting.
    public mutating func begin(
        at point: SelectionPoint,
        clickCount: Int,
        modifiers: SelectionGestureModifiers = [],
        in lines: [TerminalLine]
    ) {
        let requested = modifiers.contains(.block)
            ? SelectionKind.block
            : gesture.kind(forClickCount: clickCount)

        if modifiers.contains(.shift), let existingAnchor = anchor, kind != .none {
            isDragging = true
            if base == nil {
                let currentFocus = focus ?? existingAnchor
                base = Base(
                    point: existingAnchor,
                    span: Span(start: existingAnchor, end: currentFocus)
                )
            }
            guard let base else { return }
            if kind == .character || kind == .block {
                focus = point
                return
            }
            guard let target = resolvedSpan(at: point, kind: kind, in: lines) else {
                return
            }
            if Self.isOrderedBefore(point, base.span.start, in: lines) {
                anchor = base.span.end
                focus = target.start
            } else {
                anchor = base.span.start
                focus = target.end
            }
            return
        }

        let resolved = resolvedSpan(at: point, kind: requested, in: lines)
        kind = resolved == nil ? Self.fallbackKind(requested) : requested
        let span = resolved ?? Span(start: point, end: point)
        anchor = span.start
        focus = span.end
        base = Base(point: point, span: span)
        isDragging = true
    }

    /// Begin an explicit selection kind, such as command output from a menu.
    public mutating func begin(
        at point: SelectionPoint,
        kind newKind: SelectionKind,
        in lines: [TerminalLine]
    ) {
        let resolved = resolvedSpan(at: point, kind: newKind, in: lines)
        kind = resolved == nil ? Self.fallbackKind(newKind) : newKind
        let span = resolved ?? Span(start: point, end: point)
        anchor = span.start
        focus = span.end
        base = Base(point: point, span: span)
        isDragging = true
    }

    /// Move the focus during a drag. Word, line and output drags keep the
    /// original word or line selected and snap the moving end to the same
    /// granularity, so dragging through separators never collapses the range.
    public mutating func drag(to point: SelectionPoint, in lines: [TerminalLine]) {
        guard isDragging, let base else {
            focus = point
            return
        }
        let forward = !Self.isOrderedBefore(point, base.point, in: lines)

        switch kind {
        case .character, .block, .none:
            focus = point
        case .word:
            guard let target = resolvedSpan(at: point, kind: .word, in: lines) else { return }
            anchor = forward ? base.span.start : base.span.end
            focus = forward ? target.end : target.start
        case .line:
            guard let target = resolvedSpan(at: point, kind: .line, in: lines) else { return }
            anchor = forward ? base.span.start : base.span.end
            focus = forward ? target.end : target.start
        case .output:
            guard let target = resolvedSpan(at: point, kind: .output, in: lines) else { return }
            anchor = forward ? base.span.start : base.span.end
            focus = forward ? target.end : target.start
        }
    }

    /// Move the focus without changing the anchor. Character drags use this;
    /// word and line callers should prefer `drag(to:in:)`.
    public mutating func extend(to point: SelectionPoint) {
        guard isDragging else { return }
        focus = point
    }

    public mutating func endDrag() {
        isDragging = false
    }

    public mutating func clear() {
        anchor = nil
        focus = nil
        kind = .none
        isDragging = false
        base = nil
    }

    public mutating func selectAll(in lines: [TerminalLine]) {
        guard let first = lines.first, let last = lines.last else {
            clear()
            return
        }
        anchor = SelectionPoint(line: first.id, column: 0)
        focus = SelectionPoint(line: last.id, column: last.cells.count)
        kind = .character
        isDragging = false
        base = nil
    }

    /// Autoscroll direction while dragging. The view runs a timer and feeds
    /// the scrolled content back through `drag(to:in:)` until the pointer
    /// leaves the edge. Hidden when no drag is active.
    public func autoscroll(
        forViewportRow row: Int,
        viewportRows: Int,
        edgeRows: Int = 1
    ) -> SelectionAutoscroll {
        guard isDragging, viewportRows > 0 else { return .none }
        let edge = max(1, edgeRows)
        if row < edge { return .up }
        if row >= viewportRows - edge { return .down }
        return .none
    }

    // MARK: - Text

    /// Plain text for the current selection, or nil when either end has
    /// scrolled out of retained history. Linear selections join soft wraps
    /// without a newline; block selections take the same column span from
    /// every row. Trailing blank cells are padding and trimmed at the end of
    /// each logical line, never inside a soft wrap.
    public func text(in lines: [TerminalLine]) -> String? {
        guard let anchor, let focus else { return nil }
        guard lines.index(of: anchor.line) != nil,
              lines.index(of: focus.line) != nil
        else { return nil }

        if kind == .block {
            return blockText(anchor: anchor, focus: focus, in: lines)
        }
        return flowText(anchor: anchor, focus: focus, in: lines)
    }

    private func flowText(
        anchor: SelectionPoint,
        focus: SelectionPoint,
        in lines: [TerminalLine]
    ) -> String {
        guard var startIndex = lines.index(of: anchor.line),
              var endIndex = lines.index(of: focus.line)
        else { return "" }

        var start = anchor
        var end = focus
        if endIndex < startIndex || (endIndex == startIndex && end.column < start.column) {
            swap(&startIndex, &endIndex)
            swap(&start, &end)
        }

        var result = ""
        var previousIndex: Int?
        for index in startIndex...endIndex {
            let line = lines[index]
            var startColumn = index == startIndex ? start.column : 0
            var endColumn = index == endIndex ? end.column : line.cells.count
            startColumn = min(max(startColumn, 0), line.cells.count)
            endColumn = min(max(endColumn, 0), line.cells.count)

            // Snap a boundary that lands inside a wide glyph outward to the
            // glyph edges so half a character is never copied.
            if startColumn < line.cells.count, startColumn > 0,
               line.cells[startColumn].isContinuation {
                startColumn -= 1
            }
            if endColumn < line.cells.count, endColumn > 0,
               line.cells[endColumn].isContinuation {
                endColumn += 1
            }
            if endColumn < startColumn {
                endColumn = startColumn
            }

            // Trailing blanks are padding only at the end of a logical line.
            // Inside a soft wrap they are real cells: trimming them would join
            // words across the wrap without their separating space.
            var trimmedEnd = endColumn
            if index == endIndex || !line.isWrapped {
                while trimmedEnd > startColumn {
                    if line.cells[trimmedEnd - 1].isBlank {
                        trimmedEnd -= 1
                    } else {
                        break
                    }
                }
            }

            if let previousIndex {
                result += lines[previousIndex].isWrapped ? "" : "\n"
            }
            for column in startColumn..<trimmedEnd where !line.cells[column].isContinuation {
                result += line.cells[column].text
            }
            previousIndex = index
        }
        if result.hasSuffix("\n") {
            result.removeLast()
        }
        return result
    }

    private func blockText(
        anchor: SelectionPoint,
        focus: SelectionPoint,
        in lines: [TerminalLine]
    ) -> String {
        guard let firstIndex = lines.index(of: anchor.line),
              let secondIndex = lines.index(of: focus.line)
        else { return "" }
        let startIndex = min(firstIndex, secondIndex)
        let endIndex = max(firstIndex, secondIndex)
        let startColumn = min(anchor.column, focus.column)
        let endColumn = max(anchor.column, focus.column)

        var result = ""
        for index in startIndex...endIndex {
            let line = lines[index]
            var start = min(max(startColumn, 0), line.cells.count)
            var end = min(max(endColumn, 0), line.cells.count)

            // A rectangle may cut a wide glyph at either edge on some rows.
            // Grow it to the whole glyph rather than copying a fragment.
            if start < line.cells.count, start > 0,
               line.cells[start].isContinuation {
                start -= 1
            }
            if end < line.cells.count, end > 0,
               line.cells[end].isContinuation {
                end += 1
            }
            if end < start {
                end = start
            }
            while end > start, line.cells[end - 1].isBlank {
                end -= 1
            }

            if index > startIndex {
                result += "\n"
            }
            for column in start..<end where !line.cells[column].isContinuation {
                result += line.cells[column].text
            }
        }
        return result
    }

    // MARK: - Resolution

    /// Per-row cell intervals for the current selection. The view paints these
    /// directly; text extraction still goes through `text(in:)` so copied
    /// content keeps its logical line breaks and trailing-blank trimming.
    public func ranges(in lines: [TerminalLine]) -> [SelectionRange] {
        guard let anchor, let focus else { return [] }
        guard let anchorIndex = lines.index(of: anchor.line),
              let focusIndex = lines.index(of: focus.line)
        else { return [] }

        if kind == .block {
            let startIndex = min(anchorIndex, focusIndex)
            let endIndex = max(anchorIndex, focusIndex)
            let startColumn = min(anchor.column, focus.column)
            let endColumn = max(anchor.column, focus.column)
            var result: [SelectionRange] = []
            for index in startIndex...endIndex {
                let line = lines[index]
                var start = min(max(startColumn, 0), line.cells.count)
                var end = min(max(endColumn, 0), line.cells.count)
                if start < line.cells.count, start > 0,
                   line.cells[start].isContinuation {
                    start -= 1
                }
                if end < line.cells.count, end > 0,
                   line.cells[end].isContinuation {
                    end = min(line.cells.count, end + 1)
                }
                if end > start {
                    result.append(
                        SelectionRange(
                            line: line.id,
                            startColumn: start,
                            endColumn: end
                        )
                    )
                }
            }
            return result
        }

        var startIndex = anchorIndex
        var endIndex = focusIndex
        var start = anchor
        var end = focus
        if endIndex < startIndex || (endIndex == startIndex && end.column < start.column) {
            swap(&startIndex, &endIndex)
            swap(&start, &end)
        }

        var result: [SelectionRange] = []
        for index in startIndex...endIndex {
            let line = lines[index]
            var startColumn = index == startIndex ? start.column : 0
            var endColumn = index == endIndex ? end.column : line.cells.count
            startColumn = min(max(startColumn, 0), line.cells.count)
            endColumn = min(max(endColumn, 0), line.cells.count)
            if startColumn < line.cells.count, startColumn > 0,
               line.cells[startColumn].isContinuation {
                startColumn -= 1
            }
            if endColumn < line.cells.count, endColumn > 0,
               line.cells[endColumn].isContinuation {
                endColumn = min(line.cells.count, endColumn + 1)
            }
            if endColumn > startColumn {
                result.append(
                    SelectionRange(
                        line: line.id,
                        startColumn: startColumn,
                        endColumn: endColumn
                    )
                )
            }
        }
        return result
    }

    /// Whether the cell at `point` lies inside a painted run of the selection.
    /// A press on such a cell may start a drag of the selected text instead of
    /// a new selection. An empty selection and a selection with an end that
    /// left retained history contain nothing, so neither can start a drag.
    public func contains(_ point: SelectionPoint, in lines: [TerminalLine]) -> Bool {
        guard hasRange else { return false }
        return ranges(in: lines).contains { range in
            range.line == point.line
                && point.column >= range.startColumn
                && point.column < range.endColumn
        }
    }

    private func resolvedSpan(
        at point: SelectionPoint,
        kind requested: SelectionKind,
        in lines: [TerminalLine]
    ) -> Span? {
        switch requested {
        case .character, .block:
            return Span(start: point, end: point)
        case .word:
            return Self.wordSpan(at: point, in: lines)
        case .line:
            return Self.lineSpan(at: point, in: lines)
        case .output:
            return Self.outputSpan(at: point, in: lines)
        case .none:
            return nil
        }
    }

    private static func fallbackKind(_ requested: SelectionKind) -> SelectionKind {
        switch requested {
        case .character, .block: requested
        default: .character
        }
    }

    // MARK: - Line and word rules

    /// Engine default word boundaries: whitespace and `"'│`|:;,()[]{}<>$`.
    /// Null is always a boundary. Hyphens, slashes and dots stay in a word.
    private static let defaultWordBoundaries: Set<UInt32> = [
        0x0000, // null
        0x0020, // space
        0x0009, // tab
        0x0027, // '
        0x0022, // "
        0x2502, // │
        0x0060, // `
        0x007C, // |
        0x003A, // :
        0x003B, // ;
        0x002C, // ,
        0x0028, // (
        0x0029, // )
        0x005B, // [
        0x005D, // ]
        0x007B, // {
        0x007D, // }
        0x003C, // <
        0x003E, // >
        0x0024, // $
    ]

    private enum WordClass: Equatable {
        case whitespace
        case word
        case boundary
    }

    private static func cellClass(of cell: TerminalCell) -> WordClass {
        if cell.isContinuation { return .word }
        if cell.text.isEmpty { return .whitespace }
        if cell.text.allSatisfy({ $0.isWhitespace }) { return .whitespace }
        if let scalar = cell.text.unicodeScalars.first,
           defaultWordBoundaries.contains(scalar.value) {
            return .boundary
        }
        return .word
    }

    private static func wordSpan(
        at point: SelectionPoint,
        in lines: [TerminalLine]
    ) -> Span? {
        guard let index = lines.index(of: point.line) else { return nil }
        let line = lines[index]
        guard !line.cells.isEmpty else { return nil }
        let clamped = min(max(point.column, 0), line.cells.count - 1)
        guard let lead = leadingColumn(in: line, atOrBefore: clamped) else { return nil }
        let targetClass = cellClass(of: line.cells[lead])

        var startIndex = index
        var startColumn = lead
        var endIndex = index
        var endColumn = lead

        // Walk left one character at a time, crossing soft wraps. A soft wrap
        // continues the same word; a hard break ends it.
        while true {
            if let previous = precedingColumn(in: lines[startIndex], before: startColumn) {
                if cellClass(of: lines[startIndex].cells[previous]) == targetClass {
                    startColumn = previous
                    continue
                }
                break
            }
            guard startIndex > 0, lines[startIndex - 1].isWrapped else { break }
            let candidate = startIndex - 1
            guard let last = precedingColumn(
                in: lines[candidate],
                before: lines[candidate].cells.count
            ), cellClass(of: lines[candidate].cells[last]) == targetClass
            else { break }
            startIndex = candidate
            startColumn = last
        }

        // Walk right the same way.
        while true {
            let next = columnAfter(lines[endIndex], endColumn)
            if next < lines[endIndex].cells.count {
                guard let nextLead = leadingColumn(in: lines[endIndex], atOrAfter: next) else {
                    break
                }
                if cellClass(of: lines[endIndex].cells[nextLead]) == targetClass {
                    endColumn = nextLead
                    continue
                }
                break
            }
            guard endIndex + 1 < lines.count, lines[endIndex].isWrapped else { break }
            let candidate = endIndex + 1
            guard let first = leadingColumn(in: lines[candidate], atOrAfter: 0),
                  cellClass(of: lines[candidate].cells[first]) == targetClass
            else { break }
            endIndex = candidate
            endColumn = first
        }

        return Span(
            start: SelectionPoint(line: lines[startIndex].id, column: startColumn),
            end: SelectionPoint(
                line: lines[endIndex].id,
                column: columnAfter(lines[endIndex], endColumn)
            )
        )
    }

    private static func lineSpan(
        at point: SelectionPoint,
        in lines: [TerminalLine]
    ) -> Span? {
        guard let index = lines.index(of: point.line) else { return nil }
        let startIndex = logicalStart(index, in: lines)
        let endIndex = logicalEnd(index, in: lines)
        return Span(
            start: SelectionPoint(line: lines[startIndex].id, column: 0),
            end: SelectionPoint(
                line: lines[endIndex].id,
                column: lines[endIndex].cells.count
            )
        )
    }

    private static func outputSpan(
        at point: SelectionPoint,
        in lines: [TerminalLine]
    ) -> Span? {
        guard let index = lines.index(of: point.line) else { return nil }
        guard lines[index].semantic == .output else { return nil }

        var startIndex = logicalStart(index, in: lines)
        var endIndex = logicalEnd(index, in: lines)

        while startIndex > 0, lines[startIndex - 1].semantic == .output {
            let candidate = logicalStart(startIndex - 1, in: lines)
            guard lines[candidate].semantic == .output else { break }
            startIndex = candidate
        }
        while endIndex + 1 < lines.count, lines[endIndex + 1].semantic == .output {
            let candidate = logicalEnd(endIndex + 1, in: lines)
            guard lines[candidate].semantic == .output else { break }
            endIndex = candidate
        }

        return Span(
            start: SelectionPoint(line: lines[startIndex].id, column: 0),
            end: SelectionPoint(
                line: lines[endIndex].id,
                column: lines[endIndex].cells.count
            )
        )
    }

    private static func logicalStart(_ index: Int, in lines: [TerminalLine]) -> Int {
        var start = index
        while start > 0, lines[start - 1].isWrapped {
            start -= 1
        }
        return start
    }

    private static func logicalEnd(_ index: Int, in lines: [TerminalLine]) -> Int {
        var end = index
        while end + 1 < lines.count, lines[end].isWrapped {
            end += 1
        }
        return end
    }

    private static func leadingColumn(
        in line: TerminalLine,
        atOrBefore column: Int
    ) -> Int? {
        var index = min(column, line.cells.count - 1)
        while index >= 0 {
            if !line.cells[index].isContinuation {
                return index
            }
            index -= 1
        }
        return nil
    }

    private static func leadingColumn(
        in line: TerminalLine,
        atOrAfter column: Int
    ) -> Int? {
        var index = max(0, column)
        while index < line.cells.count {
            if !line.cells[index].isContinuation {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func precedingColumn(in line: TerminalLine, before column: Int) -> Int? {
        var index = column - 1
        while index >= 0 {
            if !line.cells[index].isContinuation {
                return index
            }
            index -= 1
        }
        return nil
    }

    private static func columnAfter(_ line: TerminalLine, _ column: Int) -> Int {
        guard column >= 0, column < line.cells.count else { return column }
        return min(line.cells.count, column + max(1, line.cells[column].width))
    }

    /// Content order within one retained array. Line IDs are stable, not
    /// necessarily monotonic, so direction must come from the row order the
    /// caller supplied.
    private static func isOrderedBefore(
        _ lhs: SelectionPoint,
        _ rhs: SelectionPoint,
        in lines: [TerminalLine]
    ) -> Bool {
        guard let left = lines.index(of: lhs.line),
              let right = lines.index(of: rhs.line)
        else { return lhs.line < rhs.line }
        if left != right { return left < right }
        return lhs.column < rhs.column
    }
}
