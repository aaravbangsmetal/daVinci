//! The davinci command.
//!
//! Placeholder until P6. Imports protocol and client (for attach, P6.4).

const std = @import("std");

pub const protocol = @import("protocol");
pub const client = @import("client");

test "cli sees protocol and client" {
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
    try std.testing.expectEqualStrings("0.0.0", client.version);
}
