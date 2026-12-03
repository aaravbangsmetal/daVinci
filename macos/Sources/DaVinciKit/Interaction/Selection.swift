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

/// Drag selection anchored to stable line IDs.
///
/// The anchor and focus are not tied to viewport rows, so output scrolling
/// through the pane does not change which text is selected.
public struct SelectionModel: Sendable {
    public private(set) var anchor: SelectionPoint?
    public private(set) var focus: SelectionPoint?
    public private(set) var isDragging = false

    public init() {}

    public var isEmpty: Bool {
        anchor == nil || focus == nil
    }

    public var hasRange: Bool {
        guard let anchor, let focus else { return false }
        return anchor != focus
    }

    public mutating func begin(at point: SelectionPoint) {
        anchor = point
        focus = point
        isDragging = true
    }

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
        isDragging = false
    }

    public mutating func selectAll(in lines: [TerminalLine]) {
        guard let first = lines.first, let last = lines.last else {
            clear()
            return
        }
        anchor = SelectionPoint(line: first.id, column: 0)
        focus = SelectionPoint(line: last.id, column: last.cells.count)
        isDragging = false
    }

    /// Plain text for the current selection, or nil when either end has
    /// scrolled out of retained history. Wrapped lines join without a newline;
    /// trailing blank cells are trimmed from each line.
    public func text(in lines: [TerminalLine]) -> String? {
        guard let anchor, let focus else { return nil }
        guard var startIndex = lines.index(of: anchor.line),
              var endIndex = lines.index(of: focus.line)
        else { return nil }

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

            var trimmedEnd = endColumn
            while trimmedEnd > startColumn {
                let cell = line.cells[trimmedEnd - 1]
                if cell.isBlank {
                    trimmedEnd -= 1
                } else {
                    break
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
}
