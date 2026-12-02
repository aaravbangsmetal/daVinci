//! davincid: event loop, sessions and client queues.
//!
//! The daemon may import pty, model, persist, terminal and protocol, and
//! nothing that links AppKit, WebKit or a network listener.

const std = @import("std");

pub const pty = @import("pty");
pub const model = @import("model");
pub const persist = @import("persist");
pub const terminal = @import("terminal");
pub const protocol = @import("protocol");
pub const event_loop = @import("event-loop.zig");
pub const socket = @import("socket.zig");

test {
    _ = event_loop;
    _ = socket;
    _ = @import("event-loop-test.zig");
}

test "daemon sees every module it owns" {
    try std.testing.expectEqualStrings("pty", pty.module_name);
    try std.testing.expectEqualStrings("model", model.module_name);
    try std.testing.expectEqualStrings("persist", persist.module_name);
    try std.testing.expectEqualStrings("terminal", terminal.module_name);
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
}
