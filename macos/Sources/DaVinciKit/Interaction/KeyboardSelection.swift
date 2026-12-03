import Foundation

/// One logical key that the select-mode keymap understands. The host maps an
/// AppKit event to this shape so the mode stays independent of the window.
public struct SelectionKeyEvent: Sendable, Equatable {
    public enum Key: Sendable, Equatable {
        case escape
        case space
        case leftArrow
        case rightArrow
        case upArrow
        case downArrow
        case home
        case end
        case pageUp
        case pageDown
        case character(Character)
    }

    public var key: Key
    public var command: Bool
    public var option: Bool
    public var shift: Bool
    public var control: Bool

    public init(
        key: Key,
        command: Bool = false,
        option: Bool = false,
        shift: Bool = false,
        control: Bool = false
    ) {
        self.key = key
        self.command = command
        self.option = option
        self.shift = shift
        self.control = control
    }

    /// The single chord that enters select mode. Control-Shift-Space does not
    /// collide with a plain terminal byte and is one keystroke for the user.
    public static let entry = SelectionKeyEvent(key: .space, shift: true, control: true)
}

/// Direction a keyboard motion moves the selection focus.
public enum SelectionMotion: Sendable, Equatable {
    case characterBackward
    case characterForward
    case wordBackward
    case wordForward
    /// One visual row, keeping the preferred column.
    case lineUp
    case lineDown
    /// The start or end of the logical line, joining soft wraps.
    case lineStart
    case lineEnd
    /// The start of the previous or next logical line.
    case logicalLineBackward
    case logicalLineForward
    case documentStart
    case documentEnd
    case pageUp
    case pageDown
}

/// Granularity the focus moves by and the anchor holds.
public enum KeyboardSelectionGranularity: Sendable, Equatable {
    case character
    case word
    case line
    case block
    case output
}

/// What the host should do with a key.
public enum KeyboardSelectionResult: Sendable, Equatable {
    /// Not a select-mode key; send it to the program.
    case ignored
    /// Handled by select mode; do not send it to the program.
    case consumed
    case entered
    case left
    case copied(String?)
}

/// Keyboard-only selection over the same line-ID model as mouse selection.
///
/// Enter select mode at a caret or an existing selection end, move the focus
/// with character, word, line and page motions, and leave with Escape. The
/// selection stays available for copy after leaving. Word, line, block and
/// command-output actions reuse `SelectionModel`'s gesture rules, so a
/// keyboard selection is the same range a mouse gesture would produce.
public struct KeyboardSelection: Sendable {
    public private(set) var isActive = false
    public private(set) var model = SelectionModel()
    public private(set) var granularity: KeyboardSelectionGranularity = .character

    /// Column kept while moving vertically, so a short line does not drag the
    /// caret permanently left.
    private var preferredColumn: Int?

    public init() {}

    public var isEmpty: Bool {
        model.isEmpty
    }

    public var hasRange: Bool {
        model.hasRange
    }

    public var anchor: SelectionPoint? {
        model.anchor
    }

    public var focus: SelectionPoint? {
        model.focus
    }

    /// Enter select mode with a zero-length selection at `point`. The host
    /// supplies the pane caret or the end of an existing selection.
    @discardableResult
    public mutating func enter(at point: SelectionPoint, in lines: [TerminalLine]) -> Bool {
        guard let clamped = Self.clamp(point, in: lines) else { return false }
        isActive = true
        granularity = .character
        preferredColumn = clamped.column
        model.begin(at: clamped)
        return true
    }

    /// Escape leaves select mode and keeps the range for copying. A second
    /// Escape (while inactive) is not ours and reaches the program.
    public mutating func leave() {
        guard isActive else { return }
        isActive = false
        model.endDrag()
    }

    /// Leave and discard the range, for pane focus changes and resets.
    public mutating func cancel() {
        isActive = false
        granularity = .character
        preferredColumn = nil
        model.clear()
    }

    /// Plain text for the current range in `lines`, or nil when an endpoint
    /// has scrolled out of retained history.
    public func text(in lines: [TerminalLine]) -> String? {
        model.text(in: lines)
    }

    /// Handle one logical key. `entry` is used only when the mode is inactive,
    /// because that is where the first selection starts.
    public mutating func handle(
        _ event: SelectionKeyEvent,
        at entry: SelectionPoint,
        in lines: [TerminalLine],
        viewportRows: Int = 24
    ) -> KeyboardSelectionResult {
        if !isActive {
            guard event == .entry else { return .ignored }
            return enter(at: entry, in: lines) ? .entered : .ignored
        }

        if event.key == .escape {
            leave()
            return .left
        }

        guard let command = Self.command(for: event) else { return .consumed }
        switch command {
        case .copy:
            return .copied(text(in: lines))
        case .selectAll:
            selectAll(in: lines)
        case .selectWord:
            selectWord(in: lines)
        case .selectLine:
            selectLine(in: lines)
        case .selectOutput:
            selectOutput(in: lines)
        case .toggleBlock:
            toggleBlock(in: lines)
        case .motion(let motion):
            move(motion, in: lines, viewportRows: viewportRows)
        }
        return .consumed
    }

    // MARK: - Granularity actions

    public mutating func selectAll(in lines: [TerminalLine]) {
        guard !lines.isEmpty else { return }
        isActive = true
        granularity = .character
        preferredColumn = nil
        model.selectAll(in: lines)
    }

    /// Select the word under the focus, then move by whole words.
    public mutating func selectWord(in lines: [TerminalLine]) {
        guard let point = currentFocus(in: lines) else { return }
        granularity = .word
        preferredColumn = point.column
        model.begin(at: point, clickCount: 2, in: lines)
    }

    /// Select the logical line under the focus, joining soft wraps.
    public mutating func selectLine(in lines: [TerminalLine]) {
        guard let point = currentFocus(in: lines) else { return }
        granularity = .line
        preferredColumn = point.column
        model.begin(at: point, clickCount: 3, in: lines)
    }

    /// Select command output bounded by shell-integration marks. A non-output
    /// line falls back to a character selection, matching a mouse gesture.
    public mutating func selectOutput(in lines: [TerminalLine]) {
        guard let point = currentFocus(in: lines) else { return }
        model.begin(at: point, kind: .output, in: lines)
        granularity = model.kind == .output ? .output : .character
        preferredColumn = point.column
    }

    /// Switch between a character range and a rectangular block.
    public mutating func toggleBlock(in lines: [TerminalLine]) {
        guard let point = currentFocus(in: lines) else { return }
        if granularity == .block {
            granularity = .character
            model.begin(at: point)
        } else {
            granularity = .block
            model.begin(at: point, kind: .block, in: lines)
        }
        preferredColumn = point.column
    }

    // MARK: - Motions

    private struct Cursor: Equatable {
        var line: Int
        var column: Int
    }

    private enum WordClass: Equatable {
        case whitespace
        case word
        case boundary
    }

    private enum Command: Equatable {
        case motion(SelectionMotion)
        case selectWord
        case selectLine
        case selectOutput
        case toggleBlock
        case selectAll
        case copy
    }

    private static func command(for event: SelectionKeyEvent) -> Command? {
        if event.command {
            switch event.key {
            case .leftArrow: return .motion(.lineStart)
            case .rightArrow: return .motion(.lineEnd)
            case .upArrow: return .motion(.documentStart)
            case .downArrow: return .motion(.documentEnd)
            case .character("a"), .character("A"): return .selectAll
            case .character("c"), .character("C"): return .copy
            default: return nil
            }
        }
        if event.option {
            switch event.key {
            case .leftArrow: return .motion(.wordBackward)
            case .rightArrow: return .motion(.wordForward)
            case .upArrow: return .motion(.logicalLineBackward)
            case .downArrow: return .motion(.logicalLineForward)
            default: return nil
            }
        }
        switch event.key {
        case .leftArrow: return .motion(.characterBackward)
        case .rightArrow: return .motion(.characterForward)
        case .upArrow: return .motion(.lineUp)
        case .downArrow: return .motion(.lineDown)
        case .home: return .motion(.lineStart)
        case .end: return .motion(.lineEnd)
        case .pageUp: return .motion(.pageUp)
        case .pageDown: return .motion(.pageDown)
        case .character("w"), .character("W"): return .selectWord
        case .character("l"), .character("L"): return .selectLine
        case .character("o"), .character("O"): return .selectOutput
        case .character("b"), .character("B"): return .toggleBlock
        default: return nil
        }
    }

    private func currentFocus(in lines: [TerminalLine]) -> SelectionPoint? {
        if let focus = model.focus, Self.clamp(focus, in: lines) != nil {
            return Self.clamp(focus, in: lines)
        }
        if let anchor = model.anchor, Self.clamp(anchor, in: lines) != nil {
            return Self.clamp(anchor, in: lines)
        }
        return nil
    }

    private mutating func move(
        _ motion: SelectionMotion,
        in lines: [TerminalLine],
        viewportRows: Int
    ) {
        guard let point = currentFocus(in: lines),
              let start = Self.cursor(for: point, in: lines)
        else { return }

        let vertical: Bool
        let target: Cursor?
        switch motion {
        case .characterBackward:
            vertical = false
            target = Self.previousCharacter(start, in: lines)
        case .characterForward:
            vertical = false
            target = Self.nextCharacter(start, in: lines)
        case .wordBackward:
            vertical = false
            target = Self.wordBackward(start, in: lines)
        case .wordForward:
            vertical = false
            target = Self.wordForward(start, in: lines)
        case .lineUp:
            vertical = true
            target = Self.vertical(start, by: -1, preferred: preferredColumn, in: lines)
        case .lineDown:
            vertical = true
            target = Self.vertical(start, by: 1, preferred: preferredColumn, in: lines)
        case .lineStart:
            vertical = false
            target = Cursor(line: Self.logicalStart(start.line, in: lines), column: 0)
        case .lineEnd:
            vertical = false
            let end = Self.logicalEnd(start.line, in: lines)
            target = Cursor(line: end, column: lines[end].cells.count)
        case .logicalLineBackward:
            vertical = false
            target = Self.logicalLineBackward(start, in: lines)
        case .logicalLineForward:
            vertical = false
            target = Self.logicalLineForward(start, in: lines)
        case .documentStart:
            vertical = false
            target = lines.isEmpty ? nil : Cursor(line: 0, column: 0)
        case .documentEnd:
            vertical = false
            target = lines.isEmpty
                ? nil
                : Cursor(line: lines.count - 1, column: lines[lines.count - 1].cells.count)
        case .pageUp:
            vertical = true
            target = Self.vertical(
                start,
                by: -max(1, viewportRows - 1),
                preferred: preferredColumn,
                in: lines
            )
        case .pageDown:
            vertical = true
            target = Self.vertical(
                start,
                by: max(1, viewportRows - 1),
                preferred: preferredColumn,
                in: lines
            )
        }

        guard let target else { return }
        let targetPoint = SelectionPoint(
            line: lines[target.line].id,
            column: Self.clampedColumn(target.column, in: lines[target.line])
        )

        switch granularity {
        case .character:
            if !model.isDragging || model.kind != .character {
                model.begin(at: point)
            }
            model.extend(to: targetPoint)
        case .block, .word, .line, .output:
            if !model.isDragging {
                model.begin(at: point)
            }
            model.drag(to: targetPoint, in: lines)
        }

        if !vertical {
            preferredColumn = targetPoint.column
        }
    }

    // MARK: - Position rules

    private static func clamp(_ point: SelectionPoint, in lines: [TerminalLine]) -> SelectionPoint? {
        guard let index = lines.index(of: point.line) else { return nil }
        let line = lines[index]
        return SelectionPoint(
            line: line.id,
            column: clampedColumn(point.column, in: line)
        )
    }

    private static func cursor(for point: SelectionPoint, in lines: [TerminalLine]) -> Cursor? {
        guard let index = lines.index(of: point.line) else { return nil }
        return Cursor(line: index, column: clampedColumn(point.column, in: lines[index]))
    }

    private static func clampedColumn(_ column: Int, in line: TerminalLine) -> Int {
        let maximum = line.cells.count
        var value = min(max(column, 0), maximum)
        if value > 0, value < maximum, line.cells[value].isContinuation {
            // The boundary landed inside a wide glyph. Snap to the glyph's
            // leading cell so the caret never splits it.
            while value > 0, line.cells[value].isContinuation {
                value -= 1
            }
        }
        return value
    }

    private static func nextCharacter(_ cursor: Cursor, in lines: [TerminalLine]) -> Cursor? {
        let line = lines[cursor.line]
        if cursor.column < line.cells.count {
            let width = max(1, line.cells[cursor.column].width)
            return Cursor(line: cursor.line, column: min(line.cells.count, cursor.column + width))
        }
        guard cursor.line + 1 < lines.count else { return nil }
        return Cursor(line: cursor.line + 1, column: 0)
    }

    private static func previousCharacter(_ cursor: Cursor, in lines: [TerminalLine]) -> Cursor? {
        if cursor.column > 0 {
            var index = cursor.column - 1
            while index > 0, lines[cursor.line].cells[index].isContinuation {
                index -= 1
            }
            return Cursor(line: cursor.line, column: index)
        }
        guard cursor.line > 0 else { return nil }
        return Cursor(line: cursor.line - 1, column: lines[cursor.line - 1].cells.count)
    }

    private static func vertical(
        _ cursor: Cursor,
        by delta: Int,
        preferred: Int?,
        in lines: [TerminalLine]
    ) -> Cursor? {
        guard !lines.isEmpty, delta != 0 else { return nil }
        let target = min(max(cursor.line + delta, 0), lines.count - 1)
        guard target != cursor.line else { return nil }
        let column = clampedColumn(preferred ?? cursor.column, in: lines[target])
        return Cursor(line: target, column: column)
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

    private static func logicalLineBackward(_ cursor: Cursor, in lines: [TerminalLine]) -> Cursor? {
        let start = logicalStart(cursor.line, in: lines)
        if cursor.column > 0 || cursor.line != start {
            return Cursor(line: start, column: 0)
        }
        guard start > 0 else { return nil }
        return Cursor(line: logicalStart(start - 1, in: lines), column: 0)
    }

    private static func logicalLineForward(_ cursor: Cursor, in lines: [TerminalLine]) -> Cursor? {
        let end = logicalEnd(cursor.line, in: lines)
        if cursor.line != end || cursor.column < lines[end].cells.count {
            return Cursor(line: end, column: lines[end].cells.count)
        }
        guard end + 1 < lines.count else { return nil }
        return Cursor(line: end + 1, column: 0)
    }

    // MARK: - Word rules

    /// Engine default word boundaries: whitespace and `"'│`|:;,()[]{}<>$`.
    /// Hyphens, slashes and dots stay inside a word.
    private static let wordBoundaries: Set<UInt32> = [
        0x0000, 0x0020, 0x0009, 0x0027, 0x0022, 0x2502, 0x0060, 0x007C,
        0x003A, 0x003B, 0x002C, 0x0028, 0x0029, 0x005B, 0x005D, 0x007B,
        0x007D, 0x003C, 0x003E, 0x0024,
    ]

    private static func wordClass(at cursor: Cursor, in lines: [TerminalLine]) -> WordClass {
        let cells = lines[cursor.line].cells
        guard cursor.column >= 0, cursor.column < cells.count else { return .whitespace }
        let cell = cells[cursor.column]
        if cell.isContinuation { return .word }
        if cell.text.isEmpty { return .whitespace }
        if cell.text.allSatisfy({ $0.isWhitespace }) { return .whitespace }
        if let scalar = cell.text.unicodeScalars.first,
           wordBoundaries.contains(scalar.value) {
            return .boundary
        }
        return .word
    }

    private static func wordForward(_ cursor: Cursor, in lines: [TerminalLine]) -> Cursor? {
        guard var probe = nextCharacter(cursor, in: lines) else { return nil }

        // Start of a whitespace run: the motion lands at the end of the next
        // word. Starting elsewhere lands at the end of the current run.
        while wordClass(at: probe, in: lines) == .whitespace {
            guard let following = nextCharacter(probe, in: lines) else { return nil }
            probe = following
        }

        let target = wordClass(at: probe, in: lines)
        while let following = nextCharacter(probe, in: lines) {
            if wordClass(at: following, in: lines) != target {
                return following
            }
            probe = following
        }
        return probe
    }

    private static func wordBackward(_ cursor: Cursor, in lines: [TerminalLine]) -> Cursor? {
        guard var previous = previousCharacter(cursor, in: lines) else { return nil }
        while wordClass(at: previous, in: lines) == .whitespace {
            guard let preceding = previousCharacter(previous, in: lines) else { return nil }
            previous = preceding
        }
        let target = wordClass(at: previous, in: lines)
        while let preceding = previousCharacter(previous, in: lines),
              wordClass(at: preceding, in: lines) == target {
            previous = preceding
        }
        return previous
    }
}
