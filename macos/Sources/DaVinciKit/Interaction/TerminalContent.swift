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

/// A single line of terminal content with a stable identity.
public struct TerminalLine: Equatable, Sendable {
    public let id: LineID
    public let cells: [TerminalCell]
    /// True when the next line is a visual continuation of this one.
    public let isWrapped: Bool

    public init(id: LineID, cells: [TerminalCell], isWrapped: Bool = false) {
        self.id = id
        self.cells = cells
        self.isWrapped = isWrapped
    }

    /// Convenience for tests and plain text. Every character takes one column;
    /// wide glyphs use the explicit `cells` initializer.
    public init(id: LineID, text: String, isWrapped: Bool = false) {
        self.init(
            id: id,
            cells: text.map { TerminalCell(text: String($0), width: 1) },
            isWrapped: isWrapped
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
