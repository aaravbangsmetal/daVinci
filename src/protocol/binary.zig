//! P3.2 payloads. Frame headers and sequence tracking belong to the caller.

const std = @import("std");
const frame = @import("frame.zig");
const limits = @import("limits.zig");

pub const Size = struct {
    cols: u16,
    rows: u16,
    cell_w: u16,
    cell_h: u16,

    const wire_len = 8;

    fn validate(size: Size) error{InvalidSize}!void {
        if (size.cols < limits.columns_min or size.cols > limits.columns_max or
            size.rows < limits.rows_min or size.rows > limits.rows_max)
            return error.InvalidSize;
    }

    fn decode(bytes: *const [wire_len]u8) error{InvalidSize}!Size {
        const size: Size = .{
            .cols = std.mem.readInt(u16, bytes[0..2], .little),
            .rows = std.mem.readInt(u16, bytes[2..4], .little),
            .cell_w = std.mem.readInt(u16, bytes[4..6], .little),
            .cell_h = std.mem.readInt(u16, bytes[6..8], .little),
        };
        try size.validate();
        return size;
    }

    fn encode(size: Size, out: *[wire_len]u8) void {
        std.mem.writeInt(u16, out[0..2], size.cols, .little);
        std.mem.writeInt(u16, out[2..4], size.rows, .little);
        std.mem.writeInt(u16, out[4..6], size.cell_w, .little);
        std.mem.writeInt(u16, out[6..8], size.cell_h, .little);
    }
};

pub const SnapshotBegin = struct {
    epoch: u32,
    size: Size,
    /// Total snapshot length across frames. The receiver enforces its
    /// snapshot budget before allocating or restoring.
    length: u64,
};

pub const Exit = struct {
    kind: Kind,
    code: i32,

    pub const Kind = enum(u8) { exit = 0, signal = 1 };
};

pub const Payload = union(enum) {
    snapshot_begin: SnapshotBegin,
    resize: Size,
    reset: u32,
    exit: Exit,
    resync: u32,
    input_ack: u64,
    view_size: Size,

    pub fn messageType(payload: Payload) frame.MessageType {
        return switch (payload) {
            inline else => |_, tag| @field(frame.MessageType, @tagName(tag)),
        };
    }
};

pub const DecodeError = error{
    UnsupportedType,
    PayloadTooLarge,
    InvalidLength,
    InvalidSize,
    NonzeroPadding,
    InvalidExitKind,
};

pub const EncodeError = error{ InvalidSize, NoSpaceLeft };

pub fn encodedLen(payload: Payload) error{InvalidSize}!usize {
    return switch (payload) {
        .snapshot_begin => |value| blk: {
            try value.size.validate();
            break :blk 20;
        },
        .resize, .view_size => |size| blk: {
            try size.validate();
            break :blk Size.wire_len;
        },
        .reset, .resync => 4,
        .exit, .input_ack => 8,
    };
}

/// Writes only the payload and returns the written prefix. No bytes are
/// written on error.
pub fn encode(buffer: []u8, payload: Payload) EncodeError![]u8 {
    const len = try encodedLen(payload);
    if (buffer.len < len) return error.NoSpaceLeft;
    const out = buffer[0..len];

    switch (payload) {
        .snapshot_begin => |value| {
            std.mem.writeInt(u32, out[0..4], value.epoch, .little);
            value.size.encode(out[4..12]);
            std.mem.writeInt(u64, out[12..20], value.length, .little);
        },
        .resize, .view_size => |size| size.encode(out[0..Size.wire_len]),
        .reset, .resync => |reason| std.mem.writeInt(u32, out[0..4], reason, .little),
        .exit => |value| {
            out[0] = @backingInt(value.kind);
            @memset(out[1..4], 0);
            std.mem.writeInt(i32, out[4..8], value.code, .little);
        },
        .input_ack => |last| std.mem.writeInt(u64, out[0..8], last, .little),
    }

    return out;
}

/// Decodes a complete frame payload. The frame layer enforces any lower
/// negotiated frame limit.
pub fn decode(message_type: frame.MessageType, bytes: []const u8) DecodeError!Payload {
    if (bytes.len > limits.frame_payload_max) return error.PayloadTooLarge;

    return switch (message_type) {
        .snapshot_begin => blk: {
            if (bytes.len != 20) return error.InvalidLength;
            break :blk .{ .snapshot_begin = .{
                .epoch = std.mem.readInt(u32, bytes[0..4], .little),
                .size = try Size.decode(bytes[4..12]),
                .length = std.mem.readInt(u64, bytes[12..20], .little),
            } };
        },
        .resize, .view_size => {
            if (bytes.len != Size.wire_len) return error.InvalidLength;
            const size = try Size.decode(bytes[0..Size.wire_len]);
            return if (message_type == .resize) .{ .resize = size } else .{ .view_size = size };
        },
        .reset, .resync => {
            if (bytes.len != 4) return error.InvalidLength;
            const reason = std.mem.readInt(u32, bytes[0..4], .little);
            return if (message_type == .reset) .{ .reset = reason } else .{ .resync = reason };
        },
        .exit => blk: {
            if (bytes.len != 8) return error.InvalidLength;
            try requireZero(bytes[1..4]);
            const kind: Exit.Kind = switch (bytes[0]) {
                0 => .exit,
                1 => .signal,
                else => return error.InvalidExitKind,
            };
            break :blk .{ .exit = .{ .kind = kind, .code = std.mem.readInt(i32, bytes[4..8], .little) } };
        },
        .input_ack => blk: {
            if (bytes.len != 8) return error.InvalidLength;
            break :blk .{ .input_ack = std.mem.readInt(u64, bytes[0..8], .little) };
        },
        else => error.UnsupportedType,
    };
}

fn requireZero(bytes: []const u8) error{NonzeroPadding}!void {
    for (bytes) |byte| {
        if (byte != 0) return error.NonzeroPadding;
    }
}
