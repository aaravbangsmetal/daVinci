import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// Builds the 32×32 luma thumbnail the change gate compares.
public enum MacLumaThumbnail {
    public static let edge = MacFrameGate.thumbnailEdge

    public static func luma(from pixelBuffer: CVPixelBuffer) -> [UInt8]? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return lumaViaCoreImage(pixelBuffer)
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        return sampleBGRA(
            base.assumingMemoryBound(to: UInt8.self),
            width: width,
            height: height,
            bytesPerRow: bytesPerRow
        )
    }

    public static func luma(from image: CGImage) -> [UInt8]? {
        let edge = Self.edge
        var bytes = [UInt8](repeating: 0, count: edge * edge * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: edge,
                height: edge,
                bitsPerComponent: 8,
                bytesPerRow: edge * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            return true
        }
        guard drawn else { return nil }
        return sampleRGBA(bytes, width: edge, height: edge, bytesPerRow: edge * 4)
    }

    /// Averages an RGBA buffer into the 32×32 luma grid. Tests use this to
    /// build exact thumbnails without a capture device.
    public static func luma(fromRGBA bytes: [UInt8], width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return nil }
        return sampleRGBA(bytes, width: width, height: height, bytesPerRow: width * 4)
    }

    private static func lumaViaCoreImage(_ pixelBuffer: CVPixelBuffer) -> [UInt8]? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let cgImage = context.createCGImage(image, from: image.extent) else { return nil }
        return luma(from: cgImage)
    }

    private static func sampleBGRA(
        _ base: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> [UInt8] {
        let edge = Self.edge
        var output = [UInt8](repeating: 0, count: edge * edge)
        for cellY in 0..<edge {
            let y0 = cellY * height / edge
            let y1 = max(y0 + 1, (cellY + 1) * height / edge)
            let stepY = max(1, (y1 - y0) / 2)
            for cellX in 0..<edge {
                let x0 = cellX * width / edge
                let x1 = max(x0 + 1, (cellX + 1) * width / edge)
                let stepX = max(1, (x1 - x0) / 2)
                var sum = 0
                var count = 0
                var y = min(y0, height - 1)
                while y < min(y1, height) {
                    var x = min(x0, width - 1)
                    while x < min(x1, width) {
                        let offset = y * bytesPerRow + x * 4
                        let blue = Int(base[offset])
                        let green = Int(base[offset + 1])
                        let red = Int(base[offset + 2])
                        sum += (54 * red + 183 * green + 19 * blue) >> 8
                        count += 1
                        x += stepX
                    }
                    y += stepY
                }
                output[cellY * edge + cellX] = UInt8(clamping: count > 0 ? sum / count : 0)
            }
        }
        return output
    }

    private static func sampleRGBA(
        _ base: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> [UInt8] {
        let edge = Self.edge
        var output = [UInt8](repeating: 0, count: edge * edge)
        for cellY in 0..<edge {
            let y0 = cellY * height / edge
            let y1 = max(y0 + 1, (cellY + 1) * height / edge)
            let stepY = max(1, (y1 - y0) / 2)
            for cellX in 0..<edge {
                let x0 = cellX * width / edge
                let x1 = max(x0 + 1, (cellX + 1) * width / edge)
                let stepX = max(1, (x1 - x0) / 2)
                var sum = 0
                var count = 0
                var y = min(y0, height - 1)
                while y < min(y1, height) {
                    var x = min(x0, width - 1)
                    while x < min(x1, width) {
                        let offset = y * bytesPerRow + x * 4
                        let red = Int(base[offset])
                        let green = Int(base[offset + 1])
                        let blue = Int(base[offset + 2])
                        sum += (54 * red + 183 * green + 19 * blue) >> 8
                        count += 1
                        x += stepX
                    }
                    y += stepY
                }
                output[cellY * edge + cellX] = UInt8(clamping: count > 0 ? sum / count : 0)
            }
        }
        return output
    }
}
