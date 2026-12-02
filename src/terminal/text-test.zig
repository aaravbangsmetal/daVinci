const std = @import("std");
const terminal = @import("root.zig");
const testing = std.testing;

const limits: terminal.Limits = .{
    .continuation_bytes = 64 * 1024,
    .scrollback_bytes = 64 * 1024,
    .image_bytes = 0,
};

fn makeMirror(columns: u16, rows: u16) terminal.Error!*terminal.Mirror {
    return terminal.Mirror.init(testing.allocator, .{ .grid = .{ .columns = columns, .rows = rows } }, limits);
}

fn expectText(handle: anytype, format: terminal.TextFormat, expected: []const u8) !void {
    const actual = try handle.formatText(testing.allocator, .{ .format = format, .max_bytes = 1024 });
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "formatter golden: physical rows, soft wraps, hard breaks and trailing blanks" {
    const mirror = try makeMirror(5, 5);
    defer mirror.deinit();
    try mirror.write("abcdef  \r\nx  y \r\n\r\n");

    try expectText(mirror, .plain, "abcde\nf\nx  y");
    try expectText(mirror, .plain_unwrapped, "abcdef\nx  y");
}

test "formatter golden: wide glyph at wrap boundary and combining mark" {
    const mirror = try makeMirror(4, 3);
    defer mirror.deinit();
    try mirror.write("abc界e\u{0301}");

    try expectText(mirror, .plain, "abc\n界e\u{0301}");
    try expectText(mirror, .plain_unwrapped, "abc界e\u{0301}");
}

const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

test "formatter golden: styled VT keeps colored blanks and omits terminal state" {
    var context: u8 = 0;
    const authority = try terminal.Authority.init(
        testing.allocator,
        .{ .grid = .{ .columns = 3, .rows = 1 } },
        limits,
        .{ .context = &context, .reply = NoCallbacks.reply, .effect = NoCallbacks.effect },
    );
    defer authority.deinit();
    // Set bracketed paste, application cursor keys, palette and cursor style.
    try authority.write("\x1b[?2004h\x1b[?1h\x1b]4;2;#123456\x1b\\\x1b[31;44mX \x1b[0m\x1b[1m");

    try expectText(authority, .plain, "X");
    const golden = "\x1b[0m\x1b[38;5;1m\x1b[48;5;4mX \x1b[0m";
    try expectText(authority, .styled_vt, golden);

    const replay = try makeMirror(3, 1);
    defer replay.deinit();
    try replay.write(golden);
    try expectText(replay, .styled_vt, golden);
}

test "formatter selects inclusive endpoints without changing whole-screen formatting" {
    const mirror = try makeMirror(5, 2);
    defer mirror.deinit();
    try mirror.write("abc\r\ndef\r\nghi");

    var options: terminal.TextOptions = .{
        .format = .plain_unwrapped,
        .max_bytes = 1024,
        .range = .{ .start = .{ .column = 1, .row = 0 }, .end = .{ .column = 1, .row = 1 } },
    };
    const selected = try mirror.formatText(testing.allocator, options);
    defer testing.allocator.free(selected);
    try testing.expectEqualStrings("bc\nde", selected);

    options.range.?.rectangle = true;
    const rectangle = try mirror.formatText(testing.allocator, options);
    defer testing.allocator.free(rectangle);
    try testing.expectEqualStrings("b\ne", rectangle);
    try expectText(mirror, .plain, "abc\ndef\nghi");

    options.range.?.end.row = std.math.maxInt(u32);
    try testing.expectError(error.InvalidValue, mirror.formatText(testing.allocator, options));
}

fn exerciseAllocations(allocator: std.mem.Allocator, mirror: *terminal.Mirror) !void {
    const result = try mirror.formatText(allocator, .{ .format = .plain, .max_bytes = 4 });
    defer allocator.free(result);
    try testing.expectEqualStrings("text", result);
}

test "formatter bounds and allocation failures preserve the terminal" {
    const mirror = try makeMirror(6, 2);
    defer mirror.deinit();

    const empty = try mirror.formatText(testing.allocator, .{ .format = .plain, .max_bytes = 0 });
    defer testing.allocator.free(empty);
    try testing.expectEqualStrings("", empty);

    try mirror.write("text");
    try testing.expectError(error.LimitExceeded, mirror.formatText(testing.allocator, .{ .format = .plain, .max_bytes = 3 }));
    try testing.checkAllAllocationFailures(testing.allocator, exerciseAllocations, .{mirror});
    try exerciseAllocations(testing.allocator, mirror);
    try mirror.write("!");
    try expectText(mirror, .plain, "text!");
}

test "formatter agrees with authority across all byte splits" {
    var context: u8 = 0;
    const authority = try terminal.Authority.init(
        testing.allocator,
        .{ .grid = .{ .columns = 5, .rows = 3 } },
        limits,
        .{ .context = &context, .reply = NoCallbacks.reply, .effect = NoCallbacks.effect },
    );
    defer authority.deinit();
    const mirror = try makeMirror(5, 3);
    defer mirror.deinit();

    const stream = "old\r\n\x1b[?1049hother\x1b[?1049l\r\nabc界e\u{0301}\r\n\x1b[43mX \x1b[0m\r\nend";
    try authority.write(stream);
    for ([_]terminal.TextFormat{ .plain, .plain_unwrapped, .styled_vt }) |format| {
        const expected = try authority.formatText(testing.allocator, .{ .format = format, .max_bytes = 1024 });
        defer testing.allocator.free(expected);
        for (0..stream.len + 1) |split| {
            try mirror.reset();
            try mirror.write(stream[0..split]);
            try mirror.write(stream[split..]);
            try expectText(mirror, format, expected);
        }
    }
}
