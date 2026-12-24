// RFB 3.8 framing and client format messages, based on RFC 6143.
// A transport must enforce these bounds before collecting a complete message.
enum RFBDecodeError: Error, Equatable {
    case truncated
    case trailingBytes
    case unsupportedVersion
    case unsupportedMessage
    case unsupportedEncoding
    case invalidDimensions
    case invalidRectangle
    case invalidSecurityOffer
    case limitExceeded
}

struct RFBReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var remaining: Int { bytes.count - offset }

    mutating func require(_ count: Int) throws {
        guard count >= 0, count <= remaining else {
            throw RFBDecodeError.truncated
        }
    }

    mutating func skip(_ count: Int) throws {
        try require(count)
        offset += count
    }

    mutating func u8() throws -> UInt8 {
        try require(1)
        let value = bytes[offset]
        offset += 1
        return value
    }

    mutating func u16() throws -> Int {
        let high = Int(try u8())
        let low = Int(try u8())
        return (high << 8) | low
    }

    mutating func u32() throws -> UInt32 {
        let a = UInt32(try u8())
        let b = UInt32(try u8())
        let c = UInt32(try u8())
        let d = UInt32(try u8())
        return (a << 24) | (b << 16) | (c << 8) | d
    }

    mutating func rgbPixel() throws -> UInt32 {
        // Only the explicitly requested little-endian 32-bit true-colour format.
        let blue = UInt32(try u8())
        let green = UInt32(try u8())
        let red = UInt32(try u8())
        try skip(1)
        return (red << 16) | (green << 8) | blue
    }

    func finish() throws {
        guard remaining == 0 else { throw RFBDecodeError.trailingBytes }
    }
}

enum RFBWire {
    static let version38 = Array("RFB 003.008\n".utf8)
    static let maximumDesktopNameBytes = 4096

    static func validateVersion(_ bytes: [UInt8]) throws {
        guard bytes.count == version38.count else {
            throw RFBDecodeError.unsupportedVersion
        }
        guard bytes == version38 else { throw RFBDecodeError.unsupportedVersion }
    }

    // Parsing an offer never chooses a security type, accepts credentials,
    // or establishes an authenticated connection.
    static func securityTypes(_ bytes: [UInt8]) throws -> [UInt8] {
        guard bytes.count <= 256 else { throw RFBDecodeError.limitExceeded }
        var reader = RFBReader(bytes)
        let count = Int(try reader.u8())
        guard count > 0 else { throw RFBDecodeError.invalidSecurityOffer }
        try reader.require(count)
        var result: [UInt8] = []
        for _ in 0..<count {
            let type = try reader.u8()
            guard type != 0 else { throw RFBDecodeError.invalidSecurityOffer }
            result.append(type)
        }
        try reader.finish()
        return result
    }

    // Read the initial dimensions without retaining the untrusted desktop name.
    // A future authenticated session must send SetPixelFormat before decoding.
    static func serverDimensions(_ bytes: [UInt8]) throws -> (width: Int, height: Int) {
        guard bytes.count <= 24 + maximumDesktopNameBytes else {
            throw RFBDecodeError.limitExceeded
        }
        var reader = RFBReader(bytes)
        let width = try reader.u16()
        let height = try reader.u16()
        try RFBFramebuffer.validateDimensions(width: width, height: height)
        try reader.skip(16) // The server's initial pixel format is not used.
        let nameLength = try reader.u32()
        guard nameLength <= UInt32(maximumDesktopNameBytes) else {
            throw RFBDecodeError.limitExceeded
        }
        try reader.skip(Int(nameLength))
        try reader.finish()
        return (width, height)
    }

    // SetPixelFormat: little-endian, 32 bits per pixel, 24-bit RGB,
    // channel maxima 255, shifts R16 G8 B0. Padding is ignored on receipt.
    static let setPixelFormat: [UInt8] = [
        0, 0, 0, 0,
        32, 24, 0, 1,
        0, 255, 0, 255, 0, 255,
        16, 8, 0, 0, 0, 0,
    ]

    // Advertise only the encodings this draft can decode.
    static let setEncodings: [UInt8] = [
        2, 0, 0, 2,
        0, 0, 0, 1, // CopyRect
        0, 0, 0, 0, // Raw
    ]
}
