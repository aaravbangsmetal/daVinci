//! Frame encoder: writes into a caller buffer or a `std.Io.Writer`.
//!
//! The encoder never allocates. It refuses anything the decoder would
//! reject, so a peer is never sent a frame that closes the connection.

const std = @import("std");
const frame = @import("frame.zig");
const limits = @import("limits.zig");

const header_len = frame.header_len;
const MessageType = frame.MessageType;

/// A frame to send. The payload is opaque here; P3.2 and P3.3 define it.
pub const Outgoing = struct {
    message_type: MessageType,
    /// Only `SNAPSHOT_BEGIN` defines a flag (bit 0, prefix-only).
    flags: u8 = 0,
    stream_id: u64 = 0,
    sequence: u64 = 0,
    payload: []const u8 = &.{},
};

pub const Error = error{ UnknownType, PayloadTooLarge, NonzeroFlags } || frame.ControlHeaderError;

/// Bytes `encode` writes for a payload of this length.
pub fn encodedLen(payload_len: usize) error{PayloadTooLarge}!usize {
    if (payload_len > limits.frame_payload_max) return error.PayloadTooLarge;
    return header_len + payload_len;
}

/// The header alone, for callers that send header and payload from separate
/// buffers without copying.
pub fn encodeHeader(outgoing: Outgoing) Error![header_len]u8 {
    if (!outgoing.message_type.isKnown()) return error.UnknownType;
    if (outgoing.payload.len > outgoing.message_type.payloadLimit()) return error.PayloadTooLarge;
    try frame.validateFlags(outgoing.message_type, outgoing.flags);
    const header: frame.Header = .{
        .message_type = outgoing.message_type,
        .payload_len = @intCast(outgoing.payload.len),
        .flags = outgoing.flags,
        .stream_id = outgoing.stream_id,
        .sequence = outgoing.sequence,
    };
    try header.validateControlFields();
    var out: [header_len]u8 = undefined;
    frame.encodeHeader(header, &out);
    return out;
}

/// Writes one frame at the start of `buffer` and returns the written prefix.
/// Nothing is written on error.
pub fn encode(buffer: []u8, outgoing: Outgoing) (Error || error{NoSpaceLeft})![]u8 {
    const header = try encodeHeader(outgoing);
    const len = try encodedLen(outgoing.payload.len);
    if (buffer.len < len) return error.NoSpaceLeft;
    buffer[0..header_len].* = header;
    @memcpy(buffer[header_len..len], outgoing.payload);
    return buffer[0..len];
}

/// Validates before writing anything; a writer failure may leave a partial
/// frame behind, after which the stream is unusable.
pub fn write(writer: *std.Io.Writer, outgoing: Outgoing) (Error || std.Io.Writer.Error)!void {
    const header = try encodeHeader(outgoing);
    try writer.writeAll(&header);
    try writer.writeAll(outgoing.payload);
}

const testing = std.testing;

test "encode writes header then payload" {
    var buffer: [64]u8 = undefined;
    const bytes = try encode(&buffer, .{
        .message_type = .output,
        .stream_id = 0x0102030405060708,
        .sequence = 9,
        .payload = "abc",
    });
    const expected = [_]u8{
        3,    0,    0,    0,    19,   0,    0,    0,
        0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01,
        9,    0,    0,    0,    0,    0,    0,    0,
        'a',  'b',  'c',
    };
    try testing.expectEqualSlices(u8, &expected, bytes);
}

test "encode needs room for the whole frame" {
    var buffer: [header_len + 2]u8 = @splat(0xAA);
    try testing.expectError(error.NoSpaceLeft, encode(&buffer, .{ .message_type = .input, .payload = "abc" }));
    // Nothing is written on failure.
    for (buffer) |byte| try testing.expectEqual(@as(u8, 0xAA), byte);

    const exact = try encode(&buffer, .{ .message_type = .input, .payload = "ab" });
    try testing.expectEqual(buffer.len, exact.len);
}

test "encode rejects what the decoder would reject" {
    var buffer: [header_len]u8 = undefined;
    try testing.expectError(error.UnknownType, encode(&buffer, .{ .message_type = @fromBackingInt(@intCast(0)) }));
    try testing.expectError(error.UnknownType, encode(&buffer, .{ .message_type = @fromBackingInt(@intCast(24)) }));

    const too_big = try testing.allocator.alloc(u8, limits.frame_payload_max + 1);
    defer testing.allocator.free(too_big);
    try testing.expectError(error.PayloadTooLarge, encodeHeader(.{ .message_type = .output, .payload = too_big }));
    try testing.expectError(error.PayloadTooLarge, encodedLen(std.math.maxInt(usize)));
    const max = too_big[0..limits.frame_payload_max];
    const header = try encodeHeader(.{ .message_type = .output, .payload = max });
    try testing.expectEqual(@as(u32, limits.frame_payload_max), std.mem.readInt(u32, header[0..4], .little));
}

test "write matches encode" {
    var direct: [64]u8 = undefined;
    const outgoing: Outgoing = .{ .message_type = .event, .sequence = 77, .payload = "{}" };
    const expected = try encode(&direct, outgoing);

    var storage: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&storage);
    try write(&writer, outgoing);
    try testing.expectEqualSlices(u8, expected, writer.buffered());
}

test "write reports a full writer" {
    var storage: [header_len]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&storage);
    try testing.expectError(error.WriteFailed, write(&writer, .{ .message_type = .output, .payload = "x" }));
    try testing.expectError(error.UnknownType, write(&writer, .{ .message_type = @fromBackingInt(@intCast(200)) }));
}
