import CoreGraphics
import Foundation

/// Maps the turn's frame pixels to screen points and back. A frame is a
/// downscaled capture of `contentRect` (points in the display's global
/// coordinate space), so the mapping carries the Retina and display scale the
/// capture actually used instead of assuming 1× or a particular screen.
public struct MacFrameMapping: Equatable, Sendable {
    public let frameSize: CGSize
    public let contentRect: CGRect

    public init(frameSize: CGSize, contentRect: CGRect) {
        self.frameSize = frameSize
        self.contentRect = contentRect
    }

    public static func identity(size: CGSize) -> MacFrameMapping {
        MacFrameMapping(frameSize: size, contentRect: CGRect(origin: .zero, size: size))
    }

    public static let unit = MacFrameMapping(frameSize: CGSize(width: 1, height: 1), contentRect: CGRect(x: 0, y: 0, width: 1, height: 1))

    /// The skeleton's uniform mapping for the same frame.
    public var screenMapping: FrameMapping {
        let scale = pixelScale.width > 0 ? pixelScale.width : pixelScale.height
        return FrameMapping(origin: contentRect.origin, scale: scale > 0 ? scale : 1)
    }

    private var scaleX: CGFloat {
        frameSize.width > 0 ? contentRect.width / frameSize.width : 1
    }

    private var scaleY: CGFloat {
        frameSize.height > 0 ? contentRect.height / frameSize.height : 1
    }

    /// Frame pixels per point on each axis. Retina displays report twice the
    /// point scale.
    public var pixelScale: CGSize {
        CGSize(
            width: contentRect.width > 0 ? frameSize.width / contentRect.width : 1,
            height: contentRect.height > 0 ? frameSize.height / contentRect.height : 1
        )
    }

    public func screenPoint(fromFramePoint point: CGPoint) -> CGPoint {
        CGPoint(
            x: contentRect.minX + point.x * scaleX,
            y: contentRect.minY + point.y * scaleY
        )
    }

    public func framePoint(fromScreenPoint point: CGPoint) -> CGPoint {
        CGPoint(
            x: (point.x - contentRect.minX) / scaleX,
            y: (point.y - contentRect.minY) / scaleY
        )
    }

    public func screenRect(fromFrameRect rect: CGRect) -> CGRect {
        CGRect(
            x: contentRect.minX + rect.minX * scaleX,
            y: contentRect.minY + rect.minY * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
    }

    public func frameRect(fromScreenRect rect: CGRect) -> CGRect {
        CGRect(
            x: (rect.minX - contentRect.minX) / scaleX,
            y: (rect.minY - contentRect.minY) / scaleY,
            width: rect.width / scaleX,
            height: rect.height / scaleY
        )
    }
}
