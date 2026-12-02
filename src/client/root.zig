//! Client core: daemon connection and mirror terminal. Built as
//! libdavinci_client.a for the app; the C ABI lives in include/.
//!
//! Placeholder until P6. Imports terminal and protocol only.

const std = @import("std");

const terminal = @import("terminal");
const protocol = @import("protocol");

pub const version = "0.0.0";

/// The first C ABI symbol, so the app shell (P0.3) can prove it links.
export fn davinci_client_version() [*:0]const u8 {
    return version;
}

test "version is exported as a C string" {
    try std.testing.expectEqualStrings(version, std.mem.span(davinci_client_version()));
}

test "client sees terminal and protocol" {
    try std.testing.expectEqualStrings("terminal", terminal.module_name);
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
}
