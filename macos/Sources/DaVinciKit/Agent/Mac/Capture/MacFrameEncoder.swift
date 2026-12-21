import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Downscales a captured pixel buffer to a longest edge of 1280 and encodes
/// it as JPEG at quality 0.7.
public final class MacFrameEncoder: @unchecked Sendable {
    public static let maxEdge = 1280
    public static let jpegQuality: CGFloat = 0.7

    public struct Output: Sendable {
        public let data: Data
        public let pixelSize: CGSize

        public init(data: Data, pixelSize: CGSize) {
            self.data = data
            self.pixelSize = pixelSize
        }
    }

    private let context = CIContext(options: [.cacheIntermediates: false])

    public init() {}

    public func encode(_ pixelBuffer: CVPixelBuffer) -> Output? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        return encode(image)
    }

    public func encode(_ image: CIImage) -> Output? {
        let extent = image.extent
        let size = extent.size
        guard size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        let scale = longest > CGFloat(Self.maxEdge) ? CGFloat(Self.maxEdge) / longest : 1
        var output = image
        if scale < 1 {
            output = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let pixelSize = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )
        let options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): Self.jpegQuality,
        ]
        guard let data = context.jpegRepresentation(
            of: output,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: options
        ) else {
            return nil
        }
        return Output(data: data, pixelSize: pixelSize)
    }

    /// Encodes a CGImage through the same downscale and quality path. Tests
    /// use it to check the JPEG output without a stream.
    public func encode(_ image: CGImage) -> Output? {
        encode(CIImage(cgImage: image))
    }
}
