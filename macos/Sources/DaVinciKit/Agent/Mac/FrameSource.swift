import CoreGraphics
import Foundation

/// Maps a frame's pixel coordinates to screen points.
public struct FrameMapping: Equatable, Sendable {
    /// The screen point of the frame's top-left pixel.
    public var origin: CGPoint
    /// Frame pixels per screen point: 2 on a Retina display.
    public var scale: CGFloat

    public init(origin: CGPoint = .zero, scale: CGFloat = 1) {
        self.origin = origin
        self.scale = scale
    }

    public func screenPoint(fromFramePoint point: CGPoint) -> CGPoint {
        CGPoint(
            x: origin.x + point.x / max(scale, 1),
            y: origin.y + point.y / max(scale, 1)
        )
    }
}

/// One captured frame of the target app.
public struct Frame: Equatable, Sendable {
    public var sequence: UInt64
    public var timestamp: Date
    public var data: Data
    public var pixelSize: CGSize
    public var changedRect: CGRect
    public var mapping: FrameMapping
    public var appName: String?

    public init(
        sequence: UInt64 = 0,
        timestamp: Date = Date(),
        data: Data = Data(),
        pixelSize: CGSize = .zero,
        changedRect: CGRect = .zero,
        mapping: FrameMapping = FrameMapping(),
        appName: String? = nil
    ) {
        self.sequence = sequence
        self.timestamp = timestamp
        self.data = data
        self.pixelSize = pixelSize
        self.changedRect = changedRect
        self.mapping = mapping
        self.appName = appName
    }
}

/// Change-gated capture of the target app. P21.4 implements it.
public protocol FrameSource {
    func latest(after seq: UInt64?, timeout: Duration) async -> Frame?
}
