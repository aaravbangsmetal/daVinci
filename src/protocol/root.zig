//! Wire format: frame encode, decode and limits.
//!
//! Placeholder until P3.1. Imports no other daVinci module;
//! build.zig does not provide them.

const std = @import("std");

pub const module_name = "protocol";

test "module builds" {
    try std.testing.expectEqualStrings("protocol", module_name);
}
