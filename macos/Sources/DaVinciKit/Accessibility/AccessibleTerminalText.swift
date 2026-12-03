import Foundation

/// A caret position taken from the same stable line IDs the selection model
/// uses. Accessibility ranges must follow the selected text, not viewport
/// rows, so a cursor is expressed as a line and a boundary in `cells`.
///
/// `column` counts `TerminalLine.cells`, exactly like `SelectionPoint`: a
/// continuation cell is its own index, and `cells.count` is the end of the
/// line. This keeps cursor and selection conversions consistent.
public struct AccessibleCursor: Equatable, Sendable {
    public var line: LineID
    public var column: Int

    public init(line: LineID, column: Int) {
        self.line = line
        self.column = column
    }
}

/// One line of the accessibility projection with its UTF-16 range in the
/// projected text. VoiceOver addresses text with UTF-16 ranges, while the
/// terminal counts cells, so this keeps both mappings.
public struct AccessibleLineRange: Equatable, Sendable {
    public var line: LineID
    public var range: NSRange
    public var text: String
    public var isWrapped: Bool
    var cells: [TerminalCell]

    public init(
        line: LineID,
        range: NSRange,
        text: String,
        isWrapped: Bool,
        cells: [TerminalCell]
    ) {
        self.line = line
        self.range = range
        self.text = text
        self.isWrapped = isWrapped
        self.cells = cells
    }
}

/// Terminal content as one readable string with stable line and cell mappings.
///
/// A terminal cell holds a whole grapheme cluster, so a column is not a UTF-16
/// offset. This projection is the single place that converts between the two.
/// Trailing blank cells are trimmed at the end of each logical line, matching
/// what `SelectionModel` copies, and a soft-wrapped line joins the next without
/// a newline.
public struct AccessibleTerminalText: Equatable, Sendable {
    public let text: String
    public let lines: [AccessibleLineRange]
    public let cursorOffset: Int?
    public let selectionRange: NSRange?
    public let selectedText: String?

    private let lineIndex: [LineID: Int]

    public static let empty = AccessibleTerminalText(lines: [])

    /// - Parameter maxLines: keeps the most recent lines so a pane with 10 MiB
    ///   of history never hands VoiceOver an unbounded string. `0` keeps all
    ///   lines; a cursor or selection endpoint outside the window is reported
    ///   as absent rather than guessed.
    public init(
        lines inputLines: [TerminalLine],
        cursor: AccessibleCursor? = nil,
        selection: SelectionModel = SelectionModel(),
        maxLines: Int = 2_000
    ) {
        let bounded: ArraySlice<TerminalLine>
        if maxLines > 0, inputLines.count > maxLines {
            bounded = inputLines.suffix(maxLines)
        } else {
            bounded = inputLines[...]
        }

        var text = ""
        var utf16Count = 0
        var ranges: [AccessibleLineRange] = []
        ranges.reserveCapacity(bounded.count)
        var index: [LineID: Int] = [:]
        index.reserveCapacity(bounded.count)
        var previousWrapped = false

        for (position, line) in bounded.enumerated() {
            if position > 0, !previousWrapped {
                text += "\n"
                utf16Count += 1
            }
            let isLast = position == bounded.count - 1
            let rendered = Self.renderedText(of: line, trimsTrailing: !line.isWrapped || isLast)
            let start = utf16Count
            text += rendered
            utf16Count += rendered.utf16.count
            index[line.id] = ranges.count
            ranges.append(
                AccessibleLineRange(
                    line: line.id,
                    range: NSRange(location: start, length: rendered.utf16.count),
                    text: rendered,
                    isWrapped: line.isWrapped,
                    cells: line.cells
                )
            )
            previousWrapped = line.isWrapped
        }

        self.text = text
        self.lines = ranges
        self.lineIndex = index

        let cursorOffset: Int?
        if let cursor, let position = index[cursor.line] {
            let line = ranges[position]
            cursorOffset = line.range.location + Self.offset(forColumn: cursor.column, line: line)
        } else {
            cursorOffset = nil
        }
        self.cursorOffset = cursorOffset

        if let anchor = selection.anchor, let focus = selection.focus,
           let anchorPosition = index[anchor.line],
           let focusPosition = index[focus.line] {
            let anchorFirst = anchorPosition < focusPosition
                || (anchorPosition == focusPosition && anchor.column <= focus.column)
            let startPoint = anchorFirst ? anchor : focus
            let endPoint = anchorFirst ? focus : anchor
            let startLine = ranges[index[startPoint.line]!]
            let endLine = ranges[index[endPoint.line]!]

            // Match `SelectionModel`: a start inside a wide glyph snaps back to
            // its leading cell, and an end inside one snaps forward past it.
            let startColumn = Self.snappedStart(startPoint.column, cells: startLine.cells)
            let endColumn = Self.snappedEnd(endPoint.column, cells: endLine.cells)
            let startOffset = startLine.range.location
                + Self.offset(forColumn: startColumn, line: startLine)
            let endOffset = endLine.range.location
                + Self.offset(forColumn: endColumn, line: endLine)

            let range = NSRange(
                location: min(startOffset, endOffset),
                length: abs(endOffset - startOffset)
            )
            self.selectionRange = range
            self.selectedText = (text as NSString).substring(with: range)
        } else {
            self.selectionRange = nil
            self.selectedText = nil
        }
    }

    public func range(of line: LineID) -> NSRange? {
        guard let position = lineIndex[line] else { return nil }
        return lines[position].range
    }

    public func lineText(at offset: Int) -> String? {
        guard let position = lineIndex(at: offset) else { return nil }
        return lines[position].text
    }

    public func lineNumber(at offset: Int) -> Int? {
        lineIndex(at: offset)
    }

    /// The caret position at a UTF-16 offset. A newline belongs to the end of
    /// the preceding non-wrapped line, which is where a caret drawn before the
    /// next line's text appears.
    public func point(atOffset offset: Int) -> SelectionPoint? {
        guard !lines.isEmpty else { return nil }
        let clamped = min(max(0, offset), text.utf16.count)

        for (position, line) in lines.enumerated() {
            let start = line.range.location
            let end = start + line.range.length
            if clamped < start { continue }
            if clamped < end {
                return SelectionPoint(
                    line: line.line,
                    column: Self.column(forOffset: clamped - start, line: line)
                )
            }
            if clamped == end {
                if position == lines.count - 1 {
                    return SelectionPoint(line: line.line, column: Self.endColumn(of: line))
                }
                let next = lines[position + 1]
                if next.range.location > end {
                    return SelectionPoint(line: line.line, column: Self.endColumn(of: line))
                }
                continue
            }
            if position + 1 < lines.count, clamped <= lines[position + 1].range.location {
                return SelectionPoint(line: line.line, column: Self.endColumn(of: line))
            }
        }

        let last = lines[lines.count - 1]
        return SelectionPoint(line: last.line, column: Self.endColumn(of: last))
    }

    private func lineIndex(at offset: Int) -> Int? {
        let clamped = min(max(0, offset), text.utf16.count)
        for (position, line) in lines.enumerated() {
            let end = line.range.location + line.range.length
            if clamped < line.range.location { continue }
            if clamped <= end {
                return position
            }
        }
        return nil
    }

    private static func snappedStart(_ column: Int, cells: [TerminalCell]) -> Int {
        let clamped = min(max(0, column), cells.count)
        guard clamped > 0, clamped < cells.count, cells[clamped].isContinuation else {
            return clamped
        }
        return clamped - 1
    }

    private static func snappedEnd(_ column: Int, cells: [TerminalCell]) -> Int {
        let clamped = min(max(0, column), cells.count)
        guard clamped > 0, clamped < cells.count, cells[clamped].isContinuation else {
            return clamped
        }
        return clamped + 1
    }

    private static func offset(forColumn column: Int, line: AccessibleLineRange) -> Int {
        let limit = min(max(0, column), line.cells.count)
        guard limit > 0 else { return 0 }
        var utf16 = 0
        for cell in line.cells[..<limit] {
            utf16 += cell.text.utf16.count
        }
        return min(utf16, line.range.length)
    }

    private static func column(forOffset offset: Int, line: AccessibleLineRange) -> Int {
        let target = min(max(0, offset), line.range.length)
        var utf16 = 0
        for (index, cell) in line.cells.enumerated() {
            if target <= utf16 {
                return index
            }
            let next = utf16 + cell.text.utf16.count
            if target < next {
                return index
            }
            utf16 = next
            if target == utf16 {
                return index + 1
            }
        }
        return line.cells.count
    }

    private static func endColumn(of line: AccessibleLineRange) -> Int {
        column(forOffset: line.range.length, line: line)
    }

    private static func renderedText(of line: TerminalLine, trimsTrailing: Bool) -> String {
        var end = line.cells.count
        if trimsTrailing {
            while end > 0 {
                let cell = line.cells[end - 1]
                if cell.isBlank || cell.isContinuation {
                    end -= 1
                } else {
                    break
                }
            }
        }
        var text = ""
        for cell in line.cells[..<end] where !cell.isContinuation {
            text += cell.text
        }
        return text
    }
}
