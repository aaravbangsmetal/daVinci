const std = @import("std");
const protocol = @import("root.zig");
const binary = protocol.binary;
const testing = std.testing;

const Vector = struct {
    value: binary.Payload,
    bytes: []const u8,
};

const min_size: binary.Size = .{ .cols = 2, .rows = 1, .cell_w = 0, .cell_h = 0 };
const max_size: binary.Size = .{ .cols = 2000, .rows = 1000, .cell_w = 65535, .cell_h = 65535 };
const min_size_bytes = "\x02\x00\x01\x00\x00\x00\x00\x00";
const max_size_bytes = "\xd0\x07\xe8\x03\xff\xff\xff\xff";
const mouse_min = -std.math.floatMax(f32);
const mouse_max = std.math.floatMax(f32);
const zeros4 = "\x00\x00\x00\x00";
const zero_key_prefix = zeros4 ++ zeros4 ++ zeros4 ++ zeros4 ++ zeros4;
const key_sample_bytes = "\x02\x04\x08\x06\x0c\x0a\x00\x00\x04\x03\x02\x01\x08\x07\x06\x05\x03\x00\x00\x00\xc3\xa9!";
const clipboard_sample_bytes = "\x01\x01\x00\x00\x0a\x00\x00\x00\x02\x00\x00\x00text/plainhi";
const ones4 = "\xff\xff\xff\xff";

fn clipboardValue(location: binary.Clipboard.Location, parts: []const binary.Clipboard.Part) binary.Clipboard {
    return binary.Clipboard.init(location, parts) catch unreachable;
}

const minimum = [_]Vector{
    .{ .value = .{ .snapshot_begin = .{ .epoch = 0, .size = min_size, .length = 0 } }, .bytes = zeros4 ++ min_size_bytes ++ zeros4 ++ zeros4 },
    .{ .value = .{ .resize = min_size }, .bytes = min_size_bytes },
    .{ .value = .{ .reset = 0 }, .bytes = zeros4 },
    .{ .value = .{ .resync = 0 }, .bytes = zeros4 },
    .{ .value = .{ .clipboard = clipboardValue(.standard, &.{}) }, .bytes = zeros4 },
    .{ .value = .{ .exit = .{ .kind = .exit, .code = -2147483648 } }, .bytes = zeros4 ++ "\x00\x00\x00\x80" },
    .{ .value = .{ .input_ack = 0 }, .bytes = zeros4 ++ zeros4 },
    .{ .value = .{ .output_ack = .{ .highest_sequence_applied = 0, .total_output_bytes_consumed = 0 } }, .bytes = zeros4 ++ zeros4 ++ zeros4 ++ zeros4 },
    .{ .value = .{ .key = .{
        .action = 0,
        .flags = 0,
        .mods = 0,
        .consumed_mods = 0,
        .key = 0,
        .unshifted = 0,
        .text = "",
    } }, .bytes = zero_key_prefix },
    .{ .value = .{ .mouse = .{ .action = 0, .button = 0, .mods = 0, .x = mouse_min, .y = mouse_min } }, .bytes = zeros4 ++ "\xff\xff\x7f\xff\xff\xff\x7f\xff" },
    .{ .value = .{ .paste = .{ .paste_id = 0, .last = false, .bytes = "" } }, .bytes = zeros4 ++ zeros4 },
    .{ .value = .{ .focus = false }, .bytes = zeros4 },
    .{ .value = .{ .view_size = min_size }, .bytes = min_size_bytes },
};

const maximum = [_]Vector{
    .{ .value = .{ .snapshot_begin = .{ .epoch = 0xffffffff, .size = max_size, .length = 0xffffffffffffffff } }, .bytes = ones4 ++ max_size_bytes ++ ones4 ++ ones4 },
    .{ .value = .{ .resize = max_size }, .bytes = max_size_bytes },
    .{ .value = .{ .reset = 0xffffffff }, .bytes = ones4 },
    .{ .value = .{ .resync = 0xffffffff }, .bytes = ones4 },
    .{ .value = .{ .clipboard = clipboardValue(.primary, &.{}) }, .bytes = "\x02\x00\x00\x00" },
    .{ .value = .{ .exit = .{ .kind = .signal, .code = 2147483647 } }, .bytes = "\x01\x00\x00\x00\xff\xff\xff\x7f" },
    .{ .value = .{ .input_ack = 0xffffffffffffffff }, .bytes = ones4 ++ ones4 },
    .{ .value = .{ .output_ack = .{ .highest_sequence_applied = 0xffffffffffffffff, .total_output_bytes_consumed = 0xffffffffffffffff } }, .bytes = ones4 ++ ones4 ++ ones4 ++ ones4 },
    .{ .value = .{ .mouse = .{ .action = 255, .button = 255, .mods = 65535, .x = mouse_max, .y = mouse_max } }, .bytes = ones4 ++ "\xff\xff\x7f\x7f\xff\xff\x7f\x7f" },
    .{ .value = .{ .focus = true }, .bytes = "\x01\x00\x00\x00" },
    .{ .value = .{ .view_size = max_size }, .bytes = max_size_bytes },
};

const mixed = [_]Vector{
    .{ .value = .{ .snapshot_begin = .{
        .epoch = 0x12345678,
        .size = .{ .cols = 258, .rows = 772, .cell_w = 0x0506, .cell_h = 0x0708 },
        .length = 0x0123456789abcdef,
    } }, .bytes = "\x78\x56\x34\x12\x02\x01\x04\x03\x06\x05\x08\x07\xef\xcd\xab\x89\x67\x45\x23\x01" },
    .{ .value = .{ .reset = 0xfedcba98 }, .bytes = "\x98\xba\xdc\xfe" },
    .{ .value = .{ .exit = .{ .kind = .exit, .code = -7 } }, .bytes = zeros4 ++ "\xf9\xff\xff\xff" },
    .{ .value = .{ .input_ack = 0x1122334455667788 }, .bytes = "\x88\x77\x66\x55\x44\x33\x22\x11" },
    .{ .value = .{ .output_ack = .{
        .highest_sequence_applied = 0x0123456789abcdef,
        .total_output_bytes_consumed = 0xfedcba9876543210,
    } }, .bytes = "\xef\xcd\xab\x89\x67\x45\x23\x01\x10\x32\x54\x76\x98\xba\xdc\xfe" },
    .{ .value = .{ .key = .{
        .action = 2,
        .flags = 4,
        .mods = 0x0608,
        .consumed_mods = 0x0a0c,
        .key = 0x01020304,
        .unshifted = 0x05060708,
        .text = "é!",
    } }, .bytes = key_sample_bytes },
    .{ .value = .{ .mouse = .{ .action = 1, .button = 2, .mods = 0x3344, .x = 1.5, .y = -2.25 } }, .bytes = "\x01\x02\x44\x33\x00\x00\xc0\x3f\x00\x00\x10\xc0" },
    .{ .value = .{ .mouse = .{ .action = 0, .button = 0, .mods = 0, .x = -0.0, .y = 0.0 } }, .bytes = zeros4 ++ "\x00\x00\x00\x80" ++ zeros4 },
    .{ .value = .{ .paste = .{ .paste_id = 0x01020304, .last = true, .bytes = "\x00abc\xff" } }, .bytes = "\x04\x03\x02\x01\x01\x00\x00\x00\x00abc\xff" },
    .{ .value = .{ .clipboard = clipboardValue(.selection, &.{.{ .mime = "text/plain", .data = "hi" }}) }, .bytes = clipboard_sample_bytes },
};

test "binary payloads match independent minimum, maximum and mixed wire vectors" {
    const buffer = try testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer testing.allocator.free(buffer);
    for (minimum ++ maximum ++ mixed) |vector| {
        try expectVector(vector, buffer);
    }

    const fixture = try testing.allocator.alloc(u8, 1024 * 1024);
    defer testing.allocator.free(fixture);
    const key_prefix = ones4 ++ "\xff\xff\x00\x00" ++ ones4 ++ ones4 ++ "\xff\xff\x00\x00";
    const key_wire = fixture[0 .. key_prefix.len + 65535];
    @memcpy(key_wire[0..key_prefix.len], key_prefix);
    const text = key_wire[key_prefix.len..];
    @memset(text, 'k');
    try expectVector(.{ .value = .{ .key = .{
        .action = 255,
        .flags = 255,
        .mods = 65535,
        .consumed_mods = 65535,
        .key = 0xffffffff,
        .unshifted = 0xffffffff,
        .text = text,
    } }, .bytes = key_wire }, buffer);

    fixture[0..8].* = (ones4 ++ "\x01\x00\x00\x00").*;
    @memset(fixture[8..], 'p');
    try expectVector(.{
        .value = .{ .paste = .{ .paste_id = 0xffffffff, .last = true, .bytes = fixture[8..] } },
        .bytes = fixture,
    }, buffer);
}

fn expectVector(vector: Vector, buffer: []u8) !void {
    const message_type = vector.value.messageType();
    const actual = try binary.decode(message_type, vector.bytes);
    try testing.expectEqualDeep(vector.value, actual);
    try testing.expectEqual(vector.bytes.len, try binary.encodedLen(vector.value));

    const len = vector.bytes.len;
    @memset(buffer[0 .. len + 1], 0xaa);
    try testing.expectError(error.NoSpaceLeft, binary.encode(buffer[0 .. len - 1], vector.value));
    try testing.expectEqual(@as(?usize, null), std.mem.indexOfNone(u8, buffer[0..len], &.{0xaa}));
    try testing.expectEqualSlices(u8, vector.bytes, try binary.encode(buffer, vector.value));
    try testing.expectEqual(@as(u8, 0xaa), buffer[len]);
    // Re-encoding a decoded vector checks distinctions such as the sign bit of zero.
    try testing.expectEqualSlices(u8, vector.bytes, try binary.encode(buffer, actual));
}

test "binary decode rejects missing and unexpected bytes" {
    for (minimum) |vector| {
        const message_type = vector.value.messageType();
        for (0..vector.bytes.len) |length| {
            try testing.expectError(error.InvalidLength, binary.decode(message_type, vector.bytes[0..length]));
        }
        // PASTE has no embedded length. Every byte after its prefix is data.
        if (message_type == .paste) continue;
        var extra: [21]u8 = @splat(0);
        @memcpy(extra[0..vector.bytes.len], vector.bytes);
        try testing.expectError(error.InvalidLength, binary.decode(message_type, extra[0 .. vector.bytes.len + 1]));
    }

    try testing.expectError(error.InvalidLength, binary.decode(.key, key_sample_bytes[0 .. key_sample_bytes.len - 1]));
}

test "binary decode rejects every nonzero padding byte and invalid discriminants" {
    const padded = [_]struct { message_type: protocol.MessageType, bytes: []const u8, padding: []const usize }{
        .{ .message_type = .exit, .bytes = zeros4 ++ zeros4, .padding = &.{ 1, 2, 3 } },
        .{ .message_type = .focus, .bytes = zeros4, .padding = &.{ 1, 2, 3 } },
        .{ .message_type = .paste, .bytes = zeros4 ++ zeros4, .padding = &.{ 5, 6, 7 } },
        .{ .message_type = .key, .bytes = zero_key_prefix, .padding = &.{ 6, 7, 18, 19 } },
        .{ .message_type = .clipboard, .bytes = clipboard_sample_bytes, .padding = &.{ 2, 3, 6, 7 } },
    };
    for (padded) |fixture| {
        var storage: [24]u8 = undefined;
        const bytes = storage[0..fixture.bytes.len];
        for (fixture.padding) |offset| {
            @memcpy(bytes, fixture.bytes);
            bytes[offset] = 0x80;
            try testing.expectError(error.NonzeroPadding, binary.decode(fixture.message_type, bytes));
        }
    }

    try testing.expectError(error.InvalidExitKind, binary.decode(.exit, "\x02\x00\x00\x00" ++ zeros4));
    try testing.expectError(error.InvalidBoolean, binary.decode(.paste, zeros4 ++ "\xff\x00\x00\x00"));
    try testing.expectError(error.InvalidBoolean, binary.decode(.focus, "\x02\x00\x00\x00"));
}

test "binary codecs reject terminal sizes outside the fixed bounds" {
    const invalid_sizes = [_]struct { cols: u16, rows: u16, bytes: *const [8]u8 }{
        .{ .cols = 1, .rows = 1, .bytes = "\x01\x00\x01\x00" ++ zeros4 },
        .{ .cols = 2001, .rows = 1, .bytes = "\xd1\x07\x01\x00" ++ zeros4 },
        .{ .cols = 2, .rows = 0, .bytes = "\x02\x00\x00\x00" ++ zeros4 },
        .{ .cols = 2, .rows = 1001, .bytes = "\x02\x00\xe9\x03" ++ zeros4 },
    };
    for (invalid_sizes) |invalid| {
        const size: binary.Size = .{ .cols = invalid.cols, .rows = invalid.rows, .cell_w = 0, .cell_h = 0 };
        var snapshot_bytes: [20]u8 = @splat(0);
        snapshot_bytes[4..12].* = invalid.bytes.*;
        try testing.expectError(error.InvalidSize, binary.decode(.snapshot_begin, &snapshot_bytes));
        try testing.expectError(error.InvalidSize, binary.decode(.resize, invalid.bytes));
        try testing.expectError(error.InvalidSize, binary.decode(.view_size, invalid.bytes));

        try expectEncodeFailure(error.InvalidSize, .{ .snapshot_begin = .{ .epoch = 0, .size = size, .length = 0 } });
        try expectEncodeFailure(error.InvalidSize, .{ .resize = size });
        try expectEncodeFailure(error.InvalidSize, .{ .view_size = size });
    }
}

test "binary mouse codecs reject NaN and both infinities for either axis" {
    const non_finite = [_]*const [4]u8{ "\x00\x00\x80\x7f", "\x00\x00\x80\xff", "\x00\x00\xc0\x7f", "\x01\x00\x80\x7f" };
    for (non_finite) |bits| {
        var bytes: [12]u8 = @splat(0);
        const coordinate: f32 = @bitCast(std.mem.readInt(u32, bits, .little));
        for ([_]usize{ 4, 8 }) |offset| {
            bytes[offset..][0..4].* = bits.*;
            try testing.expectError(error.NonFiniteCoordinate, binary.decode(.mouse, &bytes));
            bytes[offset..][0..4].* = @splat(0);
        }
        var mouse: binary.Mouse = .{ .action = 0, .button = 0, .mods = 0, .x = coordinate, .y = 0 };
        try expectEncodeFailure(error.NonFiniteCoordinate, .{ .mouse = mouse });
        mouse.x = 0;
        mouse.y = coordinate;
        try expectEncodeFailure(error.NonFiniteCoordinate, .{ .mouse = mouse });
    }
}

test "binary variable tails reject payloads above their bounds" {
    const bytes = try testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer testing.allocator.free(bytes);
    @memset(bytes, 0);
    var key = (try binary.decode(.key, zero_key_prefix)).key;
    key.text = bytes[0..65536];
    try expectEncodeFailure(error.PayloadTooLarge, .{ .key = key });
    try testing.expectError(error.InvalidLength, binary.decode(.key, bytes[0 .. 20 + 65536]));
    try expectEncodeFailure(error.PayloadTooLarge, .{ .paste = .{ .paste_id = 0, .last = true, .bytes = bytes[8..] } });
    try testing.expectError(error.PayloadTooLarge, binary.decode(.paste, bytes));
}

fn expectEncodeFailure(expected: binary.EncodeError, value: binary.Payload) !void {
    var buffer: [24]u8 = @splat(0xaa);
    try testing.expectError(expected, binary.encode(&buffer, value));
    try testing.expectEqualSlices(u8, &@as([24]u8, @splat(0xaa)), &buffer);
}

test "binary decode rejects types owned by other codecs and unknown IDs" {
    for ([_]protocol.MessageType{
        .hello,  .welcome, .request,             .response, .event, .snapshot_chunk, .snapshot_end,
        .output, .input,   @fromBackingInt(255),
    }) |message_type| {
        try testing.expectError(error.UnsupportedType, binary.decode(message_type, ""));
    }
}

test "typed payloads compose with byte-by-byte framing in both directions" {
    const gpa = testing.allocator;
    var decoder: protocol.Decoder = .init(128);
    defer decoder.deinit(gpa);
    for (minimum ++ mixed, 1..) |vector, counter| {
        var payload_storage: [32]u8 = undefined;
        var frame_storage: [protocol.header_len + 32]u8 = undefined;
        const message_type = vector.value.messageType();
        const sequence: u64 = if (message_type == .output_ack or message_type == .clipboard) 0 else counter;
        const wire = try protocol.encode(&frame_storage, .{
            .message_type = message_type,
            .stream_id = 7,
            .sequence = sequence,
            .payload = try binary.encode(&payload_storage, vector.value),
        });
        for (0..wire.len) |index| {
            var byte: []const u8 = wire[index..][0..1];
            const next = try decoder.next(gpa, &byte);
            if (index + 1 == wire.len) {
                const frame = next orelse return error.MissingFrame;
                defer frame.deinit(gpa);
                try testing.expectEqual(message_type, frame.header.message_type);
                try testing.expectEqual(@as(u64, 7), frame.header.stream_id);
                try testing.expectEqual(sequence, frame.header.sequence);
                try testing.expectEqualDeep(vector.value, try binary.decode(frame.header.message_type, frame.payload));
            } else {
                try testing.expectEqual(null, next);
            }
            try testing.expectEqual(@as(usize, 0), byte.len);
        }
        try testing.expect(!decoder.inFrame());
    }
}

test "seeded synthetic binary decode fuzz preserves every accepted byte" {
    const seed = 0x50332e3262696e00;
    const seeds = minimum ++ mixed;
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    for (0..10_000) |iteration| {
        const vector = seeds[random.uintLessThan(usize, seeds.len)];
        var storage: [64]u8 = undefined;
        const bytes = switch (random.enumValue(enum { synthetic, mutated, truncated })) {
            .synthetic => blk: {
                const bytes = storage[0..random.intRangeAtMost(usize, 0, storage.len)];
                random.bytes(bytes);
                break :blk bytes;
            },
            .mutated => blk: {
                const bytes = storage[0..vector.bytes.len];
                @memcpy(bytes, vector.bytes);
                bytes[random.uintLessThan(usize, bytes.len)] = random.int(u8);
                break :blk bytes;
            },
            .truncated => vector.bytes[0..random.intRangeAtMost(usize, 0, vector.bytes.len)],
        };
        const result = binary.decode(vector.value.messageType(), bytes) catch continue;
        var out: [64]u8 = undefined;
        const encoded = try binary.encode(&out, result);
        testing.expectEqualSlices(u8, bytes, encoded) catch |err| {
            std.debug.print("binary fuzz mismatch at iteration {d}, seed 0x{x}\n", .{ iteration, seed });
            return err;
        };
    }
}

test "binary clipboard codecs enforce bounds, MIME rules and header fields" {
    const gpa = testing.allocator;

    // Multi-part atomic update (e.g. Kitty clipboard protocol) round-trips.
    const multi = try binary.Clipboard.init(.standard, &.{
        .{ .mime = "text/plain; charset=utf-8", .data = "hello" },
        .{ .mime = "text/html", .data = "<b>hello</b>" },
    });
    var multi_buf: [128]u8 = undefined;
    const multi_wire = try binary.encode(&multi_buf, .{ .clipboard = multi });
    try testing.expectEqualDeep(binary.Payload{ .clipboard = multi }, try binary.decode(.clipboard, multi_wire));
    // Truncated and trailing bytes are rejected.
    try testing.expectError(error.InvalidLength, binary.decode(.clipboard, multi_wire[0 .. multi_wire.len - 1]));
    var trailing: [129]u8 = @splat(0);
    @memcpy(trailing[0..multi_wire.len], multi_wire);
    try testing.expectError(error.InvalidLength, binary.decode(.clipboard, trailing[0 .. multi_wire.len + 1]));

    // Exact 64 KiB boundary succeeds; one byte past it is rejected.
    const max_data = try gpa.alloc(u8, binary.Clipboard.bytes_max - "text/plain".len);
    defer gpa.free(max_data);
    @memset(max_data, 'x');
    const at_limit = try binary.Clipboard.init(.standard, &.{.{ .mime = "text/plain", .data = max_data }});
    const large_buf = try gpa.alloc(u8, binary.Clipboard.wire_max + 1);
    defer gpa.free(large_buf);
    const limit_wire = try binary.encode(large_buf, .{ .clipboard = at_limit });
    try testing.expectEqualDeep(binary.Payload{ .clipboard = at_limit }, try binary.decode(.clipboard, limit_wire));

    const over_data = try gpa.alloc(u8, binary.Clipboard.bytes_max - "text/plain".len + 1);
    defer gpa.free(over_data);
    @memset(over_data, 'x');
    try testing.expectError(error.InvalidClipboard, binary.Clipboard.init(.standard, &.{.{ .mime = "text/plain", .data = over_data }}));
    // Wire payload past bytes_max or wire_max is rejected before acceptance.
    @memset(large_buf, 0);
    try testing.expectError(error.PayloadTooLarge, binary.decode(.clipboard, large_buf));

    // Invalid location, count, empty MIME, control/non-ASCII MIME and > 128 MIME.
    try testing.expectError(error.InvalidClipboard, binary.decode(.clipboard, "\x03\x00\x00\x00"));
    try testing.expectError(error.InvalidClipboard, binary.decode(.clipboard, "\x00\x09\x00\x00"));
    try testing.expectError(error.InvalidClipboard, binary.decode(.clipboard, "\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"));
    try testing.expectError(error.InvalidClipboard, binary.Clipboard.init(.standard, &.{.{ .mime = "", .data = "a" }}));
    try testing.expectError(error.InvalidClipboard, binary.Clipboard.init(.standard, &.{.{ .mime = "text/plain\n", .data = "a" }}));
    try testing.expectError(error.InvalidClipboard, binary.Clipboard.init(.standard, &.{.{ .mime = "text/\x00plain", .data = "a" }}));
    try testing.expectError(error.InvalidClipboard, binary.Clipboard.init(.standard, &.{.{ .mime = "text/\x80plain", .data = "a" }}));
    const long_mime = try gpa.alloc(u8, binary.Clipboard.mime_max + 1);
    defer gpa.free(long_mime);
    @memset(long_mime, 'a');
    try testing.expectError(error.InvalidClipboard, binary.Clipboard.init(.standard, &.{.{ .mime = long_mime, .data = "a" }}));

    // Header enforces nonzero stream ID, zero sequence and clipboard payload ceiling.
    try testing.expectError(error.InvalidStreamId, protocol.encodeHeader(.{
        .message_type = .clipboard,
        .stream_id = 0,
        .payload = zeros4,
    }));
    try testing.expectError(error.InvalidSequence, protocol.encodeHeader(.{
        .message_type = .clipboard,
        .stream_id = 1,
        .sequence = 1,
        .payload = zeros4,
    }));
    try testing.expectError(error.PayloadTooLarge, protocol.encodeHeader(.{
        .message_type = .clipboard,
        .stream_id = 1,
        .sequence = 0,
        .payload = large_buf,
    }));
}
