import CoreGraphics
import Foundation

public enum MacFrameDecision: Equatable, Sendable {
    case skip
    case send(changedRect: CGRect, changedFraction: Double)
}

/// Skips frames that are not complete and frames whose 32×32 luma thumbnail
/// differs from the last sent one by less than 1 %. An idle window therefore
/// sends nothing after its first frame.
public struct MacFrameGate: Sendable {
    public static let thumbnailEdge = 32
    /// A cell counts as changed when its luma moved by more than this step.
    public static let lumaStep = 6
    /// The share of changed cells below which a frame is skipped.
    public static let changeThreshold = 0.01

    public private(set) var lastThumbnail: [UInt8]?

    public init() {}

    public mutating func reset() {
        lastThumbnail = nil
    }

    public mutating func evaluate(
        statusComplete: Bool,
        thumbnail: [UInt8],
        frameSize: CGSize
    ) -> MacFrameDecision {
        guard statusComplete else { return .skip }
        let edge = Self.thumbnailEdge
        let cells = edge * edge
        guard thumbnail.count == cells, frameSize.width > 0, frameSize.height > 0 else { return .skip }
        guard let previous = lastThumbnail else {
            lastThumbnail = thumbnail
            return .send(changedRect: CGRect(origin: .zero, size: frameSize), changedFraction: 1)
        }

        var changed = 0
        var minX = edge
        var minY = edge
        var maxX = -1
        var maxY = -1
        for y in 0..<edge {
            let row = y * edge
            for x in 0..<edge {
                let index = row + x
                let difference = abs(Int(thumbnail[index]) - Int(previous[index]))
                if difference > Self.lumaStep {
                    changed += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        let fraction = Double(changed) / Double(cells)
        guard fraction >= Self.changeThreshold else { return .skip }

        let cellWidth = frameSize.width / CGFloat(edge)
        let cellHeight = frameSize.height / CGFloat(edge)
        let rect = CGRect(
            x: floor(CGFloat(minX) * cellWidth),
            y: floor(CGFloat(minY) * cellHeight),
            width: ceil(CGFloat(maxX - minX + 1) * cellWidth),
            height: ceil(CGFloat(maxY - minY + 1) * cellHeight)
        )
        lastThumbnail = thumbnail
        return .send(changedRect: rect, changedFraction: fraction)
    }
}
