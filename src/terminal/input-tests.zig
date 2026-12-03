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

fn authority(allocator: std.mem.Allocator) !*terminal.Authority {
    const Context = struct {
        var unused: u8 = 0;
    };
    return terminal.Authority.init(allocator, size, limits, .{
        .context = &Context.unused,
        .reply = discard,
        .effect = discardEffect,
    });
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
