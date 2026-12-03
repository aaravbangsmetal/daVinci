import Foundation

public struct WorkspaceViewport: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = min(max(width, 0), Int(UInt32.max))
        self.height = min(max(height, 0), Int(UInt32.max))
    }
}

/// A rectangle in view coordinates. The workspace view is flipped, so y grows
/// downward and matches the P4.2 layout output directly.
public struct WorkspaceRect: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
}

public struct WorkspacePanePlacement: Equatable, Sendable {
    public let pane: WorkspaceID
    public let rect: WorkspaceRect

    public init(pane: WorkspaceID, rect: WorkspaceRect) {
        self.pane = pane
        self.rect = rect
    }
}

/// Where a split's divider sits. `frame` is the one-pixel line; `splitBounds`
/// is the whole region the split owns, which is what a drag needs to turn a
/// pointer position into a ratio.
public struct WorkspaceDividerPlacement: Equatable, Sendable {
    public let split: WorkspaceID
    public let axis: WorkspaceAxis
    public let frame: WorkspaceRect
    public let splitBounds: WorkspaceRect

    public init(
        split: WorkspaceID,
        axis: WorkspaceAxis,
        frame: WorkspaceRect,
        splitBounds: WorkspaceRect
    ) {
        self.split = split
        self.axis = axis
        self.frame = frame
        self.splitBounds = splitBounds
    }
}

/// P4.2 geometry in 96-bit fixed point. The Zig model uses 144 fractional bits
/// for extreme depths; 96 keeps every ratio in the accepted [0.05, 0.95] range
/// exact to 2^-28 and leaves the product with a 32-bit viewport in 128 bits.
public enum WorkspaceGeometry {
    public static func panes(
        of layout: SplitLayout,
        in viewport: WorkspaceViewport
    ) -> [WorkspacePanePlacement] {
        if layout.zoomed {
            return [
                WorkspacePanePlacement(
                    pane: layout.focus,
                    rect: WorkspaceRect(x: 0, y: 0, width: viewport.width, height: viewport.height)
                )
            ]
        }
        var result: [WorkspacePanePlacement] = []
        result.reserveCapacity(layout.paneCount)
        writePanes(layout.root, .full, viewport, into: &result)
        return result
    }

    public static func pane(
        _ pane: WorkspaceID,
        of layout: SplitLayout,
        in viewport: WorkspaceViewport
    ) -> WorkspaceRect? {
        panes(of: layout, in: viewport).first { $0.pane == pane }?.rect
    }

    public static func dividers(
        of layout: SplitLayout,
        in viewport: WorkspaceViewport
    ) -> [WorkspaceDividerPlacement] {
        guard !layout.zoomed else { return [] }
        var result: [WorkspaceDividerPlacement] = []
        writeDividers(layout.root, .full, viewport, into: &result)
        return result
    }

    public static func neighbor(
        root: WorkspaceNode,
        from pane: WorkspaceID,
        direction: WorkspaceDirection
    ) -> WorkspaceID? {
        guard let source = findBounds(root, .full, pane: pane) else { return nil }
        var search = NeighborSearch(
            direction: direction,
            edge: direction == .left || direction == .up ? source.x0 : source.x1,
            sourceAcrossStart: direction.axis == .horizontal ? source.y0 : source.x0,
            sourceAcrossEnd: direction.axis == .horizontal ? source.y1 : source.x1
        )
        if direction.axis == .vertical {
            search.edge = direction == .up ? source.y0 : source.y1
            search.sourceAcrossStart = source.x0
            search.sourceAcrossEnd = source.x1
        }
        search.visit(root, .full)
        return search.best?.pane
    }

    // MARK: - Fixed-point bounds

    private enum Fixed {
        static let fractionBits = 96
        static let unit: UInt128 = UInt128(1) << 96
        static let ratioBits: UInt = 28

        static func weight(_ ratio: Double) -> UInt128 {
            let clamped = min(max(ratio, WorkspaceLimits.minRatio), WorkspaceLimits.maxRatio)
            let scaled = (clamped * Double(1 << 28)).rounded()
            return UInt128(UInt32(max(0, min(scaled, Double(UInt32.max)))))
        }

        static func pixel(_ coordinate: UInt128, extent: Int) -> Int {
            guard extent > 0 else { return 0 }
            if coordinate >= unit { return extent }
            return Int((coordinate * UInt128(extent)) >> fractionBits)
        }
    }

    private struct Bounds {
        var x0: UInt128
        var x1: UInt128
        var y0: UInt128
        var y1: UInt128

        static let full = Bounds(x0: 0, x1: Fixed.unit, y0: 0, y1: Fixed.unit)

        func children(_ split: WorkspaceSplit) -> (Bounds, Bounds) {
            switch split.axis {
            case .horizontal:
                let x = Self.divide(x0, x1, ratio: split.ratio)
                return (
                    Bounds(x0: x.0, x1: x.1, y0: y0, y1: y1),
                    Bounds(x0: x.1, x1: x1, y0: y0, y1: y1)
                )
            case .vertical:
                let y = Self.divide(y0, y1, ratio: split.ratio)
                return (
                    Bounds(x0: x0, x1: x1, y0: y.0, y1: y.1),
                    Bounds(x0: x0, x1: x1, y0: y.1, y1: y1)
                )
            }
        }

        private static func divide(
            _ start: UInt128,
            _ end: UInt128,
            ratio: Double
        ) -> (UInt128, UInt128) {
            let divider = start + (((end - start) * Fixed.weight(ratio)) >> Fixed.ratioBits)
            return (start, divider)
        }
    }

    private static func rect(_ bounds: Bounds, _ viewport: WorkspaceViewport) -> WorkspaceRect {
        let x = Fixed.pixel(bounds.x0, extent: viewport.width)
        let y = Fixed.pixel(bounds.y0, extent: viewport.height)
        return WorkspaceRect(
            x: x,
            y: y,
            width: Fixed.pixel(bounds.x1, extent: viewport.width) - x,
            height: Fixed.pixel(bounds.y1, extent: viewport.height) - y
        )
    }

    private static func writePanes(
        _ node: WorkspaceNode,
        _ bounds: Bounds,
        _ viewport: WorkspaceViewport,
        into result: inout [WorkspacePanePlacement]
    ) {
        switch node {
        case .pane(let pane):
            result.append(WorkspacePanePlacement(pane: pane.id, rect: rect(bounds, viewport)))
        case .split(let split):
            let children = bounds.children(split)
            writePanes(split.first, children.0, viewport, into: &result)
            writePanes(split.second, children.1, viewport, into: &result)
        }
    }

    private static func writeDividers(
        _ node: WorkspaceNode,
        _ bounds: Bounds,
        _ viewport: WorkspaceViewport,
        into result: inout [WorkspaceDividerPlacement]
    ) {
        guard case .split(let split) = node else { return }
        let children = bounds.children(split)
        let splitRect = rect(bounds, viewport)

        switch split.axis {
        case .horizontal:
            let lineX = Fixed.pixel(children.0.x1, extent: viewport.width)
            let y = Fixed.pixel(bounds.y0, extent: viewport.height)
            let height = Fixed.pixel(bounds.y1, extent: viewport.height) - y
            if lineX > 0, lineX < viewport.width, height > 0 {
                result.append(
                    WorkspaceDividerPlacement(
                        split: split.id,
                        axis: .horizontal,
                        frame: WorkspaceRect(x: lineX, y: y, width: 1, height: height),
                        splitBounds: splitRect
                    )
                )
            }
        case .vertical:
            let lineY = Fixed.pixel(children.0.y1, extent: viewport.height)
            let x = Fixed.pixel(bounds.x0, extent: viewport.width)
            let width = Fixed.pixel(bounds.x1, extent: viewport.width) - x
            if lineY > 0, lineY < viewport.height, width > 0 {
                result.append(
                    WorkspaceDividerPlacement(
                        split: split.id,
                        axis: .vertical,
                        frame: WorkspaceRect(x: x, y: lineY, width: width, height: 1),
                        splitBounds: splitRect
                    )
                )
            }
        }

        writeDividers(split.first, children.0, viewport, into: &result)
        writeDividers(split.second, children.1, viewport, into: &result)
    }

    private static func findBounds(
        _ node: WorkspaceNode,
        _ bounds: Bounds,
        pane: WorkspaceID
    ) -> Bounds? {
        switch node {
        case .pane(let value):
            return value.id == pane ? bounds : nil
        case .split(let split):
            let children = bounds.children(split)
            return findBounds(split.first, children.0, pane: pane)
                ?? findBounds(split.second, children.1, pane: pane)
        }
    }

    private struct Candidate {
        var pane: WorkspaceID
        var overlap: UInt128
        var distance: UInt128
    }

    private struct NeighborSearch {
        let direction: WorkspaceDirection
        var edge: UInt128
        var sourceAcrossStart: UInt128
        var sourceAcrossEnd: UInt128
        var best: Candidate?

        mutating func visit(_ node: WorkspaceNode, _ bounds: Bounds) {
            let horizontal = direction.axis == .horizontal
            let alongStart = horizontal ? bounds.x0 : bounds.y0
            let alongEnd = horizontal ? bounds.x1 : bounds.y1
            let acrossStart = horizontal ? bounds.y0 : bounds.x0
            let acrossEnd = horizontal ? bounds.y1 : bounds.x1

            let start = max(sourceAcrossStart, acrossStart)
            let end = min(sourceAcrossEnd, acrossEnd)
            if start >= end { return }

            let towardStart = direction == .left || direction == .up
            if towardStart {
                if edge <= alongStart || edge > alongEnd { return }
            } else {
                if edge < alongStart || edge >= alongEnd { return }
            }

            switch node {
            case .pane(let pane):
                let adjacentEdge = towardStart ? alongEnd : alongStart
                guard edge == adjacentEdge else { return }
                let overlap = end - start
                let center = acrossStart + acrossEnd
                let sourceCenter = sourceAcrossStart + sourceAcrossEnd
                let distance = max(center, sourceCenter) - min(center, sourceCenter)
                if let best {
                    if overlap < best.overlap || (overlap == best.overlap && distance >= best.distance) {
                        return
                    }
                }
                best = Candidate(pane: pane.id, overlap: overlap, distance: distance)
            case .split(let split):
                let children = bounds.children(split)
                visit(split.first, children.0)
                visit(split.second, children.1)
            }
        }
    }
}
