import Foundation

/// Viewport scroll state measured in lines above the live bottom.
///
/// Offsets are distances from the bottom rather than from the top so output
/// arriving at the bottom does not move a viewport the user has scrolled back.
/// `target` drives smooth scrolling; `advance` eases `offset` toward it.
public struct ScrollModel: Sendable {
    /// Lines currently visible in the pane.
    public private(set) var viewportLines: Int
    /// Retained lines: history plus the live screen.
    public private(set) var totalLines: Int
    /// Current distance from the bottom, in lines. Fractional while easing.
    public private(set) var offset: Double
    /// Requested distance from the bottom.
    public private(set) var target: Double
    /// Approach rate in inverse seconds. Higher snaps faster.
    public let smoothingRate: Double

    public init(viewportLines: Int, totalLines: Int, smoothingRate: Double = 28) {
        self.viewportLines = max(0, viewportLines)
        self.totalLines = max(0, totalLines)
        self.offset = 0
        self.target = 0
        self.smoothingRate = smoothingRate
    }

    public var maxOffset: Double {
        Double(max(0, totalLines - viewportLines))
    }

    public var isAtBottom: Bool {
        offset <= 0.000_001 && target <= 0.000_001
    }

    /// Index of the top visible line, measured with the same fractional
    /// offset. Useful for anchoring and tests; not a row to draw.
    public var topLineIndex: Double {
        Double(totalLines - viewportLines) - offset
    }

    /// Move the scroll target, clamped to retained content.
    public mutating func scroll(byLines delta: Double) {
        target = min(max(target + delta, 0), maxOffset)
    }

    public mutating func scroll(toOffset newOffset: Double) {
        target = min(max(newOffset, 0), maxOffset)
    }

    public mutating func jumpToBottom() {
        offset = 0
        target = 0
    }

    public mutating func jumpToTop() {
        target = maxOffset
        offset = target
    }

    /// Typing always returns to live output, immediately rather than eased.
    public mutating func userTyped() {
        jumpToBottom()
    }

    /// Advance the eased offset. Returns true while a frame is still moving.
    @discardableResult
    public mutating func advance(bySeconds seconds: Double) -> Bool {
        guard seconds > 0, offset != target else { return false }
        let factor = 1 - exp(-smoothingRate * seconds)
        offset += (target - offset) * factor
        if abs(target - offset) < 0.01 {
            offset = target
            return false
        }
        return true
    }

    /// Reconcile with a new frame.
    ///
    /// When the content grows and the viewport is live, stay pinned to the
    /// bottom. When the user has scrolled back, add the new lines to the
    /// distance from the bottom so the same content stays under the viewport
    /// and the selection keeps its text.
    public mutating func update(viewportLines newViewportLines: Int, totalLines newTotalLines: Int) {
        let oldMax = maxOffset
        let wasAtBottom = isAtBottom
        let growth = newTotalLines - totalLines

        viewportLines = max(0, newViewportLines)
        totalLines = max(0, newTotalLines)

        if wasAtBottom {
            offset = 0
            target = 0
        } else {
            if growth > 0 {
                offset += Double(growth)
                target += Double(growth)
            }
            let newMax = maxOffset
            if newMax < oldMax {
                offset = min(offset, newMax)
                target = min(target, newMax)
            }
        }
        offset = min(max(offset, 0), maxOffset)
        target = min(max(target, 0), maxOffset)
    }

    /// A resize or fresh snapshot redefines retained content. Preserve a
    /// scrolled-back view when possible and otherwise fall back to the bottom.
    public mutating func reset(viewportLines newViewportLines: Int, totalLines newTotalLines: Int) {
        let wasAtBottom = isAtBottom
        viewportLines = max(0, newViewportLines)
        totalLines = max(0, newTotalLines)
        if wasAtBottom {
            jumpToBottom()
        } else {
            offset = min(offset, maxOffset)
            target = min(target, maxOffset)
        }
    }
}
