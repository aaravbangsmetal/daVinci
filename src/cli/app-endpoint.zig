//! Client for the app's local endpoint on `app.sock`. P19.4 fills this in.

const std = @import("std");

pub const AppConnection = struct {
    pub fn deinit(self: *AppConnection) void {
        _ = self;
    }
};

pub const EventIterator = struct {
    pub fn deinit(self: *EventIterator) void {
        _ = self;
    }
};

/// Connect to the running app's endpoint. A missing socket is
/// `error.AppNotRunning`; the stub returns `error.NotImplemented`.
pub fn connect(allocator: std.mem.Allocator) !AppConnection {
    _ = allocator;
    return error.NotImplemented;
}

pub fn call(self: *AppConnection, method: []const u8, params_json: []const u8) ![]u8 {
    _ = self;
    _ = method;
    _ = params_json;
    return error.NotImplemented;
}

pub fn subscribe(self: *AppConnection, kinds: []const []const u8) !EventIterator {
    _ = self;
    _ = kinds;
    return error.NotImplemented;
}
