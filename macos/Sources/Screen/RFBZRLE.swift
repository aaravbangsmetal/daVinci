import Compression

// ZRLE (RFC 6143 section 7.7.6). Every ZRLE rectangle on a connection
// continues one zlib stream, so the inflater lives as long as the framebuffer
// and cannot rewind: after any failure inside it the connection must close.

/// One connection's zlib stream. The Compression framework inflates raw
/// DEFLATE, so the two-byte zlib header is checked and removed here. The
/// server never ends the stream; each rectangle ends on a sync flush.
final class RFBInflater {
    static let chunkBytes = 64 * 1024

    private let stream: UnsafeMutablePointer<compression_stream>
    private var headerBytes: [UInt8] = []

    init() throws {
        stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                == COMPRESSION_STATUS_OK else {
            stream.deallocate()
            throw RFBDecodeError.invalidCompressedData
        }
    }

    deinit {
        compression_stream_destroy(stream)
        stream.deallocate()
    }

    /// Inflates all of `input` and returns what it produced, refusing to
    /// produce more than `limit` bytes.
    func inflate(_ input: [UInt8], limit: Int) throws -> [UInt8] {
        var body = input[...]
        if headerBytes.count < 2 {
            let needed = 2 - headerBytes.count
            headerBytes += body.prefix(needed)
            body = body.dropFirst(needed)
            if headerBytes.count == 2 {
                let cmf = Int(headerBytes[0])
                let flags = Int(headerBytes[1])
                // Method 8 (DEFLATE), a window of at most 32 KiB, a valid
                // check value and no preset dictionary.
                guard cmf & 0x0F == 8, cmf >> 4 <= 7,
                      (cmf * 256 + flags) % 31 == 0, flags & 0x20 == 0 else {
                    throw RFBDecodeError.invalidCompressedData
                }
            }
        }
        guard !body.isEmpty else { return [] }

        let source = Array(body)
        var output: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: Self.chunkBytes)
        try source.withUnsafeBufferPointer { input in
            guard let base = input.baseAddress else { return }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = input.count
            while true {
                let before = stream.pointee.src_size
                let produced: Int = try chunk.withUnsafeMutableBufferPointer { buffer in
                    guard let destination = buffer.baseAddress else { return 0 }
                    stream.pointee.dst_ptr = destination
                    stream.pointee.dst_size = buffer.count
                    // END would mean the server finished a stream that RFB
                    // never finishes; treat it like any other corruption.
                    guard compression_stream_process(stream, 0) == COMPRESSION_STATUS_OK else {
                        throw RFBDecodeError.invalidCompressedData
                    }
                    return buffer.count - stream.pointee.dst_size
                }
                output += chunk[0..<produced]
                guard output.count <= limit else { throw RFBDecodeError.limitExceeded }
                let remaining = stream.pointee.src_size
                // With the input used up, a chunk left unfilled means the
                // decoder has nothing more to give; a full one may hide more.
                if remaining == 0, produced < chunk.count { break }
                if produced == 0 {
                    if remaining == 0 { break }
                    if remaining == before { throw RFBDecodeError.invalidCompressedData }
                }
            }
        }
        return output
    }
}

enum RFBZRLE {
    static let tileSize = 64

    /// The most inflated bytes a well-formed rectangle can need: every tile's
    /// subencoding byte and a full 127-colour palette, plus four bytes per
    /// pixel, the cost of plain RLE with runs of one.
    static func maximumDecodedBytes(width: Int, height: Int) -> Int {
        let tiles = ((width + tileSize - 1) / tileSize) * ((height + tileSize - 1) / tileSize)
        return tiles * (1 + 127 * 3) + width * height * 4
    }

    /// Decodes inflated tile data into `pixels`, a frame `frameWidth` wide.
    /// The rectangle is already bounds-checked; the data must hold exactly
    /// its tiles.
    static func decode(_ data: [UInt8], x: Int, y: Int, width: Int, height: Int,
                       frameWidth: Int, pixels: inout [UInt32]) throws {
        var reader = RFBReader(data)
        var tileY = 0
        while tileY < height {
            var tileX = 0
            while tileX < width {
                try decodeTile(&reader,
                               x: x + tileX, y: y + tileY,
                               width: min(tileSize, width - tileX),
                               height: min(tileSize, height - tileY),
                               frameWidth: frameWidth, pixels: &pixels)
                tileX += tileSize
            }
            tileY += tileSize
        }
        try reader.finish()
    }

    private static func decodeTile(_ reader: inout RFBReader, x: Int, y: Int, width: Int,
                                   height: Int, frameWidth: Int,
                                   pixels: inout [UInt32]) throws {
        let count = width * height
        func put(_ index: Int, _ pixel: UInt32) {
            pixels[(y + index / width) * frameWidth + x + index % width] = pixel
        }
        let subencoding = Int(try reader.u8())
        switch subencoding {
        case 0:
            for index in 0..<count { put(index, try cpixel(&reader)) }

        case 1:
            let pixel = try cpixel(&reader)
            for index in 0..<count { put(index, pixel) }

        case 2...16:
            let palette = try readPalette(&reader, size: subencoding)
            let bits = subencoding == 2 ? 1 : (subencoding <= 4 ? 2 : 4)
            let mask = UInt8((1 << bits) - 1)
            // Indices are packed most significant bits first; each row starts
            // on a new byte.
            for row in 0..<height {
                var byte: UInt8 = 0
                var available = 0
                for column in 0..<width {
                    if available == 0 {
                        byte = try reader.u8()
                        available = 8
                    }
                    available -= bits
                    let index = Int((byte >> UInt8(available)) & mask)
                    guard index < palette.count else { throw RFBDecodeError.invalidCompressedData }
                    put(row * width + column, palette[index])
                }
            }

        case 128:
            var index = 0
            while index < count {
                let pixel = try cpixel(&reader)
                let run = try runLength(&reader, limit: count - index)
                for _ in 0..<run {
                    put(index, pixel)
                    index += 1
                }
            }

        case 130...255:
            let palette = try readPalette(&reader, size: subencoding - 128)
            var index = 0
            while index < count {
                let value = try reader.u8()
                let entry = Int(value & 0x7F)
                guard entry < palette.count else { throw RFBDecodeError.invalidCompressedData }
                let run = value & 0x80 == 0 ? 1 : try runLength(&reader, limit: count - index)
                for _ in 0..<run {
                    put(index, palette[entry])
                    index += 1
                }
            }

        default:
            // 17 to 127 and 129 are unused.
            throw RFBDecodeError.invalidCompressedData
        }
    }

    /// A compressed pixel: the three low bytes of the negotiated little-endian
    /// 32-bit format, blue first.
    private static func cpixel(_ reader: inout RFBReader) throws -> UInt32 {
        let blue = UInt32(try reader.u8())
        let green = UInt32(try reader.u8())
        let red = UInt32(try reader.u8())
        return (red << 16) | (green << 8) | blue
    }

    private static func readPalette(_ reader: inout RFBReader, size: Int) throws -> [UInt32] {
        var palette: [UInt32] = []
        palette.reserveCapacity(size)
        for _ in 0..<size { palette.append(try cpixel(&reader)) }
        return palette
    }

    /// One plus the sum of the length bytes; every byte but the last is 255.
    private static func runLength(_ reader: inout RFBReader, limit: Int) throws -> Int {
        var length = 1
        while true {
            let byte = Int(try reader.u8())
            length += byte
            guard length <= limit else { throw RFBDecodeError.invalidCompressedData }
            if byte != 255 { return length }
        }
    }
}
