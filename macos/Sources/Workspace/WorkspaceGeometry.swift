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

/// The readable minimum a pane's layout slot keeps. Width and height are
/// separate because a pane is clamped against the axis its divider moves on.
/// Zero leaves the model's ratio range unchanged.
public struct WorkspacePaneMinimum: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public static let none = WorkspacePaneMinimum(width: 0, height: 0)

    func along(_ axis: WorkspaceAxis) -> Int {
        axis == .horizontal ? width : height
    }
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

/// P4.2 geometry normalized to `0...1`. Bounds are exact shares of the whole
/// viewport; converting to pixels uses one truncating step, so adjacent panes
/// always meet on the same pixel. Double carries enough precision for the
/// viewport's 32-bit range and the model's split-depth limit.
public enum WorkspaceGeometry {
    public static func panes(
        of layout: SplitLayout,
        in viewport: WorkspaceViewport,
        minimum: WorkspacePaneMinimum = .none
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
        writePanes(layout.root, .full, viewport, minimum, into: &result)
        return result
    }

    public static func pane(
        _ pane: WorkspaceID,
        of layout: SplitLayout,
        in viewport: WorkspaceViewport,
        minimum: WorkspacePaneMinimum = .none
    ) -> WorkspaceRect? {
        panes(of: layout, in: viewport, minimum: minimum).first { $0.pane == pane }?.rect
    }

    public static func dividers(
        of layout: SplitLayout,
        in viewport: WorkspaceViewport,
        minimum: WorkspacePaneMinimum = .none
    ) -> [WorkspaceDividerPlacement] {
        guard !layout.zoomed else { return [] }
        var result: [WorkspaceDividerPlacement] = []
        writeDividers(layout.root, .full, viewport, minimum, into: &result)
        return result
    }

    /// The ratio each split is drawn at for `viewport`. The model keeps the
    /// values the user chose; this only clamps them against the readable
    /// minimum, so a window resize never draws or reports a pane below it.
    /// Each split is clamped against its own region and its own ratio.
    public static func clampedRatios(
        of layout: SplitLayout,
        in viewport: WorkspaceViewport,
        minimum: WorkspacePaneMinimum
    ) -> [WorkspaceID: Double] {
        var result: [WorkspaceID: Double] = [:]
        collectRatios(layout.root, .full, viewport, minimum, into: &result)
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

    private struct Bounds {
        var x0: Double
        var x1: Double
        var y0: Double
        var y1: Double

        static let full = Bounds(x0: 0, x1: 1, y0: 0, y1: 1)

        func children(_ split: WorkspaceSplit) -> (Bounds, Bounds) {
            children(split, ratio: WorkspaceGeometry.modelRatio(split))
        }

        func children(_ split: WorkspaceSplit, ratio: Double) -> (Bounds, Bounds) {
            let ratio = min(
                max(ratio, WorkspaceLimits.minRatio),
                WorkspaceLimits.maxRatio
            )
            switch split.axis {
            case .horizontal:
                let x = x0 + (x1 - x0) * ratio
                return (
                    Bounds(x0: x0, x1: x, y0: y0, y1: y1),
                    Bounds(x0: x, x1: x1, y0: y0, y1: y1)
                )
            case .vertical:
                let y = y0 + (y1 - y0) * ratio
                return (
                    Bounds(x0: x0, x1: x1, y0: y0, y1: y),
                    Bounds(x0: x0, x1: x1, y0: y, y1: y1)
                )
            }
        }
    }

    private static func modelRatio(_ split: WorkspaceSplit) -> Double {
        min(max(split.ratio, WorkspaceLimits.minRatio), WorkspaceLimits.maxRatio)
    }

    /// The model ratio, clamped so both children keep the pane minimum on
    /// this split's axis. A split too small for two minimums keeps the model
    /// range so its divider still moves.
    private static func effectiveRatio(
        _ split: WorkspaceSplit,
        _ bounds: Bounds,
        _ viewport: WorkspaceViewport,
        _ minimum: WorkspacePaneMinimum
    ) -> Double {
        let ratio = modelRatio(split)
        let minimumPoints = minimum.along(split.axis)
        guard minimumPoints > 0 else { return ratio }
        let extent: Double
        switch split.axis {
        case .horizontal:
            extent = (bounds.x1 - bounds.x0) * Double(viewport.width)
        case .vertical:
            extent = (bounds.y1 - bounds.y0) * Double(viewport.height)
        }
        guard extent > 0 else { return ratio }
        // One point of slack absorbs the truncating pixel step, so the
        // placed rectangle still meets the minimum exactly.
        let minimumShare = Double(minimumPoints + 1) / extent
        let lower = max(WorkspaceLimits.minRatio, minimumShare)
        let upper = min(WorkspaceLimits.maxRatio, 1 - minimumShare)
        guard lower <= upper else { return ratio }
        return min(max(ratio, lower), upper)
    }

    private static func pixel(_ coordinate: Double, extent: Int) -> Int {
        guard extent > 0 else { return 0 }
        if coordinate <= 0 { return 0 }
        if coordinate >= 1 { return extent }
        return Int((coordinate * Double(extent)).rounded(.down))
    }

    private static func rect(_ bounds: Bounds, _ viewport: WorkspaceViewport) -> WorkspaceRect {
        let x = pixel(bounds.x0, extent: viewport.width)
        let y = pixel(bounds.y0, extent: viewport.height)
        return WorkspaceRect(
            x: x,
            y: y,
            width: pixel(bounds.x1, extent: viewport.width) - x,
            height: pixel(bounds.y1, extent: viewport.height) - y
        )
    }

    private static func writePanes(
        _ node: WorkspaceNode,
        _ bounds: Bounds,
        _ viewport: WorkspaceViewport,
        _ minimum: WorkspacePaneMinimum,
        into result: inout [WorkspacePanePlacement]
    ) {
        switch node {
        case .pane(let pane):
            result.append(WorkspacePanePlacement(pane: pane.id, rect: rect(bounds, viewport)))
        case .split(let split):
            let ratio = effectiveRatio(split, bounds, viewport, minimum)
            let children = bounds.children(split, ratio: ratio)
            writePanes(split.first, children.0, viewport, minimum, into: &result)
            writePanes(split.second, children.1, viewport, minimum, into: &result)
        }
    }

    private static func collectRatios(
        _ node: WorkspaceNode,
        _ bounds: Bounds,
        _ viewport: WorkspaceViewport,
        _ minimum: WorkspacePaneMinimum,
        into result: inout [WorkspaceID: Double]
    ) {
        guard case .split(let split) = node else { return }
        let ratio = effectiveRatio(split, bounds, viewport, minimum)
        result[split.id] = ratio
        let children = bounds.children(split, ratio: ratio)
        collectRatios(split.first, children.0, viewport, minimum, into: &result)
        collectRatios(split.second, children.1, viewport, minimum, into: &result)
    }

    private static func writeDividers(
        _ node: WorkspaceNode,
        _ bounds: Bounds,
        _ viewport: WorkspaceViewport,
        _ minimum: WorkspacePaneMinimum,
        into result: inout [WorkspaceDividerPlacement]
    ) {
        guard case .split(let split) = node else { return }
        let ratio = effectiveRatio(split, bounds, viewport, minimum)
        let children = bounds.children(split, ratio: ratio)
        let splitRect = rect(bounds, viewport)

        switch split.axis {
        case .horizontal:
            let lineX = pixel(children.0.x1, extent: viewport.width)
            let y = pixel(bounds.y0, extent: viewport.height)
            let height = pixel(bounds.y1, extent: viewport.height) - y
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
            let lineY = pixel(children.0.y1, extent: viewport.height)
            let x = pixel(bounds.x0, extent: viewport.width)
            let width = pixel(bounds.x1, extent: viewport.width) - x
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

        writeDividers(split.first, children.0, viewport, minimum, into: &result)
        writeDividers(split.second, children.1, viewport, minimum, into: &result)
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
        var overlap: Double
        var distance: Double
    }

    private struct NeighborSearch {
        let direction: WorkspaceDirection
        var edge: Double
        var sourceAcrossStart: Double
        var sourceAcrossEnd: Double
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
                let distance = abs(center - sourceCenter)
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
