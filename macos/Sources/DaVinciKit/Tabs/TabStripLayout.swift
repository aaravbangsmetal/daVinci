import Foundation

/// What identifies a tab's program at a glance.
public enum TabMark: Equatable, Sendable {
    /// The terminal glyph, for shells and command-line programs.
    case terminal
    /// A program running from an app bundle shows that bundle's icon.
    case application(bundlePath: String)

    /// The outermost `.app` directory an executable lives in, if any. Pure
    /// path work: nothing is read from disk.
    public static func forExecutable(_ path: String?) -> TabMark {
        guard let path, path.hasPrefix("/") else { return .terminal }
        var bundle: [Substring] = []
        for component in path.split(separator: "/") {
            bundle.append(component)
            if component.count > 4, component.lowercased().hasSuffix(".app") {
                return .application(bundlePath: "/" + bundle.joined(separator: "/"))
            }
        }
        return .terminal
    }
}

/// A flat value the strip can draw. It contains no live model reference, so
/// the view never reads a pane while drawing.
public struct TabStripItem: Equatable, Sendable {
    public let id: TabID
    public let title: String
    public let hasUnseenOutput: Bool
    public let hasBell: Bool
    public let mark: TabMark

    public init(
        id: TabID,
        title: String,
        hasUnseenOutput: Bool = false,
        hasBell: Bool = false,
        mark: TabMark = .terminal
    ) {
        self.id = id
        self.title = title
        self.hasUnseenOutput = hasUnseenOutput
        self.hasBell = hasBell
        self.mark = mark
    }

    public func with(mark: TabMark) -> TabStripItem {
        TabStripItem(
            id: id,
            title: title,
            hasUnseenOutput: hasUnseenOutput,
            hasBell: hasBell,
            mark: mark
        )
    }
}

/// Measurements shared by the layout and the view, all from `DesignTokens`.
/// The toolbar places the strip after the traffic lights, so the strip has
/// no leading reserve of its own.
public enum TabStripMetrics {
    public static let height: CGFloat = DesignTokens.Height.tab
    public static let minTabWidth: CGFloat = DesignTokens.Tab.minWidth
    public static let maxTabWidth: CGFloat = DesignTokens.Tab.maxWidth
    public static let leadingInset: CGFloat = 0
    public static let trailingInset: CGFloat = 0
    /// Adjacent tabs touch; a separator, not a gap, divides them.
    public static let spacing: CGFloat = 0
    public static let closeSize: CGFloat = DesignTokens.Tab.closeHitTarget
    public static let closeInset: CGFloat = DesignTokens.Space.s
    public static let horizontalPadding: CGFloat = DesignTokens.Space.m
    public static let markSize: CGFloat = DesignTokens.Tab.markSize
    public static let markSpacing: CGFloat = DesignTokens.Space.s
    public static let approximateCharacterWidth: CGFloat = 7.5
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

    public init(
        items: [TabStripItem],
        width: CGFloat,
        offset: CGFloat = 0,
        reservedTrailing: CGFloat = 0
    ) {
        let viewport = max(0, width)
        let available = max(
            0,
            viewport - TabStripMetrics.leadingInset
                - TabStripMetrics.trailingInset - reservedTrailing
        )
        let widths = TabStripLayout.widths(items: items, available: available)
        let content = TabStripMetrics.leadingInset
            + widths.reduce(0, +)
            + TabStripMetrics.spacing * CGFloat(max(0, widths.count - 1))
            + TabStripMetrics.trailingInset
        let maximumOffset = max(0, content - max(0, viewport - reservedTrailing))
        let clamped = min(max(0, offset), maximumOffset)

        var slots: [Slot] = []
        var x = TabStripMetrics.leadingInset - clamped
        let tabHeight = TabStripMetrics.height
        for index in items.indices {
            let tabWidth = widths[index]
            let frame = CGRect(
                x: x,
                y: 0,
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
    }

    static func widths(items: [TabStripItem], available: CGFloat) -> [CGFloat] {
        guard !items.isEmpty else { return [] }
        let natural = items.map { item -> CGFloat in
            let text = max(
                TabStripMetrics.minTabWidth,
                CGFloat(item.title.count) * TabStripMetrics.approximateCharacterWidth
                    + 2 * TabStripMetrics.horizontalPadding
                    + TabStripMetrics.markSize + TabStripMetrics.markSpacing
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
        reservedTrailing: CGFloat = 0
    ) -> CGFloat {
        let unshifted = TabStripLayout(
            items: items,
            width: width,
            offset: 0,
            reservedTrailing: reservedTrailing
        )
        guard let frame = unshifted.frame(at: index) else { return 0 }
        let rightEdge = max(0, width - reservedTrailing)

        var offset = max(0, currentOffset)
        let leading = TabStripMetrics.leadingInset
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
