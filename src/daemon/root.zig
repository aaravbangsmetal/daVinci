//! davincid: event loop, sessions and client queues.
//!
//! The daemon may import pty, model, persist, terminal and protocol, and
//! nothing that links AppKit, WebKit or a network listener.

const std = @import("std");
const version_options = @import("version_options");

/// The release this daemon was built from. See the top-level VERSION file.
pub const version = version_options.version;

pub const pty = @import("pty");
pub const model = @import("model");
pub const persist = @import("persist");
pub const terminal = @import("terminal");
pub const protocol = @import("protocol");
pub const event_loop = @import("event-loop.zig");
pub const panes = @import("panes.zig");
pub const socket = @import("socket.zig");
pub const bridge = @import("bridge.zig");
pub const handshake = @import("handshake.zig");
pub const requests = @import("requests.zig");
pub const input = @import("input.zig");
pub const subscriptions = @import("subscriptions.zig");
pub const attach = @import("attach.zig");
pub const active_size = @import("active-size.zig");
pub const slow_clients = @import("slow-clients.zig");
pub const scripting = @import("scripting.zig");
pub const peer = @import("peer.zig");
pub const service = @import("service.zig");
pub const log = @import("log.zig");
pub const lifecycle = @import("lifecycle.zig");
pub const signals = @import("signals.zig");
pub const saved_history = @import("saved-history.zig");
pub const handoff = @import("handoff.zig");

test {
    _ = event_loop;
    _ = panes;
    _ = socket;
    _ = bridge;
    _ = handshake;
    _ = requests;
    _ = input;
    _ = @import("input-test.zig");
    _ = subscriptions;
    _ = attach;
    _ = active_size;
    _ = slow_clients;
    _ = scripting;
    _ = peer;
    _ = service;
    _ = log;
    _ = lifecycle;
    _ = signals;
    _ = saved_history;
    _ = handoff;
    _ = @import("event-loop-test.zig");
    _ = @import("active-size-test.zig");
    _ = @import("fault-injection-test.zig");
}

test "daemon sees every module it owns" {
    try std.testing.expectEqualStrings("pty", pty.module_name);
    try std.testing.expectEqualStrings("model", model.module_name);
    try std.testing.expectEqualStrings("persist", persist.module_name);
    try std.testing.expectEqualStrings("terminal", terminal.module_name);
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
}
