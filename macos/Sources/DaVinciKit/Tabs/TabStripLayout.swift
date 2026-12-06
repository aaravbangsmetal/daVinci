import Foundation

/// A flat value the strip can draw. It contains no live model reference, so
/// the view never reads a pane while drawing.
public struct TabStripItem: Equatable, Sendable {
    public let id: TabID
    public let title: String
    public let hasUnseenOutput: Bool
    public let hasBell: Bool

    public init(
        id: TabID,
        title: String,
        hasUnseenOutput: Bool = false,
        hasBell: Bool = false
    ) {
        self.id = id
        self.title = title
        self.hasUnseenOutput = hasUnseenOutput
        self.hasBell = hasBell
    }
}

/// Fixed measurements shared by the layout and the view.
public enum TabStripMetrics {
    /// Matches the unified title bar, so the strip is the title bar and the
    /// traffic lights sit centred beside the first tab.
    public static let height: CGFloat = 52
    public static let verticalInset: CGFloat = 10
    public static let minTabWidth: CGFloat = 112
    public static let maxTabWidth: CGFloat = 240
    public static let leadingInset: CGFloat = 6
    public static let trailingInset: CGFloat = 8
    public static let spacing: CGFloat = 6
    public static let closeSize: CGFloat = 20
    public static let closeInset: CGFloat = 6
    /// The badge's inset from the capsule edge; equal on top, left and bottom.
    public static let horizontalPadding: CGFloat = 5
    /// The circular icon badge at the leading edge of every tab.
    public static let badgeSize: CGFloat = 22
    public static let badgeSpacing: CGFloat = 9
    public static let approximateCharacterWidth: CGFloat = 7.5
    public static let newTabControlWidth: CGFloat = 40
}

/// Deterministic tab-strip geometry.
///
/// With few tabs each tab takes its natural width. As the window narrows the
/// tabs compress evenly to the minimum, then the strip scrolls. The layout is
/// pure so the 100-tab case can be tested without a window.
public struct TabStripLayout: Equatable {
    public struct Slot: Equatable {
        public let index: Int
        public let frame: CGRect
        public let closeFrame: CGRect
    }

    public let slots: [Slot]
    public let contentWidth: CGFloat
    public let offset: CGFloat
    public let viewportWidth: CGFloat
    public let reservedTrailing: CGFloat
    /// Space kept clear at the leading edge for the window's traffic lights.
    public let reservedLeading: CGFloat

    public init(
        items: [TabStripItem],
        width: CGFloat,
        offset: CGFloat = 0,
        reservedTrailing: CGFloat = 0,
        reservedLeading: CGFloat = 0
    ) {
        let viewport = max(0, width)
        let available = max(
            0,
            viewport - reservedLeading - TabStripMetrics.leadingInset
                - TabStripMetrics.trailingInset - reservedTrailing
        )
        let widths = TabStripLayout.widths(items: items, available: available)
        let content = reservedLeading + TabStripMetrics.leadingInset
            + widths.reduce(0, +)
            + TabStripMetrics.spacing * CGFloat(max(0, widths.count - 1))
            + TabStripMetrics.trailingInset
        let maximumOffset = max(0, content - max(0, viewport - reservedTrailing))
        let clamped = min(max(0, offset), maximumOffset)

        var slots: [Slot] = []
        var x = reservedLeading + TabStripMetrics.leadingInset - clamped
        let tabHeight = TabStripMetrics.height - 2 * TabStripMetrics.verticalInset
        for index in items.indices {
            let tabWidth = widths[index]
            let frame = CGRect(
                x: x,
                y: TabStripMetrics.verticalInset,
                width: tabWidth,
                height: tabHeight
            )
            let closeFrame = CGRect(
                x: frame.maxX - TabStripMetrics.closeSize - TabStripMetrics.closeInset,
                y: frame.midY - TabStripMetrics.closeSize / 2,
                width: TabStripMetrics.closeSize,
                height: TabStripMetrics.closeSize
            )
            slots.append(Slot(index: index, frame: frame, closeFrame: closeFrame))
            x += tabWidth + TabStripMetrics.spacing
        }

        self.slots = slots
        self.contentWidth = content
        self.offset = clamped
        self.viewportWidth = viewport
        self.reservedTrailing = reservedTrailing
        self.reservedLeading = reservedLeading
    }

    static func widths(items: [TabStripItem], available: CGFloat) -> [CGFloat] {
        guard !items.isEmpty else { return [] }
        let natural = items.map { item -> CGFloat in
            let text = max(
                TabStripMetrics.minTabWidth,
                CGFloat(item.title.count) * TabStripMetrics.approximateCharacterWidth
                    + 2 * TabStripMetrics.horizontalPadding
                    + TabStripMetrics.badgeSize + TabStripMetrics.badgeSpacing
                    + TabStripMetrics.closeSize + TabStripMetrics.closeInset
            )
            return min(TabStripMetrics.maxTabWidth, text)
        }
        let gaps = TabStripMetrics.spacing * CGFloat(items.count - 1)
        let total = natural.reduce(0, +) + gaps
        guard total > available else { return natural }

        let contentAvailable = max(0, available - gaps)
        guard contentAvailable / CGFloat(items.count) > TabStripMetrics.minTabWidth else {
            return Array(repeating: TabStripMetrics.minTabWidth, count: items.count)
        }

        // Shrink in proportion to each title, then take back the overflow
        // caused by tabs that hit the minimum width.
        let ratio = contentAvailable / natural.reduce(0, +)
        var widths = natural.map {
            max(TabStripMetrics.minTabWidth, $0 * ratio)
        }
        var excess = widths.reduce(0, +) - contentAvailable
        if excess > 0 {
            let order = items.indices.sorted {
                widths[$0] - TabStripMetrics.minTabWidth
                    > widths[$1] - TabStripMetrics.minTabWidth
            }
            for index in order where excess > 0 {
                let slack = widths[index] - TabStripMetrics.minTabWidth
                let take = min(slack, excess)
                widths[index] -= take
                excess -= take
            }
        }
        return widths
    }

    public func frame(at index: Int) -> CGRect? {
        slots.first { $0.index == index }?.frame
    }

    public func closeFrame(at index: Int) -> CGRect? {
        slots.first { $0.index == index }?.closeFrame
    }

    public func index(at point: CGPoint) -> Int? {
        slots.first { $0.frame.contains(point) }?.index
    }

    public func closeIndex(at point: CGPoint) -> Int? {
        slots.first { $0.closeFrame.contains(point) }?.index
    }

    /// The insertion position nearest `x`, in final-index terms. Used while
    /// dragging a tab so the commit index matches the visible gap.
    public func insertionIndex(atX x: CGFloat, movingFrom source: Int) -> Int {
        guard !slots.isEmpty else { return 0 }
        var insertion = slots.count
        for slot in slots where x < slot.frame.midX {
            insertion = slot.index
            break
        }
        if insertion > source {
            insertion -= 1
        }
        return min(max(0, insertion), max(0, slots.count - 1))
    }

    /// An offset that makes `index` fully visible without moving when it
    /// already is. The view calls this after every keyboard selection so any
    /// of 100 tabs can be reached without a pointer.
    public static func visibilityOffset(
        for index: Int,
        items: [TabStripItem],
        width: CGFloat,
        currentOffset: CGFloat,
        reservedTrailing: CGFloat = 0,
        reservedLeading: CGFloat = 0
    ) -> CGFloat {
        let unshifted = TabStripLayout(
            items: items,
            width: width,
            offset: 0,
            reservedTrailing: reservedTrailing,
            reservedLeading: reservedLeading
        )
        guard let frame = unshifted.frame(at: index) else { return 0 }
        let rightEdge = max(0, width - reservedTrailing)

        var offset = max(0, currentOffset)
        let leading = reservedLeading + TabStripMetrics.leadingInset
        let leftVisible = offset + leading
        if frame.minX < leftVisible {
            offset = max(0, frame.minX - leading)
        }
        let rightVisible = offset + rightEdge - TabStripMetrics.trailingInset
        if frame.maxX > rightVisible {
            offset = frame.maxX - rightEdge + TabStripMetrics.trailingInset
        }
        let maximum = max(0, unshifted.contentWidth - rightEdge)
        return min(max(0, offset), maximum)
    }
}
