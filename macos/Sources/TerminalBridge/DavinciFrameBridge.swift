import CDavinci
import Foundation
import TerminalView

extension TerminalFrame {
    /// Convert one C ABI frame into the value type the renderer draws. The C
    /// frame is an immutable copy; the caller releases it after this returns.
    public static func from(davinciFrame frame: UnsafePointer<davinci_frame>) -> TerminalFrame {
        let value = frame.pointee
        let columns = Int(value.cols)
        let rows = Int(value.row_count)
        guard columns > 0, rows > 0, value.cells != nil else {
            return TerminalFrame(
                columns: max(0, columns),
                rows: max(0, rows),
                mouseTrackingMode: value.mouse_tracking_mode,
                mouseSGREnabled: value.mouse_sgr_enabled != 0
            )
        }

        var clusters: [UInt32: (offset: UInt32, length: UInt32)] = [:]
        if let graphemes = value.graphemes {
            clusters.reserveCapacity(Int(value.grapheme_count))
            for index in 0..<Int(value.grapheme_count) {
                let grapheme = graphemes[index]
                clusters[grapheme.cell] = (grapheme.offset, grapheme.length)
            }
        }

        let codepoints: UnsafePointer<UInt32>? = value.codepoints
        var screenRows: [TerminalRow] = []
        screenRows.reserveCapacity(rows)
        for row in 0..<rows {
            var rowCells: [TerminalCell] = []
            rowCells.reserveCapacity(columns)
            for column in 0..<columns {
                let index = UInt32(row * columns + column)
                rowCells.append(Self.cell(at: index, frame: value, clusters: clusters, codepoints: codepoints))
            }
            screenRows.append(TerminalRow(cells: rowCells))
        }

        let shape = Self.cursorShape(value.cursor_style)
        let blinking = value.cursor_blinking != 0
        let cursor = TerminalCursor(
            column: Int(value.cursor_col),
            row: Int(value.cursor_row),
            shape: shape,
            visible: value.cursor_visible != 0,
            blinking: blinking,
            blinkOverride: blinking ? .blinking : (shape == .block ? nil : .steady),
            color: value.cursor_color_default != 0 ? nil : Self.color(value.cursor_color, isBackground: false)
        )

        var rowIDs: [UInt64] = []
        if let ids = value.row_ids, value.row_count > 0 {
            rowIDs.reserveCapacity(rows)
            for row in 0..<rows {
                let pair = ids[row].bits
                // The engine identifies a row with 128 bits; a selection only
                // needs a stable value that is unique among visible rows.
                rowIDs.append(pair.0 ^ (pair.1 &* 0x9E37_79B9_7F4A_7C15))
            }
        }

        return TerminalFrame(
            columns: columns,
            rows: rows,
            screen: .primary,
            history: [],
            screenRows: screenRows,
            rowIDs: rowIDs,
            scrollbackOffset: 0,
            cursor: cursor,
            defaultForeground: Self.color(value.default_fg, isBackground: false),
            defaultBackground: Self.color(value.default_bg, isBackground: true),
            mouseTrackingMode: value.mouse_tracking_mode,
            mouseSGREnabled: value.mouse_sgr_enabled != 0
        )
    }

    public static func davinciDirtyRows(_ frame: UnsafePointer<davinci_frame>) -> [UInt32] {
        let value = frame.pointee
        guard value.dirty_row_count > 0, let rows = value.dirty_rows else { return [] }
        return (0..<Int(value.dirty_row_count)).map { rows[$0] }
    }

    private static func cell(
        at index: UInt32,
        frame: davinci_frame,
        clusters: [UInt32: (offset: UInt32, length: UInt32)],
        codepoints: UnsafePointer<UInt32>?
    ) -> TerminalCell {
        guard let cells = frame.cells else { return .blank }
        let raw = cells[Int(index)]
        if raw.width == 0 {
            return .continuation
        }

        let text: String
        if let cluster = clusters[index], let codepoints, cluster.length > 0 {
            var scalars = String.UnicodeScalarView()
            for offset in 0..<Int(cluster.length) {
                let point = codepoints[Int(cluster.offset) + offset]
                if let scalar = Unicode.Scalar(point) {
                    scalars.append(scalar)
                }
            }
            text = String(scalars)
        } else if raw.text == 0 {
            text = " "
        } else if let scalar = Unicode.Scalar(raw.text) {
            text = String(scalar)
        } else {
            text = " "
        }

        var attributes: CellAttributes = []
        let style = raw.style
        if style & 1 << 0 != 0 { attributes.insert(.bold) }
        if style & 1 << 1 != 0 { attributes.insert(.italic) }
        if style & 1 << 2 != 0 { attributes.insert(.dim) }
        if style & 1 << 3 != 0 { attributes.insert(.blink) }
        if style & 1 << 4 != 0 { attributes.insert(.inverse) }
        if style & 1 << 5 != 0 { attributes.insert(.hidden) }
        if style & 1 << 6 != 0 { attributes.insert(.strikethrough) }
        if style & 0x0700 != 0 { attributes.insert(.underline) }

        return TerminalCell(
            text: text,
            width: max(1, raw.width),
            foreground: color(raw.fg, isBackground: false),
            background: color(raw.bg, isBackground: true),
            attributes: attributes,
            isHyperlink: raw.flags & UInt8(truncatingIfNeeded: DAVINCI_CELL_HYPERLINK.rawValue) != 0
        )
    }

    private static func color(_ value: UInt32, isBackground: Bool) -> TerminalColor {
        if value == UInt32(DAVINCI_COLOR_DEFAULT) {
            return isBackground ? .defaultBackground : .defaultForeground
        }
        if value & 0x8000_0000 != 0 {
            return .indexed(UInt8(truncatingIfNeeded: value))
        }
        return .rgb(
            r: UInt8((value >> 16) & 0xFF),
            g: UInt8((value >> 8) & 0xFF),
            b: UInt8(value & 0xFF)
        )
    }

    private static func cursorShape(_ style: UInt32) -> CursorShape {
        switch style {
        case 1: return .block
        case 2: return .underline
        case 3: return .hollowBlock
        default: return .bar
        }
    }
}
