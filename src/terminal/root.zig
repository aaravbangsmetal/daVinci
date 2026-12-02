//! The only Zig wrapper around the terminal engine (libghostty-vt).
//!
//! Placeholder until P2. Imports no other daVinci module;
//! build.zig does not provide them.

const std = @import("std");

pub const module_name = "terminal";

test "module builds" {
    try std.testing.expectEqualStrings("terminal", module_name);
}
