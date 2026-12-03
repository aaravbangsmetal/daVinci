import CoreGraphics
import Foundation

public struct ProceduralPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ProceduralRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Geometry in cell-local device pixels with the origin at the cell's top-left
/// corner. The draw layer inserts the cell and flips into CoreText's y-up
/// space, so goldens stay independent of window placement.
public enum ShapePrimitive: Equatable, Sendable {
    case fillRect(ProceduralRect, opacity: Double)
    case fillPolygon([ProceduralPoint])
    case fillCircle(center: ProceduralPoint, radius: Double)
    case strokePolyline([ProceduralPoint], width: Double)

    public var goldenDescription: String {
        switch self {
        case let .fillRect(rect, opacity):
            return "rect(\(number(rect.x)),\(number(rect.y)),\(number(rect.width)),\(number(rect.height)),\(number(opacity)))"
        case let .fillPolygon(points):
            return "poly(\(points.map { "\(number($0.x)) \(number($0.y))" }.joined(separator: "; ")))"
        case let .fillCircle(center, radius):
            return "circle(\(number(center.x)),\(number(center.y)),\(number(radius)))"
        case let .strokePolyline(points, width):
            return "stroke(\(number(width)); \(points.map { "\(number($0.x)) \(number($0.y))" }.joined(separator: "; ")))"
        }
    }

    private func number(_ value: Double) -> String {
        let normalized = abs(value) < 0.0005 ? 0 : value
        return String(format: "%.3f", normalized)
    }
}

public enum ProceduralGeometry {
    public static func primitives(
        for glyph: ProceduralGlyph,
        metrics: FontMetrics
    ) -> [ShapePrimitive] {
        let width = Double(metrics.cellWidth)
        let height = Double(metrics.cellHeight)
        switch glyph {
        case let .box(box):
            return boxPrimitives(box, width: width, height: height, scale: metrics.scale)
        case let .block(value):
            return blockPrimitives(value, width: width, height: height)
        case let .braille(value):
            return braillePrimitives(value, width: width, height: height)
        case let .powerline(value):
            return powerlinePrimitives(value, width: width, height: height, scale: metrics.scale)
        }
    }

    // MARK: - Box drawing

    private static func boxPrimitives(
        _ box: BoxGlyph,
        width: Double,
        height: Double,
        scale: CGFloat
    ) -> [ShapePrimitive] {
        let unit = Double(max(1, Int(scale.rounded(.down))))
        let light = unit
        let heavy = unit * 2
        let doubleWidth = unit
        let doubleGap = unit * 2
        let cx = width / 2
        let cy = height / 2
        var out: [ShapePrimitive] = []

        func lineWidth(_ style: BoxLineStyle) -> Double {
            switch style {
            case .light: return light
            case .heavy: return heavy
            case .double: return doubleWidth
            }
        }

        func addSegment(
            from start: ProceduralPoint,
            to end: ProceduralPoint,
            style: BoxLineStyle
        ) {
            if style == .double {
                for sign in [-1.0, 1.0] {
                    let offset = sign * doubleGap
                    let a = ProceduralPoint(x: start.x + offset, y: start.y + offset)
                    let b = ProceduralPoint(x: end.x + offset, y: end.y + offset)
                    out.append(.strokePolyline([a, b], width: doubleWidth))
                }
                return
            }
            if let dash = box.dash, dash > 0 {
                out.append(
                    contentsOf: dashes(
                        from: start,
                        to: end,
                        count: dash,
                        width: lineWidth(style)
                    )
                )
            } else {
                out.append(.strokePolyline([start, end], width: lineWidth(style)))
            }
        }

        if let north = box.north {
            addSegment(
                from: ProceduralPoint(x: cx, y: cy),
                to: ProceduralPoint(x: cx, y: 0),
                style: north
            )
        }
        if let south = box.south {
            addSegment(
                from: ProceduralPoint(x: cx, y: cy),
                to: ProceduralPoint(x: cx, y: height),
                style: south
            )
        }
        if let east = box.east {
            addSegment(
                from: ProceduralPoint(x: cx, y: cy),
                to: ProceduralPoint(x: width, y: cy),
                style: east
            )
        }
        if let west = box.west {
            addSegment(
                from: ProceduralPoint(x: cx, y: cy),
                to: ProceduralPoint(x: 0, y: cy),
                style: west
            )
        }

        if let arc = box.arc {
            let points = arcPoints(corner: arc.corner, width: width, height: height)
            out.append(.strokePolyline(points, width: lineWidth(arc.style)))
        }

        for diagonal in box.diagonals {
            switch diagonal {
            case .upperRightToLowerLeft:
                out.append(
                    .strokePolyline(
                        [ProceduralPoint(x: width, y: 0), ProceduralPoint(x: 0, y: height)],
                        width: light
                    )
                )
            case .upperLeftToLowerRight:
                out.append(
                    .strokePolyline(
                        [ProceduralPoint(x: 0, y: 0), ProceduralPoint(x: width, y: height)],
                        width: light
                    )
                )
            }
        }

        return out
    }

    private static func dashes(
        from start: ProceduralPoint,
        to end: ProceduralPoint,
        count: Int,
        width: Double
    ) -> [ShapePrimitive] {
        guard count > 0 else { return [] }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let dashFraction = 0.62
        var out: [ShapePrimitive] = []
        for index in 0..<count {
            let t0 = Double(index) / Double(count)
            let t1 = (Double(index) + dashFraction) / Double(count)
            let a = ProceduralPoint(x: start.x + dx * t0, y: start.y + dy * t0)
            let b = ProceduralPoint(x: start.x + dx * t1, y: start.y + dy * t1)
            out.append(.strokePolyline([a, b], width: width))
        }
        return out
    }

    private static func arcPoints(
        corner: BoxArc.Corner,
        width: Double,
        height: Double
    ) -> [ProceduralPoint] {
        let rx = width / 2
        let ry = height / 2
        let steps = 16
        var points: [ProceduralPoint] = []
        for step in 0...steps {
            let angle = Double(step) / Double(steps) * (.pi / 2)
            let sine = sin(angle)
            let cosine = cos(angle)
            let point: ProceduralPoint
            switch corner {
            case .topLeft:
                point = ProceduralPoint(x: width - rx * sine, y: height - ry * cosine)
            case .topRight:
                point = ProceduralPoint(x: rx * sine, y: height - ry * cosine)
            case .bottomLeft:
                point = ProceduralPoint(x: width - rx * sine, y: ry * cosine)
            case .bottomRight:
                point = ProceduralPoint(x: rx * sine, y: ry * cosine)
            }
            points.append(point)
        }
        return points
    }

    // MARK: - Blocks

    private static func blockPrimitives(
        _ value: UInt32,
        width: Double,
        height: Double
    ) -> [ShapePrimitive] {
        func rect(
            _ x: Double,
            _ y: Double,
            _ w: Double,
            _ h: Double,
            opacity: Double = 1
        ) -> ShapePrimitive {
            .fillRect(ProceduralRect(x: x, y: y, width: w, height: h), opacity: opacity)
        }

        let cx = width / 2
        let cy = height / 2
        let eighthWidth = width / 8
        let eighthHeight = height / 8

        switch value {
        case 0x2580: return [rect(0, 0, width, cy)]
        case 0x2581: return [rect(0, height - eighthHeight, width, eighthHeight)]
        case 0x2582: return [rect(0, height - 2 * eighthHeight, width, 2 * eighthHeight)]
        case 0x2583: return [rect(0, height - 3 * eighthHeight, width, 3 * eighthHeight)]
        case 0x2584: return [rect(0, cy, width, cy)]
        case 0x2585: return [rect(0, height - 5 * eighthHeight, width, 5 * eighthHeight)]
        case 0x2586: return [rect(0, height - 6 * eighthHeight, width, 6 * eighthHeight)]
        case 0x2587: return [rect(0, height - 7 * eighthHeight, width, 7 * eighthHeight)]
        case 0x2588: return [rect(0, 0, width, height)]
        case 0x2589: return [rect(0, 0, 7 * eighthWidth, height)]
        case 0x258A: return [rect(0, 0, 6 * eighthWidth, height)]
        case 0x258B: return [rect(0, 0, 5 * eighthWidth, height)]
        case 0x258C: return [rect(0, 0, cx, height)]
        case 0x258D: return [rect(0, 0, 3 * eighthWidth, height)]
        case 0x258E: return [rect(0, 0, 2 * eighthWidth, height)]
        case 0x258F: return [rect(0, 0, eighthWidth, height)]
        case 0x2590: return [rect(cx, 0, cx, height)]
        case 0x2591: return [rect(0, 0, width, height, opacity: 0.25)]
        case 0x2592: return [rect(0, 0, width, height, opacity: 0.5)]
        case 0x2593: return [rect(0, 0, width, height, opacity: 0.75)]
        case 0x2594: return [rect(0, 0, width, eighthHeight)]
        case 0x2595: return [rect(width - eighthWidth, 0, eighthWidth, height)]
        case 0x2596: return [rect(0, cy, cx, cy)]
        case 0x2597: return [rect(cx, cy, cx, cy)]
        case 0x2598: return [rect(0, 0, cx, cy)]
        case 0x2599: return [rect(0, 0, cx, height), rect(cx, cy, cx, cy)]
        case 0x259A: return [rect(0, 0, cx, cy), rect(cx, cy, cx, cy)]
        case 0x259B: return [rect(0, 0, width, cy), rect(0, cy, cx, cy)]
        case 0x259C: return [rect(0, 0, width, cy), rect(cx, cy, cx, cy)]
        case 0x259D: return [rect(cx, 0, cx, cy)]
        case 0x259E: return [rect(cx, 0, cx, cy), rect(0, cy, cx, cy)]
        case 0x259F: return [rect(cx, 0, cx, height), rect(0, cy, cx, cy)]
        default:
            return []
        }
    }

    // MARK: - Braille

    private static func braillePrimitives(
        _ value: UInt32,
        width: Double,
        height: Double
    ) -> [ShapePrimitive] {
        let bits = value & 0xFF
        guard bits != 0 else { return [] }
        let columns = [0.30, 0.70]
        let rows = [0.155, 0.385, 0.615, 0.845]
        let radius = min(width * 0.13, height * 0.085)
        var out: [ShapePrimitive] = []
        for dot in 0..<8 {
            guard bits & (1 << UInt32(dot)) != 0 else { continue }
            let column: Int
            let row: Int
            switch dot {
            case 0: column = 0; row = 0
            case 1: column = 0; row = 1
            case 2: column = 0; row = 2
            case 3: column = 1; row = 0
            case 4: column = 1; row = 1
            case 5: column = 1; row = 2
            case 6: column = 0; row = 3
            default: column = 1; row = 3
            }
            out.append(
                .fillCircle(
                    center: ProceduralPoint(x: width * columns[column], y: height * rows[row]),
                    radius: radius
                )
            )
        }
        return out
    }

    // MARK: - Powerline

    private static func powerlinePrimitives(
        _ value: UInt32,
        width: Double,
        height: Double,
        scale: CGFloat
    ) -> [ShapePrimitive] {
        let unit = Double(max(1, Int(scale.rounded(.down))))
        let cx = width / 2
        let cy = height / 2

        func solid(_ points: [ProceduralPoint]) -> ShapePrimitive {
            .fillPolygon(points)
        }

        switch value {
        case 0xE0B0:
            return [solid([
                ProceduralPoint(x: 0, y: 0),
                ProceduralPoint(x: width, y: cy),
                ProceduralPoint(x: 0, y: height),
            ])]
        case 0xE0B1:
            return [.strokePolyline([
                ProceduralPoint(x: 0, y: 0),
                ProceduralPoint(x: width, y: cy),
                ProceduralPoint(x: 0, y: height),
                ProceduralPoint(x: 0, y: 0),
            ], width: unit)]
        case 0xE0B2:
            return [solid([
                ProceduralPoint(x: width, y: 0),
                ProceduralPoint(x: 0, y: cy),
                ProceduralPoint(x: width, y: height),
            ])]
        case 0xE0B3:
            return [.strokePolyline([
                ProceduralPoint(x: width, y: 0),
                ProceduralPoint(x: 0, y: cy),
                ProceduralPoint(x: width, y: height),
                ProceduralPoint(x: width, y: 0),
            ], width: unit)]
        case 0xE0B4:
            return [solid(
                [ProceduralPoint(x: 0, y: 0)]
                    + halfCircle(centerX: cx, y: cy, radiusX: cx, radiusY: cy, right: true)
                    + [ProceduralPoint(x: 0, y: height)]
            )]
        case 0xE0B5:
            return [.strokePolyline(
                halfCircle(centerX: cx, y: cy, radiusX: cx, radiusY: cy, right: true),
                width: unit
            )]
        case 0xE0B6:
            return [solid(
                [ProceduralPoint(x: width, y: 0)]
                    + halfCircle(centerX: cx, y: cy, radiusX: cx, radiusY: cy, right: false)
                    + [ProceduralPoint(x: width, y: height)]
            )]
        case 0xE0B7:
            return [.strokePolyline(
                halfCircle(centerX: cx, y: cy, radiusX: cx, radiusY: cy, right: false),
                width: unit
            )]
        case 0xE0B8:
            return [solid([
                ProceduralPoint(x: 0, y: height),
                ProceduralPoint(x: width, y: height),
                ProceduralPoint(x: 0, y: 0),
            ])]
        case 0xE0B9:
            return [solid([
                ProceduralPoint(x: width, y: height),
                ProceduralPoint(x: 0, y: height),
                ProceduralPoint(x: width, y: 0),
            ])]
        case 0xE0BA:
            return [solid([
                ProceduralPoint(x: 0, y: 0),
                ProceduralPoint(x: width, y: 0),
                ProceduralPoint(x: 0, y: height),
            ])]
        case 0xE0BB:
            return [solid([
                ProceduralPoint(x: width, y: 0),
                ProceduralPoint(x: 0, y: 0),
                ProceduralPoint(x: width, y: height),
            ])]
        default:
            return []
        }
    }

    private static func halfCircle(
        centerX: Double,
        y: Double,
        radiusX: Double,
        radiusY: Double,
        right: Bool
    ) -> [ProceduralPoint] {
        let steps = 16
        var points: [ProceduralPoint] = []
        for step in 0...steps {
            let angle = -Double.pi / 2 + Double(step) / Double(steps) * .pi
            let offset = radiusX * cos(angle)
            let x = right ? centerX + offset : centerX - offset
            let point = ProceduralPoint(x: x, y: y + radiusY * sin(angle))
            points.append(point)
        }
        return points
    }
}
