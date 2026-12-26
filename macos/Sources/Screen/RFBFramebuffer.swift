// Bounded, transport-neutral decoder for complete FramebufferUpdate messages.
// Pixels are RGB values (0x00RRGGBB), with no server-controlled alpha channel.
struct RFBFramebuffer {
    static let maximumDimension = 8192
    static let maximumPixels = 16 * 1024 * 1024
    static let maximumRectangles = 4096
    static let maximumUpdatePixels = 2 * maximumPixels
    // Room for a ZRLE length or a Tight control byte, filter and compact length
    // beside each rectangle header, and for compressed data below four bytes a
    // pixel. Each decoder also bounds what it inflates, rectangle by rectangle.
    static let maximumMessageBytes = 4 + maximumRectangles * 16 + maximumUpdatePixels * 4

    let width: Int
    let height: Int
    private(set) var pixels: [UInt32]
    // Shared by copies of this value: zlib streams belong to the connection.
    private var inflater: RFBInflater?
    private var tightStreams = [RFBInflater?](repeating: nil, count: RFBTight.streamCount)
    private var streamFailed = false

    static func validateDimensions(width: Int, height: Int) throws {
        guard width > 0, height > 0,
              width <= maximumDimension, height <= maximumDimension,
              height <= maximumPixels / width else {
            throw RFBDecodeError.invalidDimensions
        }
    }

    init(width: Int, height: Int) throws {
        try Self.validateDimensions(width: width, height: height)
        self.width = width
        self.height = height
        pixels = Array(repeating: 0, count: width * height)
    }

    private func checkRectangle(x: Int, y: Int, w: Int, h: Int) throws {
        guard x >= 0, y >= 0, w > 0, h > 0,
              x <= width, y <= height,
              w <= width - x, h <= height - y else {
            throw RFBDecodeError.invalidRectangle
        }
    }

    // Apply in wire order to a private working frame. Rejecting any rectangle
    // leaves the previously published frame intact, even after a valid prefix.
    // A ZRLE rectangle advances the connection's zlib stream, which cannot be
    // rewound, so a failure after one refuses every later update too.
    // A caller must bound incoming bytes and serialize decoding off the main actor.
    mutating func applyUpdate(_ message: [UInt8]) throws {
        guard !streamFailed else { throw RFBDecodeError.unexpectedMessage }
        var touchedStream = false
        do {
            try decodeUpdate(message, touchedStream: &touchedStream)
        } catch {
            if touchedStream { streamFailed = true }
            throw error
        }
    }

    private mutating func decodeUpdate(_ message: [UInt8], touchedStream: inout Bool) throws {
        guard message.count <= Self.maximumMessageBytes else {
            throw RFBDecodeError.limitExceeded
        }
        var reader = RFBReader(message)
        guard try reader.u8() == 0 else { throw RFBDecodeError.unsupportedMessage }
        try reader.skip(1)
        let count = try reader.u16()
        guard count <= Self.maximumRectangles else { throw RFBDecodeError.limitExceeded }
        try reader.require(count * 12)
        var next = pixels
        var work = 0
        for _ in 0..<count {
            let x = try reader.u16()
            let y = try reader.u16()
            let w = try reader.u16()
            let h = try reader.u16()
            let encoding = try reader.u32()
            try checkRectangle(x: x, y: y, w: w, h: h)
            let area = w * h
            guard area <= Self.maximumUpdatePixels - work else {
                throw RFBDecodeError.limitExceeded
            }
            work += area
            switch encoding {
            case 0:
                try reader.require(area * 4)
                for row in 0..<h {
                    let start = (y + row) * width + x
                    for column in 0..<w {
                        next[start + column] = try reader.rgbPixel()
                    }
                }
            case 1:
                let sourceX = try reader.u16()
                let sourceY = try reader.u16()
                try checkRectangle(x: sourceX, y: sourceY, w: w, h: h)
                copyRectangle(fromX: sourceX, fromY: sourceY, toX: x, toY: y,
                              w: w, h: h, pixels: &next)
            case 16:
                let length = Int(try reader.u32())
                guard length > 0 else { throw RFBDecodeError.invalidCompressedData }
                let compressed = try reader.take(length)
                let stream = try inflater ?? RFBInflater()
                inflater = stream
                touchedStream = true
                let data = try stream.inflate(
                    compressed, limit: RFBZRLE.maximumDecodedBytes(width: w, height: h))
                try RFBZRLE.decode(data, x: x, y: y, width: w, height: h,
                                   frameWidth: width, pixels: &next)
            case 7:
                try RFBTight.decode(&reader, x: x, y: y, width: w, height: h,
                                    frameWidth: width, pixels: &next,
                                    streams: &tightStreams, touchedStream: &touchedStream)
            default:
                throw RFBDecodeError.unsupportedEncoding
            }
        }
        try reader.finish()
        pixels = next
    }

    private func copyRectangle(fromX: Int, fromY: Int, toX: Int, toY: Int,
                               w: Int, h: Int, pixels: inout [UInt32]) {
        // A CopyRect has memmove semantics for overlap. Reverse rows for a
        // downward move, and reverse columns for a rightward move.
        for rowIndex in 0..<h {
            let row = toY > fromY ? h - 1 - rowIndex : rowIndex
            let source = (fromY + row) * width + fromX
            let destination = (toY + row) * width + toX
            for columnIndex in 0..<w {
                let column = toX > fromX ? w - 1 - columnIndex : columnIndex
                pixels[destination + column] = pixels[source + column]
            }
        }
    }
}
