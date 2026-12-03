import Foundation

/// Identifies a terminal line independently of where it currently sits in the
/// viewport. Selection anchors by line ID so new output above the viewport
/// cannot drag a selection onto different text.
public struct LineID: Hashable, Comparable, Sendable {
    public let raw: UInt64

    public init(_ raw: UInt64) {
        self.raw = raw
    }

    public static func < (lhs: LineID, rhs: LineID) -> Bool {
        lhs.raw < rhs.raw
    }
}

/// One column slot of a terminal line.
///
/// A wide glyph occupies two slots: the leading cell carries the text and a
/// width of two, and the following slot is a continuation with width zero and
/// no text. Selection snaps to the leading cell so it never cuts a glyph.
public struct TerminalCell: Equatable, Sendable {
    public let text: String
    public let width: Int

    public init(text: String, width: Int) {
        precondition(width == 0 || width == 1 || width == 2, "cell width is 0, 1 or 2")
        self.text = text
        self.width = width
    }

    public static let blank = TerminalCell(text: " ", width: 1)
    public static let continuation = TerminalCell(text: "", width: 0)

    public var isContinuation: Bool {
        width == 0
    }

    public var isBlank: Bool {
        width == 0 || text.isEmpty || (width == 1 && text == " ")
    }
}

/// Semantic role of a line, reported by shell integration. Output selection
/// uses it to stop at prompt and command boundaries.
public enum TerminalLineSemantic: Equatable, Sendable {
    case output
    case prompt
    case input
}

/// A single line of terminal content with a stable identity.
public struct TerminalLine: Equatable, Sendable {
    public let id: LineID
    public let cells: [TerminalCell]
    /// True when the next line is a visual continuation of this one.
    public let isWrapped: Bool
    /// Shell-integration role. Lines without marks default to output so a
    /// pane still has a well-defined output region.
    public let semantic: TerminalLineSemantic

    public init(
        id: LineID,
        cells: [TerminalCell],
        isWrapped: Bool = false,
        semantic: TerminalLineSemantic = .output
    ) {
        self.id = id
        self.cells = cells
        self.isWrapped = isWrapped
        self.semantic = semantic
    }

    /// Convenience for tests and plain text. Every character takes one column;
    /// wide glyphs use the explicit `cells` initializer.
    public init(
        id: LineID,
        text: String,
        isWrapped: Bool = false,
        semantic: TerminalLineSemantic = .output
    ) {
        self.init(
            id: id,
            cells: text.map { TerminalCell(text: String($0), width: 1) },
            isWrapped: isWrapped,
            semantic: semantic
        )
    }

    public var text: String {
        cells.map(\.text).joined()
    }
}

extension Array where Element == TerminalLine {
    /// Index of the line carrying `id`, or nil when it has scrolled out of
    /// retained history.
    func index(of id: LineID) -> Int? {
        firstIndex { $0.id == id }
    }
}
