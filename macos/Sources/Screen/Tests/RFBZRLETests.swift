import Foundation

// Updates below were built with Python's zlib: one compressor shared by every
// ZRLE rectangle and both updates, each rectangle ending on a sync flush, as a
// server sends them. Expected frames are FNV-1a 64 over little-endian pixels.

let zrleFirstUpdate = hexJoined([
    "000000020000000000460040000000100000002e789c6a305612fcaf9316eac2",
    "30b3a3fcdffbb3abff33303331fe4702f7991918fe83218344c2c04200000000",
    "ffff00000040004600020000001000000044003a00c5ff841010102020203030",
    "30404040008101823b03813f003947f370e5f3a783f4de21f515c0f54c5ef683",
    "fcf6ba9af7f138f828d7f85f75f99613fa000000ffff",
])

let zrleSecondUpdate = hexJoined([
    "00000003000a000a00140014000000100000001662e2e1e6faf3f75f6868c0aa",
    "550bc82301000000ffff0028000500090003000000100000000a62acc98e0200",
    "0000ffff00010001000500050000001000000025626564606062606066606061",
    "6008331162723430501110667270345050116600000000ffff",
])

let zrleFirstFrameHash: UInt64 = 0xd8223038c56bc101
let zrleSecondFrameHash: UInt64 = 0xbdec476497a57fa2

let zrleMalformed: [(String, RFBDecodeError, [UInt8])] = [
    ("an unused subencoding (17)", .invalidCompressedData, hexBytes("0000000100000000000400040000001000000009789c1204000000ffff")),
    ("the unused subencoding 129", .invalidCompressedData, hexBytes("0000000100000000000400040000001000000009789c6a04000000ffff")),
    ("a palette RLE index past the palette", .invalidCompressedData, hexBytes("0000000100000000000400040000001000000010789c6a6264606062606005000000ffff")),
    ("a packed index past the palette", .invalidCompressedData, hexBytes("0000000100000000000400040000001000000017789c62666460606260606660f8ffffff7f00000000ffff")),
    ("a run longer than the tile", .invalidCompressedData, hexBytes("000000010000000000040004000000100000000d789c6a6064601000000000ffff")),
    ("inflated bytes after the last tile", .trailingBytes, hexBytes("000000010000000000040004000000100000000d789c626467606000000000ffff")),
    ("a raw tile that stops early", .truncated, hexBytes("000000010000000000040004000000100000000e789c62606460c08300000000ffff")),
    ("a zlib header with a bad check value", .invalidCompressedData, hexBytes("000000010000000000040004000000100000000c789d6264676000000000ffff")),
    ("a 1x1 rectangle that inflates to a megabyte", .limitExceeded, hexBytes("00000001000000000001000100000010000003df78daecc101010000008220ffaf6e4840010000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000af060000ffff")),
]

func frameHash(_ pixels: [UInt32]) -> UInt64 {
    var hash: UInt64 = 0xcbf29ce484222325
    for pixel in pixels {
        for shift in stride(from: 0, to: 32, by: 8) {
            hash ^= UInt64((pixel >> UInt32(shift)) & 0xFF)
            hash = hash &* 0x100000001b3
        }
    }
    return hash
}

func zrleFixtures() throws {
    // 70x66 gives full, right-edge, bottom-edge and corner tiles. The first
    // update uses plain RLE with runs past 255, a 2-bit packed palette,
    // palette RLE and raw; the second, on the same stream, 1-bit and 4-bit
    // packed palettes and a solid tile.
    var frame = try RFBFramebuffer(width: 70, height: 66)
    try frame.applyUpdate(zrleFirstUpdate)
    try expect(frameHash(frame.pixels) == zrleFirstFrameHash, "first ZRLE update matches Python")
    try frame.applyUpdate(zrleSecondUpdate)
    try expect(frameHash(frame.pixels) == zrleSecondFrameHash, "the zlib stream continues across updates")
    let samples: [(Int, UInt32)] = [
        (0, 1122867), (300, 1122867), (65, 65280), (64 * 70 + 3, 3158064),
        (65 * 70 + 69, 16389014), (10 * 70 + 10, 658188), (5 * 70 + 40, 5925756), (1 * 70 + 1, 1),
    ]
    for (index, pixel) in samples {
        try expect(frame.pixels[index] == pixel, "ZRLE pixel \(index)")
    }

    // The second update alone cannot decode: its zlib data continues a stream
    // this framebuffer never saw, so it has no header.
    var fresh = try RFBFramebuffer(width: 70, height: 66)
    let blank = fresh.pixels
    do {
        try fresh.applyUpdate(zrleSecondUpdate)
        throw TestFailure.failed("a mid-stream update must not decode on a new stream")
    } catch is RFBDecodeError {
        try expect(fresh.pixels == blank, "a failed ZRLE update keeps the old frame")
    }

    for (label, expected, message) in zrleMalformed {
        var candidate = try RFBFramebuffer(width: 4, height: 4)
        let before = candidate.pixels
        try expectError(expected) { try candidate.applyUpdate(message) }
        try expect(candidate.pixels == before, "\(label): old frame kept")
        // The zlib stream may be part-way through, so nothing more decodes.
        try expectError(.unexpectedMessage) {
            try candidate.applyUpdate(update([rectangle(0, 0, 1, 1, 0, rawPixels([1]))]))
        }
    }

    // A raw or CopyRect failure never touches the stream and is recoverable.
    var recoverable = try RFBFramebuffer(width: 4, height: 4)
    try expectError(.invalidRectangle) {
        try recoverable.applyUpdate(update([rectangle(3, 3, 2, 2, 0, rawPixels([1, 2, 3, 4]))]))
    }
    try recoverable.applyUpdate(update([rectangle(0, 0, 1, 1, 0, rawPixels([0x00ABCDEF]))]))
    try expect(recoverable.pixels[0] == 0x00ABCDEF, "a raw failure does not poison the decoder")

    // Seeded corruption of a valid ZRLE update fails cleanly with the old
    // frame kept, or decodes to RGB-only pixels.
    var random = FixtureRandom()
    for _ in 0..<2_000 {
        var message = zrleFirstUpdate
        for _ in 0..<(random.next(4) + 1) {
            let position = random.next(message.count)
            message[position] ^= UInt8(random.next(255) + 1)
        }
        var candidate = try RFBFramebuffer(width: 70, height: 66)
        let before = candidate.pixels
        do {
            try candidate.applyUpdate(message)
            try expect(candidate.pixels.allSatisfy { $0 <= 0x00FFFFFF }, "RGB-only ZRLE pixels")
        } catch is RFBDecodeError {
            try expect(candidate.pixels == before, "hostile ZRLE rollback")
        }
    }
}
