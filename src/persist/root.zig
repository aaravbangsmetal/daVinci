//! Versioned, atomic on-disk state.
//!
//! Placeholder until P4. Imports no other daVinci module;
//! build.zig does not provide them.

const std = @import("std");

pub const module_name = "persist";

test "module builds" {
    try std.testing.expectEqualStrings("persist", module_name);
}
