const std = @import("std");
const terminal = @import("root.zig");
const c = @import("engine_c");

const testing = std.testing;
const size: terminal.Size = .{ .grid = .{ .columns = 80, .rows = 24 }, .cell_width_px = 10, .cell_height_px = 10 };
const limits: terminal.Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 10 * 1024 * 1024,
    .image_bytes = 64 * 1024 * 1024,
};

fn discard(_: *anyopaque, _: []const u8) void {}
fn discardEffect(_: *anyopaque, _: terminal.Effect) void {}

fn authorityWithSize(allocator: std.mem.Allocator, target_size: terminal.Size) !*terminal.Authority {
    const Context = struct {
        var unused: u8 = 0;
    };
    return terminal.Authority.init(allocator, target_size, limits, .{
        .context = &Context.unused,
        .reply = discard,
        .effect = discardEffect,
    });
}

fn authority(allocator: std.mem.Allocator) !*terminal.Authority {
    return authorityWithSize(allocator, size);
}

fn key(handle: *terminal.Authority, value: c.GhosttyKey, mods: u16, text: []const u8) ![]const u8 {
    var buffer: [256]u8 = undefined;
    const encoded = try handle.encodeKey(.{
        .action = @intCast(c.GHOSTTY_KEY_ACTION_PRESS),
        .key = @intCast(value),
        .mods = mods,
        .consumed_mods = 0,
        .text = text,
    }, &buffer);
    return testing.allocator.dupe(u8, encoded);
}

test "key encoding uses the authoritative mode at the moment of encoding" {
    const handle = try authority(testing.allocator);
    defer handle.deinit();

    const normal = try key(handle, c.GHOSTTY_KEY_ARROW_UP, 0, "");
    defer testing.allocator.free(normal);
    try testing.expectEqualStrings("\x1b[A", normal);

    // A mode change that arrives before the next key must apply to it, and a
    // key encoded before the change must keep the old sequence.
    try handle.write("\x1b[?1h");
    const application = try key(handle, c.GHOSTTY_KEY_ARROW_UP, 0, "");
    defer testing.allocator.free(application);
    try testing.expectEqualStrings("\x1bOA", application);

    try handle.write("\x1b[?1l");
    const restored = try key(handle, c.GHOSTTY_KEY_ARROW_UP, 0, "");
    defer testing.allocator.free(restored);
    try testing.expectEqualStrings("\x1b[A", restored);
    try testing.expectEqualStrings("\x1b[A", normal);
}

test "key text and modifiers reach the encoder" {
    const handle = try authority(testing.allocator);
    defer handle.deinit();
    try handle.write("\x1b[>1u"); // Kitty keyboard protocol, disambiguate.

    const encoded = try key(handle, c.GHOSTTY_KEY_A, 0, "a");
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "a") != null);
}

test "mouse encoding follows authoritative tracking and format modes" {
    const handle = try authority(testing.allocator);
    defer handle.deinit();

    var buffer: [128]u8 = undefined;
    const event: terminal.Input.MouseEvent = .{ .action = 0, .button = 1, .mods = 0, .x = 5, .y = 5 };
    try testing.expectEqualStrings("", try handle.encodeMouse(event, &buffer));

    try handle.write("\x1b[?1000h\x1b[?1006h");
    const pressed = try handle.encodeMouse(event, &buffer);
    try testing.expectEqualStrings("\x1b[<0;1;1M", pressed);

    const released = try handle.encodeMouse(.{ .action = 1, .button = 1, .mods = 0, .x = 5, .y = 5 }, &buffer);
    try testing.expectEqualStrings("\x1b[<0;1;1m", released);

    try handle.write("\x1b[?1000l");
    try testing.expectEqualStrings("", try handle.encodeMouse(event, &buffer));
}

test "mouse encoder matrix covers tracking modes and output formats" {
    const press: terminal.Input.MouseEvent = .{ .action = 0, .button = 1, .mods = 0, .x = 5, .y = 5 };
    const release: terminal.Input.MouseEvent = .{ .action = 1, .button = 1, .mods = 0, .x = 5, .y = 5 };
    const drag: terminal.Input.MouseEvent = .{ .action = 2, .button = 1, .mods = 0, .x = 105, .y = 105 };
    const bare_motion: terminal.Input.MouseEvent = .{ .action = 2, .button = 0, .mods = 0, .x = 205, .y = 205 };

    // X10 reports button presses only.
    {
        const handle = try authority(testing.allocator);
        defer handle.deinit();
        var buffer: [128]u8 = undefined;
        try handle.write("\x1b[?9h");
        try testing.expectEqualStrings("\x1b[M !!", try handle.encodeMouse(press, &buffer));
        try testing.expectEqualStrings("", try handle.encodeMouse(release, &buffer));
        try testing.expectEqualStrings("", try handle.encodeMouse(drag, &buffer));
    }

    // Normal mode adds releases.
    {
        const handle = try authority(testing.allocator);
        defer handle.deinit();
        var buffer: [128]u8 = undefined;
        try handle.write("\x1b[?1000h");
        try testing.expectEqualStrings("\x1b[M !!", try handle.encodeMouse(press, &buffer));
        try testing.expectEqualStrings("\x1b[M#!!", try handle.encodeMouse(release, &buffer));
        try testing.expectEqualStrings("", try handle.encodeMouse(drag, &buffer));
    }

    // Button-event mode adds motion while a button is held.
    {
        const handle = try authority(testing.allocator);
        defer handle.deinit();
        var buffer: [128]u8 = undefined;
        try handle.write("\x1b[?1002h");
        try testing.expectEqualStrings("\x1b[M !!", try handle.encodeMouse(press, &buffer));
        try testing.expectEqualStrings("\x1b[M@++", try handle.encodeMouse(drag, &buffer));
        try testing.expectEqualStrings("", try handle.encodeMouse(bare_motion, &buffer));
        try testing.expectEqualStrings("\x1b[M#!!", try handle.encodeMouse(release, &buffer));
    }

    // Any-event mode adds bare motion.
    {
        const handle = try authority(testing.allocator);
        defer handle.deinit();
        var buffer: [128]u8 = undefined;
        try handle.write("\x1b[?1003h");
        try testing.expectEqualStrings("\x1b[M !!", try handle.encodeMouse(press, &buffer));
        try testing.expectEqualStrings("\x1b[M@++", try handle.encodeMouse(drag, &buffer));
        try testing.expectEqualStrings("\x1b[MC55", try handle.encodeMouse(bare_motion, &buffer));
        try testing.expectEqualStrings("\x1b[M#!!", try handle.encodeMouse(release, &buffer));
    }

    // Output formats. A wide grid makes the cell coordinate need two bytes so
    // X10 and UTF-8 are actually distinguishable.
    const wide_size: terminal.Size = .{
        .grid = .{ .columns = 200, .rows = 40 },
        .cell_width_px = 10,
        .cell_height_px = 10,
    };
    const formats = [_]struct {
        mode: []const u8,
        press: []const u8,
        release: []const u8,
    }{
        .{ .mode = "", .press = "\x1b[M \x8a+", .release = "\x1b[M#\x8a+" },
        .{ .mode = "\x1b[?1005h", .press = "\x1b[M \xc2\x8a+", .release = "\x1b[M#\xc2\x8a+" },
        .{ .mode = "\x1b[?1006h", .press = "\x1b[<0;106;11M", .release = "\x1b[<0;106;11m" },
        .{ .mode = "\x1b[?1015h", .press = "\x1b[32;106;11M", .release = "\x1b[35;106;11M" },
        .{ .mode = "\x1b[?1016h", .press = "\x1b[<0;1055;105M", .release = "\x1b[<0;1055;105m" },
    };
    const wide_press: terminal.Input.MouseEvent = .{ .action = 0, .button = 1, .mods = 0, .x = 1055, .y = 105 };
    const wide_release: terminal.Input.MouseEvent = .{ .action = 1, .button = 1, .mods = 0, .x = 1055, .y = 105 };
    for (formats) |format| {
        const handle = try authorityWithSize(testing.allocator, wide_size);
        defer handle.deinit();
        var buffer: [128]u8 = undefined;
        try handle.write("\x1b[?1000h");
        if (format.mode.len != 0) try handle.write(format.mode);
        try testing.expectEqualStrings(format.press, try handle.encodeMouse(wide_press, &buffer));
        try testing.expectEqualStrings(format.release, try handle.encodeMouse(wide_release, &buffer));
    }
}

test "focus encoding requires authoritative mode 1004" {
    const handle = try authority(testing.allocator);
    defer handle.deinit();
    var buffer: [16]u8 = undefined;

    try testing.expectEqualStrings("", try handle.encodeFocus(true, &buffer));
    try testing.expectEqualStrings("", try handle.encodeFocus(false, &buffer));

    try handle.write("\x1b[?1004h");
    try testing.expectEqualStrings("\x1b[I", try handle.encodeFocus(true, &buffer));
    try testing.expectEqualStrings("\x1b[O", try handle.encodeFocus(false, &buffer));

    try handle.write("\x1b[?1004l");
    try testing.expectEqualStrings("", try handle.encodeFocus(true, &buffer));
}

test "paste encoding follows authoritative bracketed paste mode" {
    const handle = try authority(testing.allocator);
    defer handle.deinit();
    var out: [64]u8 = undefined;

    var plain = [_]u8{ 'a', '\n', 'b' };
    try testing.expectEqualStrings("a\rb", try handle.encodePaste(&plain, &out));

    try handle.write("\x1b[?2004h");
    var bracketed = [_]u8{ 'a', '\n', 'b' };
    try testing.expectEqualStrings("\x1b[200~a\nb\x1b[201~", try handle.encodePaste(&bracketed, &out));
}

test "input encoders reject wire values the engine cannot represent" {
    const handle = try authority(testing.allocator);
    defer handle.deinit();
    var buffer: [256]u8 = undefined;

    try testing.expectError(error.InvalidValue, handle.encodeKey(.{
        .action = 3,
        .key = 1,
        .mods = 0,
        .consumed_mods = 0,
    }, &buffer));
    try testing.expectError(error.InvalidValue, handle.encodeMouse(.{
        .action = 0,
        .button = 12,
        .mods = 0,
        .x = 0,
        .y = 0,
    }, &buffer));
    var tiny: [1]u8 = undefined;
    try testing.expectError(error.OutOfSpace, handle.encodePaste(@constCast("abcdef"), &tiny));
}

test "authority input encoders clean up after allocation failure at every site" {
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = index });
        const allocator = failing.allocator();
        const handle = authority(allocator) catch |err| switch (err) {
            error.OutOfMemory => continue,
            else => return err,
        };
        defer handle.deinit();
        var buffer: [256]u8 = undefined;
        _ = handle.encodeKey(.{ .action = 1, .key = @intCast(c.GHOSTTY_KEY_A), .mods = 0, .consumed_mods = 0 }, &buffer) catch |err| switch (err) {
            error.OutOfMemory => {},
            else => return err,
        };
        return;
    }
}
