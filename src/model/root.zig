//! Window, tab, split and pane tree and its actions.
//!
//! Placeholder until P4. Imports no other daVinci module;
//! build.zig does not provide them.

const std = @import("std");

pub const module_name = "model";

test "module builds" {
    try std.testing.expectEqualStrings("model", module_name);
}
