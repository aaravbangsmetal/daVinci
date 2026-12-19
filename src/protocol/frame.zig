//! Frame header and message types (docs/protocol.md, "Frame" and "Types").
//!
//! The header is decoded field by field from little-endian bytes; nothing
//! here casts a packed struct from the wire.

const std = @import("std");
const limits = @import("limits.zig");

pub const header_len = 24;

/// Wire type byte. Non-exhaustive so any received byte can be represented;
/// `isKnown` decides whether it is part of v0.
pub const MessageType = enum(u8) {
    hello = 1,
    welcome = 2,
    request = 3,
    response = 4,
    event = 5,
    snapshot_begin = 16,
    snapshot_chunk = 17,
    snapshot_end = 18,
    output = 19,
    resize = 20,
    reset = 21,
    exit = 22,
    resync = 23,
    clipboard = 24,
    input_ack = 25,
    input = 32,
    key = 33,
    mouse = 34,
    paste = 35,
    focus = 36,
    view_size = 37,
    output_ack = 38,
    _,

    pub fn isKnown(self: MessageType) bool {
        return switch (self) {
            _ => false,
            else => true,
        };
    }

    pub fn payloadLimit(self: MessageType) u32 {
        return switch (self) {
            .hello, .welcome, .request, .response, .event => limits.control_json_max,
            .clipboard => limits.clipboard_payload_max,
            else => limits.frame_payload_max,
        };
    }

    /// Every v0 type, in wire order.
    pub const all = blk: {
        const values = @typeInfo(MessageType).@"enum".field_values;
        var list: [values.len]MessageType = undefined;
        for (values, &list) |value, *slot| slot.* = @fromBackingInt(@intCast(value));
        break :blk list;
    };
};

/// `SNAPSHOT_BEGIN` bit 0: the transfer carries only the renderable prefix.
pub const snapshot_prefix_only: u8 = 0x01;

/// `SNAPSHOT_BEGIN` bit 1: snapshot chunks are gzip-compressed. The declared
/// length is always the decompressed snapshot length.
pub const snapshot_compressed: u8 = 0x02;

pub const Header = struct {
    message_type: MessageType,
    payload_len: u32,
    /// Only `SNAPSHOT_BEGIN` defines flags (bit 0 prefix-only, bit 1 gzip).
    flags: u8 = 0,
    /// Zero for control messages.
    stream_id: u64 = 0,
    /// Zero when the type carries no sequence.
    sequence: u64 = 0,

    pub fn validateControlFields(self: Header) ControlHeaderError!void {
        switch (self.message_type) {
            .request, .response => {
                if (self.stream_id != 0) return error.InvalidStreamId;
                if (self.sequence != 0) return error.InvalidSequence;
            },
            .clipboard, .output_ack => {
                if (self.stream_id == 0) return error.InvalidStreamId;
                if (self.sequence != 0) return error.InvalidSequence;
            },
            else => {},
        }
    }

    pub fn prefixOnly(self: Header) bool {
        return self.message_type == .snapshot_begin and
            self.flags & snapshot_prefix_only != 0;
    }

    pub fn compressed(self: Header) bool {
        return self.message_type == .snapshot_begin and
            self.flags & snapshot_compressed != 0;
    }
};

pub const ControlHeaderError = error{ InvalidStreamId, InvalidSequence };

/// Unknown bits are protocol violations; bits 0 and 1 belong only to
/// `SNAPSHOT_BEGIN`.
pub fn validateFlags(message_type: MessageType, flags: u8) error{NonzeroFlags}!void {
    const allowed: u8 = if (message_type == .snapshot_begin)
        snapshot_prefix_only | snapshot_compressed
    else
        0;
    if (flags & ~allowed != 0) return error.NonzeroFlags;
}

pub const HeaderError = error{
    UnknownType,
    NonzeroFlags,
    NonzeroReserved,
    PayloadTooLarge,
} || ControlHeaderError;

/// Checks run in this order, so a header with several faults always reports
/// the same error: type, flags, reserved, length, stream ID, sequence.
pub fn decodeHeader(bytes: *const [header_len]u8, max_payload: u32) HeaderError!Header {
    const payload_len = std.mem.readInt(u32, bytes[0..4], .little);
    const message_type: MessageType = @fromBackingInt(@intCast(bytes[4]));
    const flags = bytes[5];
    const reserved = std.mem.readInt(u16, bytes[6..8], .little);
    const stream_id = std.mem.readInt(u64, bytes[8..16], .little);
    const sequence = std.mem.readInt(u64, bytes[16..24], .little);

    if (!message_type.isKnown()) return error.UnknownType;
    try validateFlags(message_type, flags);
    if (reserved != 0) return error.NonzeroReserved;
    if (payload_len > @min(max_payload, message_type.payloadLimit())) return error.PayloadTooLarge;

    const header: Header = .{
        .message_type = message_type,
        .payload_len = payload_len,
        .flags = flags,
        .stream_id = stream_id,
        .sequence = sequence,
    };
    try header.validateControlFields();
    return header;
}

pub fn encodeHeader(header: Header, out: *[header_len]u8) void {
    std.mem.writeInt(u32, out[0..4], header.payload_len, .little);
    out[4] = @backingInt(header.message_type);
    out[5] = header.flags;
    std.mem.writeInt(u16, out[6..8], 0, .little);
    std.mem.writeInt(u64, out[8..16], header.stream_id, .little);
    std.mem.writeInt(u64, out[16..24], header.sequence, .little);
}

comptime {
    std.debug.assert(limits.frame_payload_max <= std.math.maxInt(u32));
}

const testing = std.testing;

test "type IDs match docs/protocol.md" {
    const expected = [_]struct { MessageType, u8 }{
        .{ .hello, 1 },           .{ .welcome, 2 },       .{ .request, 3 },
        .{ .response, 4 },        .{ .event, 5 },         .{ .snapshot_begin, 16 },
        .{ .snapshot_chunk, 17 }, .{ .snapshot_end, 18 }, .{ .output, 19 },
        .{ .resize, 20 },         .{ .reset, 21 },        .{ .exit, 22 },
        .{ .resync, 23 },         .{ .clipboard, 24 },    .{ .input_ack, 25 },
        .{ .input, 32 },          .{ .key, 33 },          .{ .mouse, 34 },
        .{ .paste, 35 },          .{ .focus, 36 },        .{ .view_size, 37 },
        .{ .output_ack, 38 },
    };
    try testing.expectEqual(expected.len, MessageType.all.len);
    for (expected, MessageType.all) |pair, listed| {
        const message_type, const id = pair;
        try testing.expectEqual(id, @backingInt(message_type));
        try testing.expectEqual(message_type, listed);
        try testing.expect(message_type.isKnown());
    }
}

test "every unlisted type byte is unknown" {
    var known: usize = 0;
    for (0..256) |byte| {
        const message_type: MessageType = @fromBackingInt(@intCast(byte));
        if (message_type.isKnown()) known += 1;
    }
    try testing.expectEqual(MessageType.all.len, known);
    const unknown = [_]u8{ 0, 6, 15, 26, 31, 39, 255 };
    for (unknown) |byte| {
        const message_type: MessageType = @fromBackingInt(@intCast(byte));
        try testing.expect(!message_type.isKnown());
    }
}

test "header layout is little-endian field by field" {
    // Spelled out by hand from docs/protocol.md, independent of encodeHeader,
    // so an encoder bug cannot regenerate itself into the expectation.
    const wire = [header_len]u8{
        0x04, 0x03, 0x02, 0x00, // payload length 0x00020304
        19, // OUTPUT
        0, // flags
        0, 0, // reserved
        0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01, // stream 0x0102030405060708
        0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11, // sequence 0x1122334455667788
    };
    const header = try decodeHeader(&wire, limits.frame_payload_max);
    try testing.expectEqual(MessageType.output, header.message_type);
    try testing.expectEqual(@as(u32, 0x00020304), header.payload_len);
    try testing.expectEqual(@as(u64, 0x0102030405060708), header.stream_id);
    try testing.expectEqual(@as(u64, 0x1122334455667788), header.sequence);

    var out: [header_len]u8 = undefined;
    encodeHeader(header, &out);
    try testing.expectEqualSlices(u8, &wire, &out);
}

test "header rejects bad fields in a fixed order" {
    var wire: [header_len]u8 = undefined;
    encodeHeader(.{ .message_type = .hello, .payload_len = 10 }, &wire);
    _ = try decodeHeader(&wire, 10);
    try testing.expectError(error.PayloadTooLarge, decodeHeader(&wire, 9));

    wire[6] = 1;
    try testing.expectError(error.NonzeroReserved, decodeHeader(&wire, 9));
    wire[6] = 0;
    wire[7] = 0x80;
    try testing.expectError(error.NonzeroReserved, decodeHeader(&wire, 10));

    wire[5] = 1;
    try testing.expectError(error.NonzeroFlags, decodeHeader(&wire, 9));

    wire[4] = 0;
    try testing.expectError(error.UnknownType, decodeHeader(&wire, 9));
    wire[4] = 26;
    try testing.expectError(error.UnknownType, decodeHeader(&wire, 9));
}

test "header length boundaries" {
    var wire: [header_len]u8 = undefined;
    encodeHeader(.{ .message_type = .output, .payload_len = 0 }, &wire);
    try testing.expectEqual(@as(u32, 0), (try decodeHeader(&wire, 0)).payload_len);

    encodeHeader(.{ .message_type = .output, .payload_len = limits.frame_payload_max }, &wire);
    _ = try decodeHeader(&wire, limits.frame_payload_max);
    encodeHeader(.{ .message_type = .output, .payload_len = limits.frame_payload_max + 1 }, &wire);
    try testing.expectError(error.PayloadTooLarge, decodeHeader(&wire, limits.frame_payload_max));
    try testing.expectError(error.PayloadTooLarge, decodeHeader(&wire, std.math.maxInt(u32)));
    encodeHeader(.{ .message_type = .output, .payload_len = std.math.maxInt(u32) }, &wire);
    try testing.expectError(error.PayloadTooLarge, decodeHeader(&wire, limits.frame_payload_max));
}
