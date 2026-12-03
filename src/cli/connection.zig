//! Synchronous control connection for the CLI.
//!
//! The CLI only needs request/response on a control connection. It performs the
//! documented HELLO/WELCOME bootstrap and then sends one bounded REQUEST at a
//! time. Terminal streaming is P6.4's job; this file never decodes snapshots.

const std = @import("std");
const protocol = @import("protocol");

/// The pinned engine the CLI advertises. The CLI does not decode snapshots, so
/// this only lets a daemon compare build IDs with the app later.
pub const engine_build_id = "libghostty-vt-1.0.2";

pub const default_timeout_ms = 10 * std.time.ms_per_s;

pub const Error = error{
    Timeout,
    EndOfStream,
    Connect,
    Spawn,
    Handshake,
    Protocol,
    Read,
    Write,
} || std.mem.Allocator.Error;

/// A byte stream with a deadline per operation. Tests provide an in-memory
/// implementation; the CLI provides a Unix socket.
pub const Stream = struct {
    ctx: *anyopaque,
    readFn: *const fn (ctx: *anyopaque, buffer: []u8, timeout_ms: u64) Error!usize,
    writeAllFn: *const fn (ctx: *anyopaque, bytes: []const u8, timeout_ms: u64) Error!void,
    closeFn: *const fn (ctx: *anyopaque) void,

    pub fn read(self: Stream, buffer: []u8, timeout_ms: u64) Error!usize {
        return self.readFn(self.ctx, buffer, timeout_ms);
    }

    pub fn writeAll(self: Stream, bytes: []const u8, timeout_ms: u64) Error!void {
        return self.writeAllFn(self.ctx, bytes, timeout_ms);
    }

    pub fn close(self: Stream) void {
        self.closeFn(self.ctx);
    }
};

/// Opens a connected stream, starting the daemon when needed.
pub const Connector = struct {
    ctx: *anyopaque,
    connectFn: *const fn (ctx: *anyopaque, allocator: std.mem.Allocator, timeout_ms: u64) Error!Stream,

    pub fn connect(self: Connector, allocator: std.mem.Allocator, timeout_ms: u64) Error!Stream {
        return self.connectFn(self.ctx, allocator, timeout_ms);
    }
};

pub const Client = struct {
    allocator: std.mem.Allocator,
    stream: Stream,
    decoder: protocol.Decoder,
    input: std.ArrayList(u8) = .empty,
    /// Index of the first unconsumed byte in `input`.
    input_pos: usize = 0,
    version: u32 = 0,
    daemon_id: [32]u8 = @splat('0'),
    next_request_id: u64 = 0,
    timeout_ms: u64,

    pub fn init(allocator: std.mem.Allocator, stream: Stream, timeout_ms: u64) Client {
        return .{
            .allocator = allocator,
            .stream = stream,
            .decoder = protocol.Decoder.init(protocol.limits.control_json_max),
            .timeout_ms = timeout_ms,
        };
    }

    pub fn deinit(self: *Client) void {
        self.decoder.deinit(self.allocator);
        self.input.deinit(self.allocator);
        self.stream.close();
        self.* = undefined;
    }

    pub fn handshake(self: *Client) Error!void {
        const hello = try std.json.Stringify.valueAlloc(self.allocator, .{
            .min_version = @as(u32, 0),
            .max_version = @as(u32, 0),
            .client_kind = "cli",
            .engine_build_id = engine_build_id,
        }, .{});
        defer self.allocator.free(hello);
        try self.writeFrame(.{ .message_type = .hello, .payload = hello });

        const frame = try self.readFrame();
        defer frame.deinit(self.allocator);
        if (frame.header.message_type != .welcome) return error.Handshake;

        const parsed = protocol.control.parseObject(self.allocator, frame.payload) catch
            return error.Handshake;
        defer parsed.deinit();
        const object = parsed.value.object;

        const version = readUnsigned(u32, object.get("version") orelse return error.Handshake) orelse
            return error.Handshake;
        if (version != 0) return error.Handshake;

        const id = object.get("daemon_id") orelse return error.Handshake;
        if (id != .string or !validDaemonId(id.string)) return error.Handshake;

        const engine = object.get("engine_build_id") orelse return error.Handshake;
        if (engine != .string or engine.string.len == 0 or engine.string.len > 128) return error.Handshake;

        if (object.get("limits") == null or object.get("limits").? != .object) return error.Handshake;

        @memcpy(&self.daemon_id, id.string);
        self.version = version;
    }

    /// Sends one request and returns the validated response. The caller owns
    /// the response and must call `deinit`.
    pub fn call(self: *Client, method: protocol.control.Method, params_json: []const u8) Error!protocol.control.Response {
        const request_id = self.next_request_id;
        self.next_request_id +%= 1;

        const payload = try std.fmt.allocPrint(
            self.allocator,
            "{{\"request_id\":{d},\"method\":\"{s}\",\"params\":{s}}}",
            .{ request_id, @tagName(method), params_json },
        );
        defer self.allocator.free(payload);
        if (payload.len > protocol.limits.control_json_max) return error.Protocol;

        try self.writeFrame(.{ .message_type = .request, .payload = payload });

        const pending: protocol.control.PendingRequest = .{ .request_id = request_id, .method = method };
        while (true) {
            const frame = try self.readFrame();
            defer frame.deinit(self.allocator);
            switch (frame.header.message_type) {
                .response => return protocol.control.decodeResponse(
                    self.allocator,
                    self.version,
                    frame,
                    pending,
                ) catch return error.Protocol,
                // Model events can arrive without a subscription; requests do
                // not depend on them, so skip them.
                .event => continue,
                else => return error.Protocol,
            }
        }
    }

    fn writeFrame(self: *Client, outgoing: protocol.Outgoing) Error!void {
        const total = protocol.encoder.encodedLen(outgoing.payload.len) catch return error.Protocol;
        const buffer = try self.allocator.alloc(u8, total);
        defer self.allocator.free(buffer);
        const bytes = protocol.encode(buffer, outgoing) catch return error.Protocol;
        self.stream.writeAll(bytes, self.timeout_ms) catch |err| return err;
    }

    fn readFrame(self: *Client) Error!protocol.Frame {
        while (true) {
            var rest: []const u8 = self.input.items[self.input_pos..];
            const maybe_frame = self.decoder.next(self.allocator, &rest) catch return error.Protocol;
            self.input_pos = self.input.items.len - rest.len;
            if (maybe_frame) |frame| return frame;
            self.compact();
            var scratch: [4096]u8 = undefined;
            const count = try self.stream.read(&scratch, self.timeout_ms);
            if (count == 0) return error.EndOfStream;
            try self.input.appendSlice(self.allocator, scratch[0..count]);
        }
    }

    fn compact(self: *Client) void {
        if (self.input_pos == 0) return;
        const remaining = self.input.items.len - self.input_pos;
        if (remaining != 0) {
            std.mem.copyForwards(u8, self.input.items[0..remaining], self.input.items[self.input_pos..]);
        }
        self.input.shrinkRetainingCapacity(remaining);
        self.input_pos = 0;
    }
};

fn readUnsigned(comptime T: type, value: std.json.Value) ?T {
    if (value != .number_string) return null;
    const token = value.number_string;
    if (token.len == 0) return null;
    for (token) |byte| {
        if (byte < '0' or byte > '9') return null;
    }
    return std.fmt.parseInt(T, token, 10) catch null;
}

fn validDaemonId(text: []const u8) bool {
    if (text.len != 32) return false;
    var nonzero = false;
    for (text) |byte| {
        switch (byte) {
            '0' => {},
            '1'...'9', 'a'...'f' => nonzero = true,
            else => return false,
        }
    }
    return nonzero;
}
