import Foundation

// tight-first.hex and tight-second.hex in tests/fuzz/corpus/rfb-updates were
// built with Python's zlib, one compressor per Tight stream shared by both
// updates, each rectangle ending on a sync flush. Expected frames are
// FNV-1a 64 over little-endian pixels, as in the ZRLE fixtures.

let tightFirstFrameHash: UInt64 = 0xa9e13a376e57fe8f
let tightSecondFrameHash: UInt64 = 0x81d369550c7cb25f

/// Label, error, whether the failure touched a zlib stream, message.
let tightMalformed: [(String, RFBDecodeError, Bool, [UInt8])] = [
    ("a JPEG rectangle", .unsupportedEncoding, false, hexBytes("0000000100000000000400040000000790056162636465")),
    ("compression type 10", .invalidCompressedData, false, hexBytes("00000001000000000004000400000007a0")),
    ("filter id 3", .invalidCompressedData, false, hexBytes("000000010000000000040004000000074003")),
    ("a palette index past the palette", .invalidCompressedData, false, hexBytes("0000000100000000000200020000000740010200000100000200000300010205")),
    ("a zero compact length", .invalidCompressedData, false, hexBytes("000000010000000000040004000000070000")),
    ("a fill colour that stops early", .truncated, false, hexBytes("00000001000000000004000400000007800102")),
    ("zlib data one byte short of the rectangle", .invalidCompressedData, true, hexBytes("00000001000000000004000400000007000c789c6264240900000000ffff")),
    ("zlib data that inflates past the rectangle", .limitExceeded, true, hexBytes("000000010000000000040004000000070011789c62641c05a360140c7700000000ffff")),
]

func tightFixtures(updates: URL) throws {
    // The first update: a fill, copy-filter data compressed on stream 0, a
    // 9-byte copy sent raw, an explicit copy filter id, 1-bit and 8-bit
    // palettes on streams 1 and 2, and gradient data on stream 3. The second
    // continues stream 0, resets stream 1 (new zlib header) and sends 19,200
    // bytes, which needs a three-byte compact length.
    var frame = try RFBFramebuffer(width: 100, height: 100)
    try frame.applyUpdate(try corpusBytes(updates, "tight-first"))
    try expect(frameHash(frame.pixels) == tightFirstFrameHash, "first Tight update matches Python")
    try frame.applyUpdate(try corpusBytes(updates, "tight-second"))
    try expect(frameHash(frame.pixels) == tightSecondFrameHash, "Tight streams continue and reset")
    let samples: [(Int, UInt32)] = [
        (0, 3368601), (2 * 100 + 2, 7589669), (50 * 100 + 50, 15944716), (2 * 100 + 12, 16711680),
        (10 * 100, 1), (10 * 100 + 20, 15360), (17 * 100 + 31, 12017126),
        (30 * 100 + 40, 15255437), (99 * 100 + 99, 3368601), (94 * 100 + 89, 15600541),
    ]
    for (index, pixel) in samples {
        try expect(frame.pixels[index] == pixel, "Tight pixel \(index)")
    }

    var lengths = RFBReader([0x05, 0xC8, 0x01, 0xA0, 0x9C, 0x01, 0xFF, 0xFF, 0xFF])
    try expect(try RFBTight.compactLength(&lengths) == 5, "one-byte compact length")
    try expect(try RFBTight.compactLength(&lengths) == 200, "two-byte compact length")
    try expect(try RFBTight.compactLength(&lengths) == 20_000, "three-byte compact length")
    try expect(try RFBTight.compactLength(&lengths) == (1 << 22) - 1, "largest compact length")

    for (label, expected, poisons, message) in tightMalformed {
        var candidate = try RFBFramebuffer(width: 4, height: 4)
        let before = candidate.pixels
        try expectError(expected) { try candidate.applyUpdate(message) }
        try expect(candidate.pixels == before, "\(label): old frame kept")
        let next = update([rectangle(0, 0, 1, 1, 0, rawPixels([0x00010203]))])
        if poisons {
            try expectError(.unexpectedMessage) { try candidate.applyUpdate(next) }
        } else {
            try candidate.applyUpdate(next)
            try expect(candidate.pixels[0] == 0x00010203, "\(label): decoder still usable")
        }
    }

    var random = FixtureRandom()
    let seed = try corpusBytes(updates, "tight-first")
    for _ in 0..<2_000 {
        var message = seed
        for _ in 0..<(random.next(4) + 1) {
            let position = random.next(message.count)
            message[position] ^= UInt8(random.next(255) + 1)
        }
        var candidate = try RFBFramebuffer(width: 100, height: 100)
        let before = candidate.pixels
        do {
            try candidate.applyUpdate(message)
            try expect(candidate.pixels.allSatisfy { $0 <= 0x00FFFFFF }, "RGB-only Tight pixels")
        } catch is RFBDecodeError {
            try expect(candidate.pixels == before, "hostile Tight rollback")
        }
    }
}
