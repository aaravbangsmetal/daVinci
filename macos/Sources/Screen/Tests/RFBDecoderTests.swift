import Foundation

enum TestFailure: Error {
    case failed(String)
}

func expect(_ condition: Bool, _ label: String) throws {
    if !condition { throw TestFailure.failed(label) }
}

func expectError(_ expected: RFBDecodeError, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let error as RFBDecodeError {
        try expect(error == expected, "unexpected decoder error")
        return
    }
    throw TestFailure.failed("expected decoder error")
}

func be16(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

func be32(_ value: UInt32) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
     UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

func rectangle(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ encoding: UInt32,
               _ payload: [UInt8]) -> [UInt8] {
    be16(x) + be16(y) + be16(w) + be16(h) + be32(encoding) + payload
}

func update(_ rectangles: [[UInt8]]) -> [UInt8] {
    [0, 0] + be16(rectangles.count) + rectangles.flatMap { $0 }
}

func rawPixels(_ pixels: [UInt32]) -> [UInt8] {
    pixels.flatMap {
        [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8),
         UInt8(truncatingIfNeeded: $0 >> 16), 255]
    }
}

func handshakeFixtures() throws {
    let types = try RFBWire.securityTypes([2, 2, 30])
    try expect(types == [2, 30], "security types must not imply selection")
    try expectError(.invalidSecurityOffer) { _ = try RFBWire.securityTypes([0]) }
    try expectError(.invalidSecurityOffer) { _ = try RFBWire.securityTypes([1, 0]) }
    try expectError(.truncated) { _ = try RFBWire.securityTypes([2, 30]) }
    try expectError(.trailingBytes) { _ = try RFBWire.securityTypes([1, 30, 1]) }

    let authenticInit = be16(4) + be16(3) + Array(RFBWire.setPixelFormat.dropFirst(4))
    let name = Array("fixture".utf8)
    let initMessage = authenticInit + be32(UInt32(name.count)) + name
    let dimensions = try RFBWire.serverDimensions(initMessage)
    try expect(dimensions.width == 4 && dimensions.height == 3, "ServerInit dimensions")
    try expectError(.truncated) {
        _ = try RFBWire.serverDimensions(authenticInit + be32(2) + [1])
    }
    try expectError(.limitExceeded) {
        _ = try RFBWire.serverDimensions(authenticInit + be32(UInt32.max))
    }
    try expectError(.invalidDimensions) {
        _ = try RFBWire.serverDimensions(be16(65535) + Array(initMessage.dropFirst(2)))
    }
    try expect(RFBWire.setPixelFormat.count == 20, "SetPixelFormat wire length")
    try expect(RFBWire.setEncodings == [2, 0, 0, 4, 0, 0, 0, 16, 0, 0, 0, 7, 0, 0, 0, 1, 0, 0, 0, 0],
               "ZRLE, Tight, CopyRect and Raw are advertised, in that order, with no JPEG quality")
}

func rawAndCopyFixtures() throws {
    let width = 5
    let height = 4
    let initial = (0..<(width * height)).map { UInt32($0) * 0x010203 }
    let seed = rectangle(0, 0, width, height, 0, rawPixels(initial))
    var frame = try RFBFramebuffer(width: width, height: height)
    try frame.applyUpdate(update([seed]))
    try expect(frame.pixels == initial, "Little-endian channel order and padding")
    // Exhaustively compare overlapping two-by-two moves against an immutable
    // reference frame, not another in-place row ordering algorithm.
    for sy in 0...(height - 2) {
        for sx in 0...(width - 2) {
            for dy in 0...(height - 2) {
                for dx in 0...(width - 2) {
                    try frame.applyUpdate(update([seed]))
                    try frame.applyUpdate(update([rectangle(dx, dy, 2, 2, 1, be16(sx) + be16(sy))]))
                    var expected = initial
                    for row in 0..<2 {
                        for col in 0..<2 {
                            expected[(dy + row) * width + dx + col] =
                                initial[(sy + row) * width + sx + col]
                        }
                    }
                    try expect(frame.pixels == expected, "CopyRect overlap or stride")
                }
            }
        }
    }

    let changed: UInt32 = 0x00FEDCBA
    try frame.applyUpdate(update([seed, rectangle(1, 1, 1, 1, 0, rawPixels([changed])),
                                  rectangle(3, 3, 1, 1, 1, be16(1) + be16(1))]))
    try expect(frame.pixels[3 * width + 3] == changed, "CopyRect observes earlier rectangle")
    let before = frame.pixels
    try frame.applyUpdate(update([]))
    try expect(frame.pixels == before, "Empty update")
}

func malformedFixtures() throws {
    try expectError(.invalidDimensions) { _ = try RFBFramebuffer(width: 0, height: 4) }
    try expectError(.invalidDimensions) { _ = try RFBFramebuffer(width: 8192, height: 8192) }
    try expectError(.invalidDimensions) { _ = try RFBFramebuffer(width: Int.max, height: 1) }
    var frame = try RFBFramebuffer(width: 2, height: 2)
    let original = frame.pixels
    let raw = rectangle(0, 0, 1, 1, 0, rawPixels([0x00123456]))
    let invalid: [([UInt8], RFBDecodeError)] = [
        (update([raw, rectangle(2, 0, 1, 1, 0, rawPixels([1]))]), .invalidRectangle),
        (update([raw, rectangle(0, 0, 1, 1, 1, be16(2) + be16(0))]), .invalidRectangle),
        (update([raw, rectangle(0, 0, 1, 1, 5, [])]), .unsupportedEncoding),
        (update([raw, rectangle(0, 0, 1, 1, 16, [])]), .truncated),
        (update([rectangle(0, 0, 0, 1, 0, [])]), .invalidRectangle),
        (update([rectangle(0, 0, 1, 1, 0, [1, 2, 3])]), .truncated),
        (update([rectangle(0, 0, 1, 1, 1, [0, 0, 0])]), .truncated),
        (update([raw]) + [0], .trailingBytes),
        ([0, 0] + be16(4097), .limitExceeded),
        ([2, 0, 0, 0], .unsupportedMessage),
        ([], .truncated),
    ]
    for (message, expected) in invalid {
        try expectError(expected) { try frame.applyUpdate(message) }
        try expect(frame.pixels == original, "Failure must leave the prior frame unchanged")
    }
    let complete = update([raw, rectangle(1, 1, 1, 1, 1, be16(0) + be16(0))])
    for n in 0..<complete.count {
        let prefix = Array(complete.prefix(n))
        try expectError(.truncated) { try frame.applyUpdate(prefix) }
        try expect(frame.pixels == original, "Truncated prefix rollback")
    }
}

// A valid compressed prefix can advance a connection-long inflater even
// when the enclosing update is rejected at its final boundary. Pixels roll
// back, but the compression state cannot, so that decoder must stay closed.
func compressedUpdateRollbackFixtures(updates: URL) throws {
    let fixtures: [(String, Int, Int, [UInt8])] = [
        ("ZRLE", 70, 66, zrleFirstUpdate),
        ("Tight", 100, 100, try corpusBytes(updates, "tight-first")),
    ]
    let original = update([rectangle(0, 0, 1, 1, 0, rawPixels([0x00123456]))])
    for (label, width, height, message) in fixtures {
        var frame = try RFBFramebuffer(width: width, height: height)
        try frame.applyUpdate(original)
        let before = frame.pixels
        try expectError(.trailingBytes) { try frame.applyUpdate(message + [0]) }
        try expect(frame.pixels == before, "\(label): valid prefix must not publish a partial frame")
        try expectError(.unexpectedMessage) { try frame.applyUpdate(original) }
        try expect(frame.pixels == before, "\(label): rejected follow-up must not change the frame")
    }

    // A Tight fill uses no inflater when the control byte requests no reset.
    // The same trailing-byte error is recoverable in that case.
    var frame = try RFBFramebuffer(width: 1, height: 1)
    try frame.applyUpdate(original)
    let before = frame.pixels
    let fill = update([rectangle(0, 0, 1, 1, 7, [0x80, 0xAB, 0xCD, 0xEF])])
    try expectError(.trailingBytes) { try frame.applyUpdate(fill + [0]) }
    try expect(frame.pixels == before, "uncompressed Tight fill rolls back")
    try frame.applyUpdate(fill)
    try expect(frame.pixels == [0x00ABCDEF], "uncompressed Tight fill remains usable")
}

struct FixtureRandom {
    var state: UInt64 = 0x2c924ec77be0c237

    mutating func next(_ limit: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 32) % UInt64(limit))
    }
}

func hostileMessageFixtures() throws {
    let seed = update([
        rectangle(0, 0, 4, 4, 0, rawPixels(Array(repeating: 0x00123456, count: 16))),
        rectangle(1, 1, 2, 2, 1, be16(0) + be16(0)),
    ])
    var random = FixtureRandom()
    for index in 0..<10_000 {
        var message = seed
        switch index % 3 {
        case 0:
            let count = random.next(seed.count + 1)
            message = Array(seed.prefix(count))
        case 1:
            let count = random.next(12) + 1
            for _ in 0..<count {
                let position = random.next(message.count)
                message[position] ^= UInt8(random.next(255) + 1)
            }
        default:
            let count = random.next(128)
            message = (0..<count).map { _ in UInt8(random.next(256)) }
        }
        var frame = try RFBFramebuffer(width: 4, height: 4)
        let before = frame.pixels
        do {
            try frame.applyUpdate(message)
            try expect(frame.pixels.count == 16, "Decoded frame size")
            try expect(frame.pixels.allSatisfy { $0 <= 0x00FFFFFF }, "RGB-only pixels")
        } catch is RFBDecodeError {
            try expect(frame.pixels == before, "Hostile packet rollback")
        }
    }
}

@main
struct DecoderTests {
    static func main() throws {
        try handshakeFixtures()
        try rawAndCopyFixtures()
        try malformedFixtures()
        try hostileMessageFixtures()
        guard CommandLine.arguments.count == 3 else {
            throw TestFailure.failed("usage: rfb-decoder-tests <handshake corpus> <update corpus>")
        }
        try handshakeTests(corpus: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        try appleAuthenticationTests()
        try zrleFixtures()
        let updateCorpus = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try tightFixtures(updates: updateCorpus)
        try compressedUpdateRollbackFixtures(updates: updateCorpus)
        print("RFB decoder, ZRLE, Tight, handshake and Screen Sharing authentication fixtures passed")
    }
}
