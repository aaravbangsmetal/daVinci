import Foundation

/// Cell size for one pane. A pane with unknown metrics is not resized.
/// The cells are the renderer's device-pixel-snapped advance and line height,
/// so `floor(width * scale / cellWidth)` is exactly the columns that fit.
public struct WorkspaceCellMetrics: Equatable, Sendable {
    public var cellWidth: Int
    public var cellHeight: Int
    /// Backing pixels per point at the time the cells were measured.
    public var scale: CGFloat

    public init(cellWidth: Int, cellHeight: Int, scale: CGFloat = 1) {
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
        self.scale = scale
    }

    public static let standard = WorkspaceCellMetrics(cellWidth: 8, cellHeight: 16)
}

/// The grid a pane's program should see for a pixel rectangle.
public struct WorkspacePaneSize: Equatable, Sendable {
    public let pane: WorkspaceID
    public let rect: WorkspaceRect
    public let cols: Int
    public let rows: Int
    public let cellWidth: Int
    public let cellHeight: Int

    public init(
        pane: WorkspaceID,
        rect: WorkspaceRect,
        metrics: WorkspaceCellMetrics
    ) {
        self.pane = pane
        self.rect = rect
        self.cellWidth = metrics.cellWidth
        self.cellHeight = metrics.cellHeight
        let scale = Double(max(1, metrics.scale))
        let columns = Int((Double(rect.width) * scale / Double(max(metrics.cellWidth, 1))).rounded(.down))
        let rows = Int((Double(rect.height) * scale / Double(max(metrics.cellHeight, 1))).rounded(.down))
        self.cols = min(
            max(columns, WorkspaceLimits.minColumns),
            WorkspaceLimits.maxColumns
        )
        self.rows = min(
            max(rows, WorkspaceLimits.minRows),
            WorkspaceLimits.maxRows
        )
    }
}

/// Coalesces live view sizes to at most one per pane per interval, with a
/// guaranteed final send. It also drops sizes that did not change, so dragging
/// one divider never produces resize traffic for panes in the other branch.
@MainActor
public final class PaneResizeCoalescer {
    public let interval: TimeInterval
    public var send: ((WorkspacePaneSize) -> Void)?

    public private(set) var lastDrain: TimeInterval = -.infinity
    private var latest: [WorkspaceID: WorkspacePaneSize] = [:]
    private var sent: [WorkspaceID: WorkspacePaneSize] = [:]

    public init(interval: TimeInterval = 0.016, send: ((WorkspacePaneSize) -> Void)? = nil) {
        self.interval = interval
        self.send = send
    }

    public var hasPending: Bool {
        !latest.isEmpty
    }

    public var trackedPanes: [WorkspaceID] {
        Array(sent.keys)
    }

    public func request(_ size: WorkspacePaneSize) {
        latest[size.pane] = size
    }

    /// Sends the newest size for each changed pane when the interval elapsed,
    /// or immediately when forced. Returns the number of programs notified.
    @discardableResult
    public func drain(at time: TimeInterval, force: Bool = false) -> Int {
        guard !latest.isEmpty else { return 0 }
        if !force && time - lastDrain < interval {
            return 0
        }

        var count = 0
        for (pane, size) in latest where sent[pane] != size {
            send?(size)
            sent[pane] = size
            count += 1
        }
        latest.removeAll(keepingCapacity: true)
        lastDrain = time
        return count
    }

    public func forget(_ pane: WorkspaceID) {
        latest[pane] = nil
        sent[pane] = nil
    }

    public func forgetAll() {
        latest.removeAll(keepingCapacity: true)
        sent.removeAll(keepingCapacity: true)
    }
}
