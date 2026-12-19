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

/// Cumulative credit return for an opted-in subscription. The header carries
/// the stream ID and a zero sequence; the payload fields are plain counters.
pub const OutputAck = struct {
    highest_sequence_applied: u64,
    total_output_bytes_consumed: u64,

    const wire_len = 16;
};

pub const Key = struct {
    action: u8,
    flags: u8,
    mods: u16,
    consumed_mods: u16,
    key: u32,
    unshifted: u32,
    text: []const u8,

    const prefix_len = 20;
    pub const text_max = std.math.maxInt(u16);

    fn decode(bytes: []const u8) DecodeError!Key {
        if (bytes.len < prefix_len) return error.InvalidLength;
        const text_len = std.mem.readInt(u16, bytes[16..18], .little);
        const text = bytes[prefix_len..];
        if (text.len != text_len) return error.InvalidLength;
        try requireZero(bytes[6..8]);
        try requireZero(bytes[18..20]);
        return .{
            .action = bytes[0],
            .flags = bytes[1],
            .mods = std.mem.readInt(u16, bytes[2..4], .little),
            .consumed_mods = std.mem.readInt(u16, bytes[4..6], .little),
            .key = std.mem.readInt(u32, bytes[8..12], .little),
            .unshifted = std.mem.readInt(u32, bytes[12..16], .little),
            .text = text,
        };
    }

    fn encode(value: Key, out: []u8) void {
        out[0] = value.action;
        out[1] = value.flags;
        std.mem.writeInt(u16, out[2..4], value.mods, .little);
        std.mem.writeInt(u16, out[4..6], value.consumed_mods, .little);
        @memset(out[6..8], 0);
        std.mem.writeInt(u32, out[8..12], value.key, .little);
        std.mem.writeInt(u32, out[12..16], value.unshifted, .little);
        std.mem.writeInt(u16, out[16..18], @intCast(value.text.len), .little);
        @memset(out[18..20], 0);
        @memcpy(out[prefix_len..], value.text);
    }
};

pub const Mouse = struct {
    action: u8,
    button: u8,
    mods: u16,
    /// Coordinates in cell-pixel space.
    x: f32,
    y: f32,

    const wire_len = 12;

    fn validate(value: Mouse) error{NonFiniteCoordinate}!void {
        if (!std.math.isFinite(value.x) or !std.math.isFinite(value.y))
            return error.NonFiniteCoordinate;
    }

    fn decode(bytes: *const [wire_len]u8) error{NonFiniteCoordinate}!Mouse {
        const value: Mouse = .{
            .action = bytes[0],
            .button = bytes[1],
            .mods = std.mem.readInt(u16, bytes[2..4], .little),
            .x = @bitCast(std.mem.readInt(u32, bytes[4..8], .little)),
            .y = @bitCast(std.mem.readInt(u32, bytes[8..12], .little)),
        };
        try value.validate();
        return value;
    }

    fn encode(value: Mouse, out: *[wire_len]u8) void {
        out[0] = value.action;
        out[1] = value.button;
        std.mem.writeInt(u16, out[2..4], value.mods, .little);
        std.mem.writeInt(u32, out[4..8], @bitCast(value.x), .little);
        std.mem.writeInt(u32, out[8..12], @bitCast(value.y), .little);
    }
};

pub const Paste = struct {
    paste_id: u32,
    last: bool,
    bytes: []const u8,

    const prefix_len = 8;
    pub const bytes_max = limits.frame_payload_max - prefix_len;

    fn decode(bytes: []const u8) DecodeError!Paste {
        if (bytes.len < prefix_len) return error.InvalidLength;
        try requireZero(bytes[5..8]);
        return .{
            .paste_id = std.mem.readInt(u32, bytes[0..4], .little),
            .last = try readBool(bytes[4]),
            .bytes = bytes[prefix_len..],
        };
    }

    fn encode(value: Paste, out: []u8) void {
        std.mem.writeInt(u32, out[0..4], value.paste_id, .little);
        out[4] = @intFromBool(value.last);
        @memset(out[5..8], 0);
        @memcpy(out[prefix_len..], value.bytes);
    }
};

/// A program's clipboard write (OSC 52 or the Kitty clipboard protocol), sent
/// only to the opted-in view that last sent input. Mime types and data are
/// untrusted program bytes: never log them or treat them as a command.
///
/// Wire: `u8 location, u8 count, u16 zero`, then per part
/// `u16 mime_len, u16 zero, u32 data_len, mime, data`.
pub const Clipboard = struct {
    pub const Location = enum(u8) { standard = 0, selection = 1, primary = 2 };
    pub const Part = struct { mime: []const u8, data: []const u8 };

    /// The engine-side bounds; a frame outside them is refused, never cut.
    pub const parts_max = limits.clipboard_parts_max;
    pub const mime_max = limits.clipboard_mime_max;
    /// Mime and data bytes summed across every part.
    pub const bytes_max = limits.clipboard_bytes_max;
    pub const wire_max = limits.clipboard_payload_max;
    const prefix_len = 4;
    const part_prefix_len = 8;

    location: Location,
    count: u8 = 0,
    items: [parts_max]Part = @splat(.{ .mime = "", .data = "" }),

    /// No parts means the program cleared the clipboard.
    pub fn init(location: Location, values: []const Part) error{InvalidClipboard}!Clipboard {
        if (values.len > parts_max) return error.InvalidClipboard;
        var value: Clipboard = .{ .location = location, .count = @intCast(values.len) };
        @memcpy(value.items[0..values.len], values);
        try value.validate();
        return value;
    }

    pub fn parts(self: *const Clipboard) []const Part {
        return self.items[0..self.count];
    }

    fn validate(self: Clipboard) error{InvalidClipboard}!void {
        if (self.count > parts_max) return error.InvalidClipboard;
        var total: usize = 0;
        for (self.items[0..self.count]) |part| {
            if (part.mime.len == 0 or part.mime.len > mime_max) return error.InvalidClipboard;
            for (part.mime) |byte| {
                if (byte < 0x20 or byte > 0x7e) return error.InvalidClipboard;
            }
            if (part.data.len > bytes_max) return error.InvalidClipboard;
            const size = part.mime.len + part.data.len;
            if (size > bytes_max - total) return error.InvalidClipboard;
            total += size;
        }
    }

    fn wireLen(self: Clipboard) usize {
        var len: usize = prefix_len;
        for (self.items[0..self.count]) |part| len += part_prefix_len + part.mime.len + part.data.len;
        return len;
    }

    fn encode(self: Clipboard, out: []u8) void {
        out[0] = @backingInt(self.location);
        out[1] = self.count;
        @memset(out[2..4], 0);
        var offset: usize = prefix_len;
        for (self.items[0..self.count]) |part| {
            std.mem.writeInt(u16, out[offset..][0..2], @intCast(part.mime.len), .little);
            @memset(out[offset + 2 ..][0..2], 0);
            std.mem.writeInt(u32, out[offset + 4 ..][0..4], @intCast(part.data.len), .little);
            offset += part_prefix_len;
            @memcpy(out[offset..][0..part.mime.len], part.mime);
            offset += part.mime.len;
            @memcpy(out[offset..][0..part.data.len], part.data);
            offset += part.data.len;
        }
    }

    /// Parts borrow `bytes`. Every length is checked before it is used, and
    /// trailing bytes are a violation rather than ignored.
    fn decode(bytes: []const u8) DecodeError!Clipboard {
        if (bytes.len > wire_max) return error.PayloadTooLarge;
        if (bytes.len < prefix_len) return error.InvalidLength;
        try requireZero(bytes[2..4]);
        const location: Location = switch (bytes[0]) {
            0 => .standard,
            1 => .selection,
            2 => .primary,
            else => return error.InvalidClipboard,
        };
        const count = bytes[1];
        if (count > parts_max) return error.InvalidClipboard;
        var value: Clipboard = .{ .location = location, .count = count };
        var offset: usize = prefix_len;
        for (value.items[0..count]) |*part| {
            if (bytes.len - offset < part_prefix_len) return error.InvalidLength;
            const mime_len = std.mem.readInt(u16, bytes[offset..][0..2], .little);
            try requireZero(bytes[offset + 2 ..][0..2]);
            const data_len = std.mem.readInt(u32, bytes[offset + 4 ..][0..4], .little);
            offset += part_prefix_len;
            if (mime_len > mime_max or data_len > bytes_max) return error.InvalidClipboard;
            if (bytes.len - offset < @as(usize, mime_len) + data_len) return error.InvalidLength;
            part.* = .{
                .mime = bytes[offset..][0..mime_len],
                .data = bytes[offset + mime_len ..][0..data_len],
            };
            offset += @as(usize, mime_len) + data_len;
        }
        if (offset != bytes.len) return error.InvalidLength;
        try value.validate();
        return value;
    }
};

pub const Payload = union(enum) {
    snapshot_begin: SnapshotBegin,
    resize: Size,
    reset: u32,
    exit: Exit,
    resync: u32,
    clipboard: Clipboard,
    input_ack: u64,
    output_ack: OutputAck,
    key: Key,
    mouse: Mouse,
    paste: Paste,
    focus: bool,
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
    InvalidBoolean,
    NonFiniteCoordinate,
    InvalidClipboard,
};

const ValidationError = error{ InvalidSize, PayloadTooLarge, NonFiniteCoordinate, InvalidClipboard };

pub const EncodeError = ValidationError || error{NoSpaceLeft};

pub fn encodedLen(payload: Payload) ValidationError!usize {
    return switch (payload) {
        .snapshot_begin => |value| blk: {
            try value.size.validate();
            break :blk 20;
        },
        .resize, .view_size => |size| blk: {
            try size.validate();
            break :blk Size.wire_len;
        },
        .reset, .resync, .focus => 4,
        .exit, .input_ack => 8,
        .clipboard => |value| blk: {
            try value.validate();
            break :blk value.wireLen();
        },
        .output_ack => OutputAck.wire_len,
        .key => |value| blk: {
            if (value.text.len > Key.text_max) return error.PayloadTooLarge;
            break :blk Key.prefix_len + value.text.len;
        },
        .mouse => |value| blk: {
            try value.validate();
            break :blk Mouse.wire_len;
        },
        .paste => |value| blk: {
            if (value.bytes.len > Paste.bytes_max) return error.PayloadTooLarge;
            break :blk Paste.prefix_len + value.bytes.len;
        },
    };
}

/// Writes only the payload and returns the written prefix. No bytes are
/// written on error. Key text and paste bytes must not overlap the output.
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
        .clipboard => |value| value.encode(out),
        .input_ack => |last| std.mem.writeInt(u64, out[0..8], last, .little),
        .output_ack => |value| {
            std.mem.writeInt(u64, out[0..8], value.highest_sequence_applied, .little);
            std.mem.writeInt(u64, out[8..16], value.total_output_bytes_consumed, .little);
        },
        .key => |value| value.encode(out),
        .mouse => |value| value.encode(out[0..Mouse.wire_len]),
        .paste => |value| value.encode(out),
        .focus => |focused| {
            out[0] = @intFromBool(focused);
            @memset(out[1..4], 0);
        },
    }

    return out;
}

/// Decodes a complete frame payload. The frame layer enforces any lower
/// negotiated frame limit. Key text and paste bytes borrow the input buffer.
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
        .clipboard => .{ .clipboard = try Clipboard.decode(bytes) },
        .input_ack => blk: {
            if (bytes.len != 8) return error.InvalidLength;
            break :blk .{ .input_ack = std.mem.readInt(u64, bytes[0..8], .little) };
        },
        .output_ack => blk: {
            if (bytes.len != OutputAck.wire_len) return error.InvalidLength;
            break :blk .{ .output_ack = .{
                .highest_sequence_applied = std.mem.readInt(u64, bytes[0..8], .little),
                .total_output_bytes_consumed = std.mem.readInt(u64, bytes[8..16], .little),
            } };
        },
        .key => .{ .key = try Key.decode(bytes) },
        .mouse => blk: {
            if (bytes.len != Mouse.wire_len) return error.InvalidLength;
            break :blk .{ .mouse = try Mouse.decode(bytes[0..Mouse.wire_len]) };
        },
        .paste => .{ .paste = try Paste.decode(bytes) },
        .focus => blk: {
            if (bytes.len != 4) return error.InvalidLength;
            try requireZero(bytes[1..4]);
            break :blk .{ .focus = try readBool(bytes[0]) };
        },
        else => error.UnsupportedType,
    };
}

fn readBool(byte: u8) error{InvalidBoolean}!bool {
    return switch (byte) {
        0 => false,
        1 => true,
        else => error.InvalidBoolean,
    };
}

fn requireZero(bytes: []const u8) error{NonzeroPadding}!void {
    for (bytes) |byte| {
        if (byte != 0) return error.NonzeroPadding;
    }
}
