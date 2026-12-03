import CoreGraphics

public enum ProceduralDrawing {
    public static func draw(
        _ glyph: ProceduralGlyph,
        in context: CGContext,
        cell: CGRect,
        color: CGColor,
        metrics: FontMetrics
    ) {
        draw(
            ProceduralGeometry.primitives(for: glyph, metrics: metrics),
            in: context,
            cell: cell,
            color: color,
            scale: metrics.scale
        )
    }

    public static func draw(
        _ primitives: [ShapePrimitive],
        in context: CGContext,
        cell: CGRect,
        color: CGColor,
        scale: CGFloat
    ) {
        guard !primitives.isEmpty, scale > 0 else { return }
        let unit = 1 / scale

        func point(_ value: ProceduralPoint) -> CGPoint {
            CGPoint(
                x: cell.minX + value.x * unit,
                y: cell.maxY - value.y * unit
            )
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: cell)
        context.setLineJoin(.miter)
        context.setLineCap(.butt)

        for primitive in primitives {
            switch primitive {
            case let .fillRect(rect, opacity):
                let mapped = CGRect(
                    x: cell.minX + rect.x * unit,
                    y: cell.maxY - (rect.y + rect.height) * unit,
                    width: rect.width * unit,
                    height: rect.height * unit
                )
                context.setFillColor(color.copy(alpha: opacity) ?? color)
                context.fill(mapped)
            case let .fillPolygon(points):
                guard let first = points.first else { continue }
                let path = CGMutablePath()
                path.move(to: point(first))
                for value in points.dropFirst() {
                    path.addLine(to: point(value))
                }
                path.closeSubpath()
                context.setFillColor(color)
                context.addPath(path)
                context.fillPath()
            case let .fillCircle(center, radius):
                let radiusPoints = radius * unit
                let mapped = CGRect(
                    x: cell.minX + center.x * unit - radiusPoints,
                    y: cell.maxY - center.y * unit - radiusPoints,
                    width: radiusPoints * 2,
                    height: radiusPoints * 2
                )
                context.setFillColor(color)
                context.fillEllipse(in: mapped)
            case let .strokePolyline(points, width):
                guard points.count > 1 else { continue }
                let path = CGMutablePath()
                path.move(to: point(points[0]))
                for value in points.dropFirst() {
                    path.addLine(to: point(value))
                }
                context.setStrokeColor(color)
                context.setLineWidth(max(1 / scale, width * unit))
                context.addPath(path)
                context.strokePath()
            }
        }
    }
}
