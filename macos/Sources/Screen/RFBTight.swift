// Tight encoding (7), as registered with the RFB protocol: fill and basic
// compression with the copy, palette and gradient filters over four
// connection-long zlib streams.
//
// JPEG rectangles are refused. A server sends them only after the client
// advertises a JPEG quality pseudo-encoding, which this client never does,
// and decoding one would hand untrusted bytes to a general image decoder.
enum RFBTight {
    static let streamCount = 4
    /// Data shorter than this is sent as-is, with no length and no zlib.
    static let minimumToCompress = 12

    static func decode(_ reader: inout RFBReader, x: Int, y: Int, width: Int, height: Int,
                       frameWidth: Int, pixels: inout [UInt32],
                       streams: inout [RFBInflater?], touchedStream: inout Bool) throws {
        let control = try reader.u8()
        // The low four bits ask for a fresh stream; discarding one cannot be
        // undone, so it counts as touching the connection's zlib state.
        for index in 0..<streamCount where control & (1 << UInt8(index)) != 0 {
            streams[index] = nil
            touchedStream = true
        }
        func put(_ index: Int, _ pixel: UInt32) {
            pixels[(y + index / width) * frameWidth + x + index % width] = pixel
        }
        let count = width * height

        switch control >> 4 {
        case 8:
            let pixel = try tpixel(&reader)
            for index in 0..<count { put(index, pixel) }

        case 9:
            throw RFBDecodeError.unsupportedEncoding

        case 0...7:
            let kind = control >> 4
            let stream = Int(kind & 0x03)
            let filter = kind & 0x04 == 0 ? 0 : Int(try reader.u8())
            switch filter {
            case 0:
                let data = try readData(&reader, size: count * 3, stream: stream,
                                        streams: &streams, touchedStream: &touchedStream)
                for index in 0..<count {
                    put(index, rgb(data, at: index * 3))
                }

            case 1:
                let colours = Int(try reader.u8()) + 1
                var palette: [UInt32] = []
                palette.reserveCapacity(colours)
                for _ in 0..<colours { palette.append(try tpixel(&reader)) }
                if colours == 2 {
                    // One bit a pixel, most significant first, rows padded.
                    let rowBytes = (width + 7) / 8
                    let data = try readData(&reader, size: rowBytes * height, stream: stream,
                                            streams: &streams, touchedStream: &touchedStream)
                    for row in 0..<height {
                        for column in 0..<width {
                            let byte = data[row * rowBytes + column / 8]
                            let bit = (byte >> UInt8(7 - column % 8)) & 1
                            put(row * width + column, palette[Int(bit)])
                        }
                    }
                } else {
                    let data = try readData(&reader, size: count, stream: stream,
                                            streams: &streams, touchedStream: &touchedStream)
                    for index in 0..<count {
                        let entry = Int(data[index])
                        guard entry < colours else { throw RFBDecodeError.invalidCompressedData }
                        put(index, palette[entry])
                    }
                }

            case 2:
                let data = try readData(&reader, size: count * 3, stream: stream,
                                        streams: &streams, touchedStream: &touchedStream)
                // Each component is predicted as left + above - above-left,
                // clamped to 0...255, and the data holds the difference
                // modulo 256. Outside the rectangle counts as zero.
                var above = [Int](repeating: 0, count: width * 3)
                var current = [Int](repeating: 0, count: width * 3)
                for row in 0..<height {
                    for column in 0..<width {
                        for component in 0..<3 {
                            let left = column > 0 ? current[(column - 1) * 3 + component] : 0
                            let up = above[column * 3 + component]
                            let upLeft = column > 0 ? above[(column - 1) * 3 + component] : 0
                            let predicted = min(255, max(0, left + up - upLeft))
                            let offset = (row * width + column) * 3 + component
                            current[column * 3 + component] = (predicted + Int(data[offset])) & 0xFF
                        }
                        let base = column * 3
                        put(row * width + column,
                            UInt32(current[base]) << 16 | UInt32(current[base + 1]) << 8
                                | UInt32(current[base + 2]))
                    }
                    swap(&above, &current)
                }

            default:
                throw RFBDecodeError.invalidCompressedData
            }

        default:
            // 10 (PNG in some servers) and above are not part of this client.
            throw RFBDecodeError.invalidCompressedData
        }
    }

    /// Exactly `size` filtered bytes: sent as-is when short, otherwise a
    /// compact length and that much zlib data on the given stream.
    private static func readData(_ reader: inout RFBReader, size: Int, stream: Int,
                                 streams: inout [RFBInflater?],
                                 touchedStream: inout Bool) throws -> [UInt8] {
        if size < minimumToCompress { return try reader.take(size) }
        let length = try compactLength(&reader)
        guard length > 0 else { throw RFBDecodeError.invalidCompressedData }
        let compressed = try reader.take(length)
        let inflater = try streams[stream] ?? RFBInflater()
        streams[stream] = inflater
        touchedStream = true
        let data = try inflater.inflate(compressed, limit: size)
        guard data.count == size else { throw RFBDecodeError.invalidCompressedData }
        return data
    }

    /// One to three bytes: seven bits each, low first, with the high bit
    /// marking another byte; the third byte carries eight bits.
    static func compactLength(_ reader: inout RFBReader) throws -> Int {
        let first = Int(try reader.u8())
        var length = first & 0x7F
        if first & 0x80 != 0 {
            let second = Int(try reader.u8())
            length |= (second & 0x7F) << 7
            if second & 0x80 != 0 {
                length |= Int(try reader.u8()) << 14
            }
        }
        return length
    }

    /// A Tight pixel for the negotiated 24-bit format: red, green, blue.
    private static func tpixel(_ reader: inout RFBReader) throws -> UInt32 {
        let red = UInt32(try reader.u8())
        let green = UInt32(try reader.u8())
        let blue = UInt32(try reader.u8())
        return (red << 16) | (green << 8) | blue
    }

    private static func rgb(_ data: [UInt8], at offset: Int) -> UInt32 {
        UInt32(data[offset]) << 16 | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2])
    }
}
