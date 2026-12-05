import Foundation
import Input
import TerminalView

/// The part of a frame the interaction models operate on: retained rows with
/// stable identities plus the viewport transform. Selection and find resolve
/// against this value so both the renderer and the app agree on which row a
/// source index names.
public struct TerminalFrameContent: Equatable, Sendable {
    public let columns: Int
    public let viewportRows: Int
    public let firstSourceRow: Int
    public let lines: [TerminalLine]
    public let rowIDs: [UInt64]

    public static let empty = TerminalFrameContent(
        columns: 0,
        viewportRows: 0,
        firstSourceRow: 0,
        lines: [],
        rowIDs: []
    )

    private init(
        columns: Int,
        viewportRows: Int,
        firstSourceRow: Int,
        lines: [TerminalLine],
        rowIDs: [UInt64]
    ) {
        self.columns = columns
        self.viewportRows = viewportRows
        self.firstSourceRow = firstSourceRow
        self.lines = lines
        self.rowIDs = rowIDs
    }

    public init(frame: TerminalFrame) {
        let combined = frame.screen == .alternate
            ? frame.screenRows
            : frame.history + frame.screenRows
        let resolved = frame.resolve()
        let hasScreenIDs = !frame.rowIDs.isEmpty && frame.rowIDs.count == frame.screenRows.count
        let historyCount = frame.screen == .alternate ? 0 : frame.history.count

        // Synthetic IDs use a high bit so they cannot collide with the
        // engine's row identities. They keep test frames and history rows
        // stable within one snapshot.
        let syntheticBase: UInt64 = 0x8000_0000_0000_0000
        var lines: [TerminalLine] = []
        var ids: [UInt64] = []
        lines.reserveCapacity(combined.count)
        ids.reserveCapacity(combined.count)
        for (index, row) in combined.enumerated() {
            let id: UInt64
            if index >= historyCount, hasScreenIDs {
                id = frame.rowIDs[index - historyCount]
            } else {
                id = syntheticBase | UInt64(index + 1)
            }
            ids.append(id)
            lines.append(Self.line(id: id, row: row))
        }

        self.columns = frame.columns
        self.viewportRows = frame.rows
        self.firstSourceRow = resolved.firstSourceRow
        self.lines = lines
        self.rowIDs = ids
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// Resolve a visible cell boundary to a stable selection point. A row
    /// beyond the viewport or a negative source index pads with blanks in the
    /// renderer, so there is no line to anchor there.
    public func point(at cell: TerminalMouseCell) -> SelectionPoint? {
        let index = firstSourceRow + cell.row
        guard index >= 0, index < lines.count else { return nil }
        let line = lines[index]
        let column = min(max(cell.column, 0), line.cells.count)
        return SelectionPoint(line: line.id, column: column)
    }

    public func lineIndex(of id: LineID) -> Int? {
        lines.firstIndex { $0.id == id }
    }

    public func selectionText(for selection: SelectionModel) -> String? {
        selection.text(in: lines)
    }

    public func selectionHighlights(for selection: SelectionModel) -> [TerminalSelectionHighlight] {
        selectionHighlights(forRanges: selection.ranges(in: lines))
    }

    /// Map retained selection runs onto the current viewport. A run whose row
    /// is scrolled away is skipped, while the rest still paints.
    public func selectionHighlights(
        forRanges ranges: [SelectionRange]
    ) -> [TerminalSelectionHighlight] {
        ranges.compactMap { range in
            guard let index = lineIndex(of: range.line), range.length > 0 else { return nil }
            return TerminalSelectionHighlight(
                row: index,
                column: range.startColumn,
                length: range.length
            )
        }
    }

    public func findLines() -> [FindLine] {
        lines.map(FindLine.init(line:))
    }

    public func findHighlights(for session: FindSession) -> [TerminalFindHighlight] {
        session.matches.enumerated().compactMap { index, match in
            guard let lineIndex = lineIndex(of: match.lineID) else { return nil }
            return TerminalFindHighlight(
                row: lineIndex,
                column: match.startColumn,
                length: match.cellLength,
                isCurrent: index == session.currentIndex
            )
        }
    }

    private static func line(id: UInt64, row: TerminalRow) -> TerminalLine {
        var cells: [TerminalCell] = []
        cells.reserveCapacity(row.cells.count)
        for cell in row.cells {
            let width = min(max(Int(cell.width), 0), 2)
            if width == 0 {
                cells.append(.continuation)
            } else {
                let text = cell.text.isEmpty ? " " : cell.text
                cells.append(TerminalCell(text: text, width: width))
            }
        }
        return TerminalLine(
            id: LineID(id),
            cells: cells,
            isWrapped: row.softWrapped
        )
    }
}
