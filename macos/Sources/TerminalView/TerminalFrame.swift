import CoreGraphics
import Foundation

/// A colour as the mirror reports it. `defaultForeground` and
/// `defaultBackground` resolve against the viewing client's palette; a mirror
/// never embeds the client's theme in the frame.
public enum TerminalColor: Equatable, Hashable, Sendable {
    case defaultForeground
    case defaultBackground
    case indexed(UInt8)
    case rgb(r: UInt8, g: UInt8, b: UInt8)
}

extension TerminalColor: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        switch value {
        case "default-fg":
            self = .defaultForeground
        case "default-bg":
            self = .defaultBackground
        default:
            let parts = value.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "unknown terminal colour \(value)"
                )
            }
            if parts[0] == "indexed", let index = UInt8(parts[1]) {
                self = .indexed(index)
                return
            }
            if parts[0] == "rgb" {
                let components = parts[1].split(separator: ",", omittingEmptySubsequences: false)
                if components.count == 3,
                   let r = UInt8(components[0]),
                   let g = UInt8(components[1]),
                   let b = UInt8(components[2]) {
                    self = .rgb(r: r, g: g, b: b)
                    return
                }
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "unknown terminal colour \(value)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .defaultForeground:
            try container.encode("default-fg")
        case .defaultBackground:
            try container.encode("default-bg")
        case .indexed(let index):
            try container.encode("indexed:\(index)")
        case .rgb(let r, let g, let b):
            try container.encode("rgb:\(r),\(g),\(b)")
        }
    }
}

/// Cell decorations that the reference renderer understands. Unknown engine
/// attributes are dropped rather than guessed; P8 adds the rest with goldens.
public struct CellAttributes: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let bold = CellAttributes(rawValue: 1 << 0)
    public static let italic = CellAttributes(rawValue: 1 << 1)
    public static let underline = CellAttributes(rawValue: 1 << 2)
    public static let strikethrough = CellAttributes(rawValue: 1 << 3)
    public static let dim = CellAttributes(rawValue: 1 << 4)
    public static let inverse = CellAttributes(rawValue: 1 << 5)
    public static let hidden = CellAttributes(rawValue: 1 << 6)
    public static let blink = CellAttributes(rawValue: 1 << 7)
}

extension CellAttributes: Codable {
    private static let names: [(String, CellAttributes)] = [
        ("bold", .bold),
        ("italic", .italic),
        ("underline", .underline),
        ("strikethrough", .strikethrough),
        ("dim", .dim),
        ("inverse", .inverse),
        ("hidden", .hidden),
        ("blink", .blink),
    ]

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = []
            return
        }
        let values = try container.decode([String].self)
        var attributes: CellAttributes = []
        for value in values {
            guard let match = Self.names.first(where: { $0.0 == value }) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "unknown cell attribute \(value)"
                )
            }
            attributes.insert(match.1)
        }
        self = attributes
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Self.names.filter { contains($0.1) }.map(\.0))
    }
}

/// One cell of a mirror row. `width` is 2 for a wide glyph and 0 for the
/// continuation cell that follows it. `text` holds a whole grapheme cluster so
/// combining marks and emoji stay attached to their base.
public struct TerminalCell: Equatable, Hashable, Sendable {
    public var text: String
    public var width: UInt8
    public var foreground: TerminalColor
    public var background: TerminalColor
    public var attributes: CellAttributes
    /// True for an explicit OSC 8 hyperlink. The visible text is not the
    /// target: the URI comes from the mirror's hyperlink lookup.
    public var isHyperlink: Bool

    public init(
        text: String = " ",
        width: UInt8 = 1,
        foreground: TerminalColor = .defaultForeground,
        background: TerminalColor = .defaultBackground,
        attributes: CellAttributes = [],
        isHyperlink: Bool = false
    ) {
        self.text = text
        self.width = width
        self.foreground = foreground
        self.background = background
        self.attributes = attributes
        self.isHyperlink = isHyperlink
    }

    public static let blank = TerminalCell()
    public static let continuation = TerminalCell(
        text: "",
        width: 0
    )

    public var isContinuation: Bool { width == 0 }
}

extension TerminalCell: Codable {
    private enum CodingKeys: String, CodingKey {
        case text, width, foreground, background, attributes
        case isHyperlink = "is_hyperlink"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decodeIfPresent(String.self, forKey: .text) ?? " "
        self.width = try container.decodeIfPresent(UInt8.self, forKey: .width) ?? 1
        self.foreground = try container.decodeIfPresent(TerminalColor.self, forKey: .foreground)
            ?? .defaultForeground
        self.background = try container.decodeIfPresent(TerminalColor.self, forKey: .background)
            ?? .defaultBackground
        self.attributes = try container.decodeIfPresent(CellAttributes.self, forKey: .attributes) ?? []
        self.isHyperlink = try container.decodeIfPresent(Bool.self, forKey: .isHyperlink) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if text != " " { try container.encode(text, forKey: .text) }
        if width != 1 { try container.encode(width, forKey: .width) }
        if foreground != .defaultForeground { try container.encode(foreground, forKey: .foreground) }
        if background != .defaultBackground { try container.encode(background, forKey: .background) }
        if !attributes.isEmpty { try container.encode(attributes, forKey: .attributes) }
        if isHyperlink { try container.encode(true, forKey: .isHyperlink) }
    }
}

public struct TerminalRow: Equatable, Hashable, Sendable {
    public var cells: [TerminalCell]
    public var softWrapped: Bool

    public init(cells: [TerminalCell] = [], softWrapped: Bool = false) {
        self.cells = cells
        self.softWrapped = softWrapped
    }

    /// A row of `columns` blank cells. Fixtures and the C adapter both need a
    /// deterministic short-row policy: pad on the right, never invent content.
    public static func blank(columns: Int, softWrapped: Bool = false) -> TerminalRow {
        TerminalRow(
            cells: Array(repeating: .blank, count: max(0, columns)),
            softWrapped: softWrapped
        )
    }

    /// Convenience for tests and fixtures: every character occupies one cell.
    public init(text: String, softWrapped: Bool = false) {
        self.init(
            cells: text.map { TerminalCell(text: String($0), width: 1) },
            softWrapped: softWrapped
        )
    }

    /// Convenience for rows with explicit widths. A zero width is a wide
    /// glyph's continuation cell.
    public init(cells: [(text: String, width: UInt8)], softWrapped: Bool = false) {
        self.init(
            cells: cells.map { TerminalCell(text: $0.text, width: $0.width) },
            softWrapped: softWrapped
        )
    }
}

extension TerminalRow: Codable {
    private enum CodingKeys: String, CodingKey {
        case cells, softWrapped = "soft_wrapped"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.cells = try container.decodeIfPresent([TerminalCell].self, forKey: .cells) ?? []
        self.softWrapped = try container.decodeIfPresent(Bool.self, forKey: .softWrapped) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(cells, forKey: .cells)
        if softWrapped { try container.encode(softWrapped, forKey: .softWrapped) }
    }
}

public enum TerminalScreenMode: String, Codable, Sendable {
    case primary
    case alternate
}

public enum CursorShape: String, Codable, Sendable {
    case block
    case bar
    case underline
    case hollowBlock = "hollow-block"
}

/// The program's blink choice when it made one. The engine reports a single
/// blink flag, so a client can only tell the choices the shape distinguishes:
/// a blinking style or mode 12 on sets `.blinking`, and a steady bar or
/// underline sets `.steady`. A steady block reads like the default, so it
/// leaves the client setting in charge.
public enum CursorBlinkOverride: String, Codable, Sendable {
    case blinking
    case steady
}

public struct TerminalCursor: Equatable, Hashable, Codable, Sendable {
    public var column: Int
    public var row: Int
    public var shape: CursorShape
    public var visible: Bool
    /// The engine may ask the cursor to blink. The view owns the phase; the
    /// frame only carries the request so a mirror stays a pure value.
    public var blinking: Bool
    /// The program's explicit blink choice when it is distinguishable from
    /// the engine default. Nil leaves blinking to the client setting.
    public var blinkOverride: CursorBlinkOverride?
    /// An explicit cursor colour, or nil to use the client's palette.
    public var color: TerminalColor?

    public init(
        column: Int,
        row: Int,
        shape: CursorShape = .block,
        visible: Bool = true,
        blinking: Bool = false,
        blinkOverride: CursorBlinkOverride? = nil,
        color: TerminalColor? = nil
    ) {
        self.column = column
        self.row = row
        self.shape = shape
        self.visible = visible
        self.blinking = blinking
        self.blinkOverride = blinkOverride
        self.color = color
    }

    private enum CodingKeys: String, CodingKey {
        case column, row, shape, visible, blinking, color
        case blinkOverride = "blink_override"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.column = try container.decode(Int.self, forKey: .column)
        self.row = try container.decode(Int.self, forKey: .row)
        self.shape = try container.decodeIfPresent(CursorShape.self, forKey: .shape) ?? .block
        self.visible = try container.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        self.blinking = try container.decodeIfPresent(Bool.self, forKey: .blinking) ?? false
        self.blinkOverride = try container.decodeIfPresent(
            CursorBlinkOverride.self,
            forKey: .blinkOverride
        )
        self.color = try container.decodeIfPresent(TerminalColor.self, forKey: .color)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(column, forKey: .column)
        try container.encode(row, forKey: .row)
        try container.encode(shape, forKey: .shape)
        try container.encode(visible, forKey: .visible)
        if blinking { try container.encode(blinking, forKey: .blinking) }
        if let blinkOverride { try container.encode(blinkOverride, forKey: .blinkOverride) }
        if let color { try container.encode(color, forKey: .color) }
    }
}

/// One direct inline image placement from the mirror. `row` and `column` are
/// viewport cells; `width` and `height` span grid cells. `data` holds the
/// encoded pixels when the client could copy them. The ABI may report only the
/// placement today, in which case the reference renderer draws a placeholder
/// and the cache has nothing to retain.
public struct TerminalImage: Equatable, Hashable, Codable, Sendable {
    public var id: UInt32
    public var row: Int
    public var column: Int
    public var width: Int
    public var height: Int
    public var layer: UInt32
    public var z: Int
    public var data: Data?

    public init(
        id: UInt32,
        row: Int,
        column: Int,
        width: Int,
        height: Int,
        layer: UInt32 = 0,
        z: Int = 0,
        data: Data? = nil
    ) {
        self.id = id
        self.row = row
        self.column = column
        self.width = max(0, width)
        self.height = max(0, height)
        self.layer = layer
        self.z = z
        self.data = data
    }

    private enum CodingKeys: String, CodingKey {
        case id, row, column, width, height, layer, z, data
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UInt32.self, forKey: .id),
            row: try container.decode(Int.self, forKey: .row),
            column: try container.decode(Int.self, forKey: .column),
            width: try container.decodeIfPresent(Int.self, forKey: .width) ?? 0,
            height: try container.decodeIfPresent(Int.self, forKey: .height) ?? 0,
            layer: try container.decodeIfPresent(UInt32.self, forKey: .layer) ?? 0,
            z: try container.decodeIfPresent(Int.self, forKey: .z) ?? 0,
            data: try container.decodeIfPresent(Data.self, forKey: .data)
        )
    }
}

/// One immutable frame acquired from the mirror. The frame includes the live
/// screen and any history already restored behind it; the view resolves the
/// visible window so scrolling never mutates the mirror.
public struct TerminalFrame: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var screen: TerminalScreenMode
    public var history: [TerminalRow]
    public var screenRows: [TerminalRow]
    /// Stable identities for `screenRows`, in the same order. They survive
    /// viewport scrolling, so an app selection or find result stays on its
    /// text while output arrives. Empty when the source does not supply them.
    public var rowIDs: [UInt64]
    public var scrollbackOffset: Int
    public var cursor: TerminalCursor?
    public var defaultForeground: TerminalColor
    public var defaultBackground: TerminalColor
    public var images: [TerminalImage]
    /// Current DEC mouse tracking mode from the client mirror (0 none, 1
    /// X10, 2 normal, 3 button, 4 any) and the independent SGR format mode.
    public var mouseTrackingMode: UInt32
    public var mouseSGREnabled: Bool
    public var mouseReportingEnabled: Bool { mouseTrackingMode != 0 || mouseSGREnabled }

    public init(
        columns: Int,
        rows: Int,
        screen: TerminalScreenMode = .primary,
        history: [TerminalRow] = [],
        screenRows: [TerminalRow] = [],
        rowIDs: [UInt64] = [],
        scrollbackOffset: Int = 0,
        cursor: TerminalCursor? = nil,
        defaultForeground: TerminalColor = .defaultForeground,
        defaultBackground: TerminalColor = .defaultBackground,
        images: [TerminalImage] = [],
        mouseTrackingMode: UInt32 = 0,
        mouseSGREnabled: Bool = false
    ) {
        self.columns = max(0, columns)
        self.rows = max(0, rows)
        self.screen = screen
        self.history = history
        self.screenRows = screenRows
        self.rowIDs = rowIDs
        self.scrollbackOffset = scrollbackOffset
        self.cursor = cursor
        self.defaultForeground = defaultForeground
        self.defaultBackground = defaultBackground
        self.images = images
        self.mouseTrackingMode = mouseTrackingMode
        self.mouseSGREnabled = mouseSGREnabled
    }

    /// The rows the viewport currently shows, top to bottom, plus where the
    /// cursor lands after scrollback resolution. Alternate screen has no
    /// history by construction, so an offset is ignored there.
    public func resolve() -> ResolvedFrame {
        guard columns > 0, rows > 0 else {
            return ResolvedFrame(rows: [], cursorRow: nil, firstSourceRow: 0)
        }

        let combined: [TerminalRow]
        let requestedOffset: Int
        switch screen {
        case .alternate:
            combined = screenRows
            requestedOffset = 0
        case .primary:
            combined = history + screenRows
            requestedOffset = scrollbackOffset
        }

        let total = combined.count
        let maximumOffset = max(0, total - rows)
        let offset = min(max(0, requestedOffset), maximumOffset)
        let end = total - offset
        let start = end - rows

        var visible: [TerminalRow] = []
        visible.reserveCapacity(rows)
        for index in 0..<rows {
            let source = start + index
            if source >= 0, source < total {
                visible.append(normalized(combined[source]))
            } else {
                visible.append(.blank(columns: columns))
            }
        }

        var cursorRow: Int?
        if let cursor, cursor.visible, observedColumn(cursor.column) {
            let sourceRow = screen == .alternate ? cursor.row : history.count + cursor.row
            let row = sourceRow - start
            if row >= 0, row < rows {
                cursorRow = row
            }
        }
        return ResolvedFrame(rows: visible, cursorRow: cursorRow, firstSourceRow: start)
    }

    private func observedColumn(_ column: Int) -> Bool {
        column >= 0 && column < columns
    }

    /// Clip or pad a source row to exactly `columns`. A wide glyph that cannot
    /// fit is omitted rather than split into a dangling continuation cell.
    private func normalized(_ row: TerminalRow) -> TerminalRow {
        var cells = [TerminalCell](repeating: .blank, count: columns)
        var column = 0
        var index = 0
        while index < row.cells.count, column < columns {
            let cell = row.cells[index]
            index += 1
            if cell.isContinuation { continue }

            let width = max(1, Int(cell.width))
            guard column + width <= columns else { break }
            cells[column] = cell
            if width == 2 {
                cells[column + 1] = .continuation
            }
            column += width

            while index < row.cells.count, row.cells[index].isContinuation {
                index += 1
            }
        }
        return TerminalRow(cells: cells, softWrapped: row.softWrapped)
    }
}

extension TerminalFrame: Codable {
    private enum CodingKeys: String, CodingKey {
        case columns, rows, screen, history
        case screenRows = "screen_rows"
        case rowIDs = "row_ids"
        case scrollbackOffset = "scrollback_offset"
        case cursor
        case defaultForeground = "default_foreground"
        case defaultBackground = "default_background"
        case images
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            columns: try container.decode(Int.self, forKey: .columns),
            rows: try container.decode(Int.self, forKey: .rows),
            screen: try container.decodeIfPresent(TerminalScreenMode.self, forKey: .screen)
                ?? .primary,
            history: try container.decodeIfPresent([TerminalRow].self, forKey: .history) ?? [],
            screenRows: try container.decodeIfPresent([TerminalRow].self, forKey: .screenRows) ?? [],
            rowIDs: try container.decodeIfPresent([UInt64].self, forKey: .rowIDs) ?? [],
            scrollbackOffset: try container.decodeIfPresent(Int.self, forKey: .scrollbackOffset) ?? 0,
            cursor: try container.decodeIfPresent(TerminalCursor.self, forKey: .cursor),
            defaultForeground: try container.decodeIfPresent(TerminalColor.self, forKey: .defaultForeground)
                ?? .defaultForeground,
            defaultBackground: try container.decodeIfPresent(TerminalColor.self, forKey: .defaultBackground)
                ?? .defaultBackground,
            images: try container.decodeIfPresent([TerminalImage].self, forKey: .images) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(columns, forKey: .columns)
        try container.encode(rows, forKey: .rows)
        try container.encode(screen, forKey: .screen)
        try container.encode(history, forKey: .history)
        try container.encode(screenRows, forKey: .screenRows)
        if !rowIDs.isEmpty { try container.encode(rowIDs, forKey: .rowIDs) }
        try container.encode(scrollbackOffset, forKey: .scrollbackOffset)
        try container.encodeIfPresent(cursor, forKey: .cursor)
        try container.encode(defaultForeground, forKey: .defaultForeground)
        try container.encode(defaultBackground, forKey: .defaultBackground)
        if !images.isEmpty { try container.encode(images, forKey: .images) }
    }
}

/// A frame after scrollback and alternate-screen resolution. `firstSourceRow`
/// is the source index of the top visible row; it is negative when the screen
/// is taller than the available rows and the top is padded.
public struct ResolvedFrame: Equatable, Sendable {
    public var rows: [TerminalRow]
    public var cursorRow: Int?
    public var firstSourceRow: Int

    public init(rows: [TerminalRow], cursorRow: Int?, firstSourceRow: Int) {
        self.rows = rows
        self.cursorRow = cursorRow
        self.firstSourceRow = firstSourceRow
    }

    /// Visible text as rows of grapheme clusters. Wide continuation cells are
    /// skipped, which is also the only form that can be compared portably.
    public var textRows: [String] {
        rows.map { row in
            var text = ""
            for cell in row.cells where !cell.isContinuation {
                text += cell.attributes.contains(.hidden) ? " " : cell.text
            }
            return text
        }
    }
}
