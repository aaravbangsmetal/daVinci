//! Snapshot compression for slow links (P17.4).
//!
//! Snapshots are the only bytes that can be large enough to matter on a slow
//! link, so compression is a snapshot-transfer detail and never touches live
//! output. The codec is gzip (RFC 1952) from Zig's standard library, chosen so
//! the daemon gains no library dependency and neither endpoint has to trust a
//! peer-provided length.
//!
//! Both directions work into a caller-bounded buffer. Compression cannot grow
//! past `compressedBound`, and decompression stops at `max_output` instead of
//! trusting the compressed stream's declared size.

const std = @import("std");
const flate = std.compress.flate;
const Allocator = std.mem.Allocator;

pub const Error = error{
    CompressionFailed,
    InvalidCompressedData,
    LimitExceeded,
} || Allocator.Error;

/// Gzip's fixed header plus footer. A caller needs at least this much room.
pub const container_overhead = 18;

/// The most a gzip stream can expand incompressible input in practice. The
/// wire contract bounds the compressed payload by this and the snapshot
/// ceiling, so a peer cannot use compression as an allocation amplifier.
pub const expansion_overhead = 64 * 1024;

pub fn compressedBound(uncompressed: usize) usize {
    return std.math.add(usize, uncompressed, expansion_overhead) catch std.math.maxInt(usize);
}

/// Compress into an exactly-sized caller-owned buffer. Returns
/// `LimitExceeded` when the result does not fit `max_output`.
pub fn compress(allocator: Allocator, bytes: []const u8, max_output: usize) Error![]u8 {
    if (max_output < container_overhead) return error.LimitExceeded;

    const out = try allocator.alloc(u8, max_output);
    errdefer allocator.free(out);

    const work = try allocator.create(flate.Compress);
    defer allocator.destroy(work);
    var window: [flate.max_window_len]u8 = undefined;
    var writer = std.Io.Writer.fixed(out);
    work.* = flate.Compress.init(&writer, &window, .gzip, .fastest) catch
        return error.CompressionFailed;
    work.writer.writeAll(bytes) catch return error.LimitExceeded;
    work.finish() catch return error.LimitExceeded;

    const length = writer.buffered().len;
    return allocator.realloc(out, length);
}

/// Decompress into an exactly-sized caller-owned buffer, stopping at
/// `max_output`. A corrupt stream, wrong checksum, or a stream that expands
/// past the bound is rejected before the caller can use it.
pub fn decompress(allocator: Allocator, bytes: []const u8, max_output: usize) Error![]u8 {
    if (bytes.len < container_overhead) return error.InvalidCompressedData;
    if (max_output == 0) return error.LimitExceeded;

    const out = try allocator.alloc(u8, max_output);
    errdefer allocator.free(out);

    var input: std.Io.Reader = .fixed(bytes);
    var decoder = flate.Decompress.init(&input, .gzip, &.{});
    var writer = std.Io.Writer.fixed(out);
    const length = decoder.reader.streamRemaining(&writer) catch |err| switch (err) {
        error.WriteFailed => return error.LimitExceeded,
        else => return error.InvalidCompressedData,
    };
    if (length > max_output) return error.LimitExceeded;
    return allocator.realloc(out, length);
}

const testing = std.testing;

test "gzip round-trips a terminal-shaped payload" {
    var plain: [8192]u8 = undefined;
    for (&plain, 0..) |*byte, index| {
        const pattern = "\x1b[31mhello world\x1b[0m repeat repeat repeat\r\n";
        byte.* = pattern[index % pattern.len];
    }

    const compressed = try compress(testing.allocator, &plain, compressedBound(plain.len));
    defer testing.allocator.free(compressed);
    try testing.expect(compressed.len < plain.len);
    try testing.expect(compressed[0] == 0x1f and compressed[1] == 0x8b);

    const restored = try decompress(testing.allocator, compressed, plain.len);
    defer testing.allocator.free(restored);
    try testing.expectEqualStrings(&plain, restored);
}

test "decompression rejects corruption, truncation and a size bomb" {
    var buffer: [2048]u8 = undefined;
    const pattern = "screen bytes that compress well well well well";
    for (&buffer, 0..) |*byte, index| byte.* = pattern[index % pattern.len];
    const plain = buffer[0..];
    const compressed = try compress(testing.allocator, plain, compressedBound(plain.len));
    defer testing.allocator.free(compressed);

    try testing.expectError(error.LimitExceeded, decompress(testing.allocator, compressed, plain.len - 1));
    try testing.expectError(error.InvalidCompressedData, decompress(testing.allocator, compressed[0 .. compressed.len - 1], plain.len));

    var corrupt = try testing.allocator.dupe(u8, compressed);
    defer testing.allocator.free(corrupt);
    corrupt[compressed.len / 2] ^= 0xff;
    try testing.expectError(error.InvalidCompressedData, decompress(testing.allocator, corrupt, plain.len));

    try testing.expectError(error.InvalidCompressedData, decompress(testing.allocator, "short", plain.len));
    try testing.expectError(error.LimitExceeded, compress(testing.allocator, plain, container_overhead - 1));
}

test "compression is optional when the result would not fit" {
    var random: [4096]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x5031372e34);
    prng.random().bytes(&random);
    try testing.expectError(error.LimitExceeded, compress(testing.allocator, &random, random.len));
}

test "every compression allocation path releases its buffer" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var buffer: [1536]u8 = undefined;
            const pattern = "compress me ";
            for (&buffer, 0..) |*byte, index| byte.* = pattern[index % pattern.len];
            const plain = buffer[0..];
            const compressed = try compress(allocator, plain, compressedBound(plain.len));
            defer allocator.free(compressed);
            const restored = try decompress(allocator, compressed, plain.len);
            defer allocator.free(restored);
            try testing.expectEqualStrings(plain, restored);
        }
    }.run, .{});
}
