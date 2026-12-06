import CoreGraphics

/// Box-drawing (U+2500–U+257F) and block elements (U+2580–U+259F) drawn as
/// geometry. Font glyphs for these rarely fill the cell exactly, so borders
/// built from them show gaps and steps; geometry meets every cell edge.
/// The context is y-up and its fill colour is the glyph colour.
enum TerminalBoxDrawing {
    static func handles(_ scalar: Unicode.Scalar) -> Bool {
        (0x2500...0x259F).contains(scalar.value)
    }

    static func draw(_ scalar: Unicode.Scalar, in rect: CGRect, context: CGContext, bold: Bool) {
        let value = scalar.value
        context.saveGState()
        defer { context.restoreGState() }
        if value >= 0x2580 {
            drawBlock(value, in: rect, context: context)
            return
        }
        let light = max(1, (rect.height / 16).rounded())
        let heavy = light * 2
        switch value {
        case 0x2504...0x250B, 0x254C...0x254F:
            drawDash(value, in: rect, context: context, light: light, heavy: heavy)
        case 0x256D...0x2570:
            drawArc(value, in: rect, context: context, width: light)
        case 0x2571...0x2573:
            drawDiagonal(value, in: rect, context: context, width: light)
        default:
            guard let arms = lineArms(value) else { return }
            drawArms(arms, in: rect, context: context, light: light, heavy: heavy)
        }
    }

    // MARK: - Lines

    /// Weight of each arm: 0 none, 1 light, 2 heavy, 3 double.
    private struct Arms {
        var up: UInt8
        var right: UInt8
        var down: UInt8
        var left: UInt8
    }

    /// Up, right, down, left for U+2500–U+257F, four digits per character.
    /// Dashes, arcs and diagonals are drawn separately and hold "----".
    private static let armTable: [String] = [
        "0101", "0202", "1010", "2020", "----", "----", "----", "----",
        "----", "----", "----", "----", "0110", "0210", "0120", "0220",
        "0011", "0012", "0021", "0022", "1100", "1200", "2100", "2200",
        "1001", "1002", "2001", "2002", "1110", "1210", "2110", "1120",
        "2120", "2210", "1220", "2220", "1011", "1012", "2011", "1021",
        "2021", "2012", "1022", "2022", "0111", "0112", "0211", "0212",
        "0121", "0122", "0221", "0222", "1101", "1102", "1201", "1202",
        "2101", "2102", "2201", "2202", "1111", "1112", "1211", "1212",
        "2111", "1121", "2121", "2112", "2211", "1122", "1221", "2212",
        "1222", "2122", "2221", "2222", "----", "----", "----", "----",
        "0303", "3030", "0310", "0130", "0330", "0013", "0031", "0033",
        "1300", "3100", "3300", "1003", "3001", "3003", "1310", "3130",
        "3330", "1013", "3031", "3033", "0313", "0131", "0333", "1303",
        "3101", "3303", "1313", "3131", "3333", "----", "----", "----",
        "----", "----", "----", "----", "0001", "1000", "0100", "0010",
        "0002", "2000", "0200", "0020", "0201", "1020", "0102", "2010",
    ]

    private static func lineArms(_ value: UInt32) -> Arms? {
        let index = Int(value - 0x2500)
        guard index >= 0, index < armTable.count else { return nil }
        let digits = Array(armTable[index].utf8)
        guard digits.count == 4, digits[0] != UInt8(ascii: "-") else { return nil }
        let zero = UInt8(ascii: "0")
        return Arms(
            up: digits[0] - zero,
            right: digits[1] - zero,
            down: digits[2] - zero,
            left: digits[3] - zero
        )
    }

    private static func snap(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    private static func drawArms(
        _ arms: Arms,
        in rect: CGRect,
        context: CGContext,
        light: CGFloat,
        heavy: CGFloat
    ) {
        let midX = snap(rect.midX)
        let midY = snap(rect.midY)
        let gap = light
        // The widest crossing arm decides how far each arm reaches past the
        // centre, so corners and tees close without a notch.
        func reach(_ weight: UInt8) -> CGFloat {
            switch weight {
            case 1: return light / 2
            case 2: return heavy / 2
            case 3: return gap + light / 2
            default: return 0
            }
        }
        let verticalReach = max(reach(arms.left), reach(arms.right))
        let horizontalReach = max(reach(arms.up), reach(arms.down))

        func vertical(_ weight: UInt8, from y0: CGFloat, to y1: CGFloat) {
            let low = min(y0, y1)
            let height = abs(y1 - y0)
            switch weight {
            case 1: context.fill(CGRect(x: midX - light / 2, y: low, width: light, height: height))
            case 2: context.fill(CGRect(x: midX - heavy / 2, y: low, width: heavy, height: height))
            case 3:
                context.fill(CGRect(x: midX - gap - light / 2, y: low, width: light, height: height))
                context.fill(CGRect(x: midX + gap - light / 2, y: low, width: light, height: height))
            default: break
            }
        }

        func horizontal(_ weight: UInt8, from x0: CGFloat, to x1: CGFloat) {
            let low = min(x0, x1)
            let width = abs(x1 - x0)
            switch weight {
            case 1: context.fill(CGRect(x: low, y: midY - light / 2, width: width, height: light))
            case 2: context.fill(CGRect(x: low, y: midY - heavy / 2, width: width, height: heavy))
            case 3:
                context.fill(CGRect(x: low, y: midY - gap - light / 2, width: width, height: light))
                context.fill(CGRect(x: low, y: midY + gap - light / 2, width: width, height: light))
            default: break
            }
        }

        // y-up: "up" runs from the centre to the top edge.
        vertical(arms.up, from: midY - verticalReach, to: rect.maxY)
        vertical(arms.down, from: rect.minY, to: midY + verticalReach)
        horizontal(arms.right, from: midX - horizontalReach, to: rect.maxX)
        horizontal(arms.left, from: rect.minX, to: midX + horizontalReach)
    }

    private static func drawDash(
        _ value: UInt32,
        in rect: CGRect,
        context: CGContext,
        light: CGFloat,
        heavy: CGFloat
    ) {
        let segments: Int
        let horizontal: Bool
        let thick: Bool
        switch value {
        case 0x2504: (segments, horizontal, thick) = (3, true, false)
        case 0x2505: (segments, horizontal, thick) = (3, true, true)
        case 0x2506: (segments, horizontal, thick) = (3, false, false)
        case 0x2507: (segments, horizontal, thick) = (3, false, true)
        case 0x2508: (segments, horizontal, thick) = (4, true, false)
        case 0x2509: (segments, horizontal, thick) = (4, true, true)
        case 0x250A: (segments, horizontal, thick) = (4, false, false)
        case 0x250B: (segments, horizontal, thick) = (4, false, true)
        case 0x254C: (segments, horizontal, thick) = (2, true, false)
        case 0x254D: (segments, horizontal, thick) = (2, true, true)
        case 0x254E: (segments, horizontal, thick) = (2, false, false)
        default: (segments, horizontal, thick) = (2, false, true)
        }
        let width = thick ? heavy : light
        let length = horizontal ? rect.width : rect.height
        let step = length / CGFloat(segments)
        let dash = step * 0.6
        for index in 0..<segments {
            let start = CGFloat(index) * step + (step - dash) / 2
            if horizontal {
                context.fill(CGRect(x: rect.minX + start, y: snap(rect.midY) - width / 2, width: dash, height: width))
            } else {
                context.fill(CGRect(x: snap(rect.midX) - width / 2, y: rect.minY + start, width: width, height: dash))
            }
        }
    }

    private static func drawArc(_ value: UInt32, in rect: CGRect, context: CGContext, width: CGFloat) {
        let center = CGPoint(x: snap(rect.midX), y: snap(rect.midY))
        let radius = min(rect.width, rect.height) / 2
        let start: CGPoint
        let end: CGPoint
        switch value {
        case 0x256D: // down and right
            start = CGPoint(x: center.x, y: rect.minY)
            end = CGPoint(x: rect.maxX, y: center.y)
        case 0x256E: // down and left
            start = CGPoint(x: center.x, y: rect.minY)
            end = CGPoint(x: rect.minX, y: center.y)
        case 0x256F: // up and left
            start = CGPoint(x: center.x, y: rect.maxY)
            end = CGPoint(x: rect.minX, y: center.y)
        default: // up and right
            start = CGPoint(x: center.x, y: rect.maxY)
            end = CGPoint(x: rect.maxX, y: center.y)
        }
        let path = CGMutablePath()
        path.move(to: start)
        path.addArc(tangent1End: center, tangent2End: end, radius: radius)
        path.addLine(to: end)
        context.addPath(path)
        context.setLineWidth(width)
        context.setLineCap(.butt)
        context.replacePathWithStrokedPath()
        context.fillPath()
    }

    private static func drawDiagonal(_ value: UInt32, in rect: CGRect, context: CGContext, width: CGFloat) {
        let path = CGMutablePath()
        if value != 0x2572 {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
        if value != 0x2571 {
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        context.addPath(path)
        context.setLineWidth(width)
        context.replacePathWithStrokedPath()
        context.fillPath()
    }

    // MARK: - Blocks

    private static func drawBlock(_ value: UInt32, in rect: CGRect, context: CGContext) {
        let x = rect.minX
        let y = rect.minY
        let width = rect.width
        let height = rect.height
        let midX = snap(rect.midX)
        let midY = snap(rect.midY)
        func fill(_ part: CGRect) { context.fill(part) }
        func lower(_ eighths: CGFloat) { fill(CGRect(x: x, y: y, width: width, height: height * eighths / 8)) }
        func left(_ eighths: CGFloat) { fill(CGRect(x: x, y: y, width: width * eighths / 8, height: height)) }
        let upperLeft = CGRect(x: x, y: midY, width: midX - x, height: rect.maxY - midY)
        let upperRight = CGRect(x: midX, y: midY, width: rect.maxX - midX, height: rect.maxY - midY)
        let lowerLeft = CGRect(x: x, y: y, width: midX - x, height: midY - y)
        let lowerRight = CGRect(x: midX, y: y, width: rect.maxX - midX, height: midY - y)

        switch value {
        case 0x2580: fill(CGRect(x: x, y: midY, width: width, height: rect.maxY - midY))
        case 0x2581...0x2588: lower(CGFloat(value - 0x2580))
        case 0x2589...0x258F: left(CGFloat(0x2590 - value))
        case 0x2590: fill(CGRect(x: midX, y: y, width: rect.maxX - midX, height: height))
        case 0x2591...0x2593:
            context.setAlpha(CGFloat(value - 0x2590) * 0.25)
            fill(rect)
        case 0x2594: fill(CGRect(x: x, y: rect.maxY - height / 8, width: width, height: height / 8))
        case 0x2595: fill(CGRect(x: rect.maxX - width / 8, y: y, width: width / 8, height: height))
        case 0x2596: fill(lowerLeft)
        case 0x2597: fill(lowerRight)
        case 0x2598: fill(upperLeft)
        case 0x2599: [upperLeft, lowerLeft, lowerRight].forEach(fill)
        case 0x259A: [upperLeft, lowerRight].forEach(fill)
        case 0x259B: [upperLeft, upperRight, lowerLeft].forEach(fill)
        case 0x259C: [upperLeft, upperRight, lowerRight].forEach(fill)
        case 0x259D: fill(upperRight)
        case 0x259E: [upperRight, lowerLeft].forEach(fill)
        case 0x259F: [upperRight, lowerLeft, lowerRight].forEach(fill)
        default: break
        }
    }
}
