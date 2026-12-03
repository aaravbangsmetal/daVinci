//! Client core: daemon connections and pane mirrors. Built as
//! libdavinci_client.a for the app; the C ABI lives in include/.
//!
//! One `App` owns one I/O thread and any number of machine connections. Each
//! connection rebuilds its mirror from a fresh snapshot after a gap or
//! reconnect; it never patches a mirror across a sequence boundary.

const std = @import("std");

const terminal = @import("terminal");
const protocol = @import("protocol");

pub const version = "0.0.0";
pub const machine = @import("id.zig");
pub const transport = @import("transport.zig");
pub const backoff = @import("backoff.zig");
pub const session = @import("session.zig");
pub const attach = @import("attach.zig");
pub const connection = @import("connection.zig");
pub const app = @import("app.zig");

pub const MachineId = machine.MachineId;
pub const ScopedId = machine.ScopedId;
pub const App = app.App;
pub const Connection = connection.Connection;

/// The first C ABI symbol, so the app shell (P0.3) can prove it links.
export fn davinci_client_version() [*:0]const u8 {
    return version;
}

test {
    std.testing.refAllDecls(@This());
    _ = transport;
    _ = backoff;
    _ = session;
    _ = attach;
    _ = connection;
    _ = app;
    _ = machine;
}

test "version is exported as a C string" {
    try std.testing.expectEqualStrings(version, std.mem.span(davinci_client_version()));
}

test "client sees terminal and protocol" {
    try std.testing.expectEqualStrings("terminal", terminal.module_name);
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
}

test "the client engine build matches the daemon's pinned identifier" {
    try std.testing.expect(protocol.handshake.validEngineId(connection.engine_build_id));
    try std.testing.expectEqualStrings("libghostty-vt-1.0.2", connection.engine_build_id);
}
