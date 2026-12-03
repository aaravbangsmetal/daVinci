import Metal
import QuartzCore

/// How the presentation layer is configured for a terminal surface.
///
/// `CAMetalLayer` accepts two or three drawables. Two keeps memory lower and
/// makes a slow present block sooner; three can absorb one more frame of CPU
/// jitter before blocking. The benchmark in `tests/pacing` measures both on
/// the current machine instead of assuming which wins.
public struct TerminalPresentationConfiguration: Equatable, Sendable {
    public static let allowedDrawableCounts = 2...3

    public var maximumDrawableCount: Int
    public var presentsWithTransaction: Bool

    public init(maximumDrawableCount: Int = 2, presentsWithTransaction: Bool = false) {
        self.maximumDrawableCount = min(
            Self.allowedDrawableCounts.upperBound,
            max(Self.allowedDrawableCounts.lowerBound, maximumDrawableCount)
        )
        self.presentsWithTransaction = presentsWithTransaction
    }

    public func apply(to layer: CAMetalLayer) {
        layer.maximumDrawableCount = maximumDrawableCount
        layer.presentsWithTransaction = presentsWithTransaction
    }
}

/// Presents a finished command buffer with the two legal Core Animation
/// orders. Direct presentation commits the buffer and lets the layer schedule
/// it. Transaction presentation waits until the GPU work is scheduled, then
/// presents inside a disabled-action transaction so the frame lands with the
/// AppKit update instead of racing it.
public enum TerminalDrawablePresentation {
    @discardableResult
    public static func present(
        _ commandBuffer: any MTLCommandBuffer,
        drawable: any CAMetalDrawable,
        transaction: Bool
    ) -> Bool {
        if transaction {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            commandBuffer.commit()
            commandBuffer.waitUntilScheduled()
            drawable.present()
            CATransaction.commit()
        } else {
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
        return true
    }
}
