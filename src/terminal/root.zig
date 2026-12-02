//! The only Zig wrapper around the terminal engine (libghostty-vt).
//!
//! Placeholder until P2. Imports no other daVinci module;
//! build.zig does not provide them.

const std = @import("std");
const c = @import("engine_c");

pub const module_name = "terminal";

test {
    _ = @import("engine-allocator.zig");
}

test "module builds" {
    try std.testing.expectEqualStrings("terminal", module_name);
}

test "engine writes bytes and moves the cursor" {
    var term: c.GhosttyTerminal = null;
    try std.testing.expectEqual(c.GHOSTTY_SUCCESS, c.ghostty_terminal_new(null, &term, 80, 24));
    defer c.ghostty_terminal_free(term);

    // CR LF after five printable bytes puts the cursor at column 0, row 1;
    // three more bytes leave it at column 3 of that row.
    const first = "hello\r\n";
    c.ghostty_terminal_vt_write(term, first.ptr, first.len);
    const second = "abc";
    c.ghostty_terminal_vt_write(term, second.ptr, second.len);

    var x: u16 = 0;
    var y: u16 = 0;
    try std.testing.expectEqual(c.GHOSTTY_SUCCESS, c.ghostty_terminal_get(term, c.GHOSTTY_TERMINAL_DATA_CURSOR_X, &x));
    try std.testing.expectEqual(c.GHOSTTY_SUCCESS, c.ghostty_terminal_get(term, c.GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y));
    try std.testing.expectEqual(@as(u16, 3), x);
    try std.testing.expectEqual(@as(u16, 1), y);
}
