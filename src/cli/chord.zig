//! Detach chord for `davinci attach`.
//!
//! `davinci attach` takes the whole keyboard, so it needs one escape hatch
//! that never reaches the pane. The documented chord is Ctrl-\ then `d`.
//! A lone Ctrl-\ is held until the next byte; anything other than `d` is
//! forwarded as a literal Ctrl-\ followed by that byte.

const std = @import("std");

pub const prefix: u8 = 0x1C;
pub const suffix: u8 = 'd';

pub const Result = struct {
    detach: bool = false,
};

/// Translate raw input into bytes for the pane. Sets `detach` when the chord
/// completes; the caller then restores the outer terminal.
pub fn feed(
    pending: *bool,
    input: []const u8,
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
) !Result {
    for (input) |byte| {
        if (pending.*) {
            if (byte == suffix) {
                pending.* = false;
                return .{ .detach = true };
            }
            if (byte == prefix) {
                // `Ctrl-\ Ctrl-\` forwards one literal prefix and keeps
                // waiting for the byte after the second one.
                try out.append(allocator, prefix);
                continue;
            }
            pending.* = false;
            try out.append(allocator, prefix);
            try out.append(allocator, byte);
            continue;
        }
        if (byte == prefix) {
            pending.* = true;
            continue;
        }
        try out.append(allocator, byte);
    }
    return .{};
}

const testing = std.testing;

fn run(input: []const u8) !struct { detach: bool, sent: []u8 } {
    var pending = false;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(testing.allocator);
    const result = try feed(&pending, input, &out, testing.allocator);
    return .{ .detach = result.detach, .sent = try out.toOwnedSlice(testing.allocator) };
}

test "plain input passes through unchanged" {
    const result = try run("hello");
    defer testing.allocator.free(result.sent);
    try testing.expect(!result.detach);
    try testing.expectEqualStrings("hello", result.sent);
}

test "the chord detaches and does not leak bytes" {
    const result = try run("\x1cd");
    defer testing.allocator.free(result.sent);
    try testing.expect(result.detach);
    try testing.expectEqualStrings("", result.sent);
}

test "the chord splits across reads" {
    var pending = false;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(testing.allocator);
    try testing.expect(!(try feed(&pending, "\x1c", &out, testing.allocator)).detach);
    try testing.expect(pending);
    const result = try feed(&pending, "d", &out, testing.allocator);
    try testing.expect(result.detach);
    try testing.expect(!pending);
    try testing.expectEqualStrings("", out.items);
}

test "an unfinished prefix before another key is forwarded literally" {
    const result = try run("\x1cx");
    defer testing.allocator.free(result.sent);
    try testing.expect(!result.detach);
    try testing.expectEqualStrings("\x1cx", result.sent);
}

test "input after a completed chord is discarded" {
    const result = try run("\x1cdmore");
    defer testing.allocator.free(result.sent);
    try testing.expect(result.detach);
    try testing.expectEqualStrings("", result.sent);
}

test "a prefix in the middle waits for the following byte" {
    const result = try run("a\x1cd");
    defer testing.allocator.free(result.sent);
    try testing.expect(result.detach);
    try testing.expectEqualStrings("a", result.sent);
}
