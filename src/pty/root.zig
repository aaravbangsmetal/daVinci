//! PTY and child-process lifecycle. Only the daemon links this module.
//!
//! Placeholder until P1.1. Imports no other daVinci module;
//! build.zig does not provide them.

const std = @import("std");

pub const module_name = "pty";

test "module builds" {
    try std.testing.expectEqualStrings("pty", module_name);
}
