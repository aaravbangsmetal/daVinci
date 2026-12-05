//! One bounded synchronous control round-trip for the C ABI app wrapper.
//!
//! The streaming connection owns pane subscriptions. Control methods such as
//! `window.list` and `window.create` are request/response only, so the app can
//! open a short-lived connection for them without disturbing live input or
//! frame ordering.

const std = @import("std");
const protocol = @import("protocol");
const connection_mod = @import("connection.zig");
const transport_mod = @import("transport.zig");

const c = std.c;

const handshake_timeout_ms: u64 = 2_000;
const request_timeout_ms: u64 = 10_000;

pub const Error = error{
    NotConnected,
    Timeout,
    EndOfStream,
    Protocol,
    UnknownMethod,
    ResponseTooLarge,
} || std.mem.Allocator.Error;

/// Sends one request over a fresh local connection and appends the raw
/// RESPONSE payload to `out`. The caller validates the method-specific result.
pub fn request(
    allocator: std.mem.Allocator,
    socket_path: []const u8,
    request_id: u64,
    method: []const u8,
    params: []const u8,
    out: *std.ArrayList(u8),
) anyerror!void {
    var transport = transport_mod.connectUnix(allocator, socket_path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotConnected,
    };
    defer transport.close();
    try requestTransport(allocator, transport, request_id, method, params, out);
}

/// Sends one request over an already-open transport. A remote daemon reaches
/// this through the same `davincid bridge` stream the SSH connection uses, so
/// the request bytes and framing are identical to the local path.
pub fn requestTransport(
    allocator: std.mem.Allocator,
    transport: transport_mod.Transport,
    request_id: u64,
    method: []const u8,
    params: []const u8,
    out: *std.ArrayList(u8),
) anyerror!void {
    if (method.len == 0) return error.Protocol;
    const known = std.meta.stringToEnum(protocol.control.Method, method) orelse
        return error.UnknownMethod;
    const read_fd = transport.readFd();
    const write_fd = transport.writeFd();

    var inbound: std.ArrayList(u8) = .empty;
    defer inbound.deinit(allocator);
    var decoder = protocol.Decoder.init(protocol.limits.control_json_max);
    defer decoder.deinit(allocator);

    const offer: protocol.handshake.HelloOffer = .{
        .min_version = protocol.handshake.version_min,
        .max_version = protocol.handshake.version_max,
        .client_kind = .app,
        .engine_build_id = connection_mod.engine_build_id,
    };
    const hello = try protocol.handshake.encodeHello(allocator, &offer);
    defer allocator.free(hello);
    try writeFrame(allocator, transport, write_fd, .{ .message_type = .hello, .payload = hello }, handshake_timeout_ms);

    const welcome_frame = try readFrame(allocator, transport, read_fd, &inbound, &decoder, handshake_timeout_ms);
    defer welcome_frame.deinit(allocator);
    if (welcome_frame.header.message_type != .welcome) return error.Protocol;
    const welcome = protocol.handshake.decodeWelcome(allocator, welcome_frame) catch return error.Protocol;
    defer welcome.deinit();
    if (welcome.version != protocol.handshake.version) return error.Protocol;

    const payload = if (params.len == 0)
        try std.fmt.allocPrint(
            allocator,
            "{{\"request_id\":{d},\"method\":\"{s}\",\"params\":{{}}}}",
            .{ request_id, method },
        )
    else
        try std.fmt.allocPrint(
            allocator,
            "{{\"request_id\":{d},\"method\":\"{s}\",\"params\":{s}}}",
            .{ request_id, method, params },
        );
    defer allocator.free(payload);
    if (payload.len > protocol.limits.control_json_max) return error.ResponseTooLarge;

    try writeFrame(allocator, transport, write_fd, .{ .message_type = .request, .payload = payload }, request_timeout_ms);

    while (true) {
        const frame = try readFrame(allocator, transport, read_fd, &inbound, &decoder, request_timeout_ms);
        defer frame.deinit(allocator);
        switch (frame.header.message_type) {
            .event => continue,
            .response => {
                const pending: protocol.control.PendingRequest = .{
                    .request_id = request_id,
                    .method = known,
                    .wait_kind = null,
                };
                const response = protocol.control.decodeResponse(allocator, welcome.version, frame, pending) catch
                    return error.Protocol;
                defer response.deinit();
                try out.appendSlice(allocator, frame.payload);
                return;
            },
            else => return error.Protocol,
        }
    }
}

fn writeFrame(
    allocator: std.mem.Allocator,
    transport: transport_mod.Transport,
    fd: ?c.fd_t,
    outgoing: protocol.Outgoing,
    timeout_ms: u64,
) anyerror!void {
    const total = protocol.encodedLen(outgoing.payload.len) catch return error.Protocol;
    const buffer = try allocator.alloc(u8, total);
    defer allocator.free(buffer);
    const bytes = protocol.encode(buffer, outgoing) catch return error.Protocol;

    const deadline = connection_mod.monotonicMs() + timeout_ms;
    var offset: usize = 0;
    while (offset < bytes.len) {
        const count = transport.write(bytes[offset..]) catch |err| switch (err) {
            error.WouldBlock => {
                try wait(fd, c.POLL.OUT, deadline);
                continue;
            },
            else => return error.EndOfStream,
        };
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn readFrame(
    allocator: std.mem.Allocator,
    transport: transport_mod.Transport,
    fd: ?c.fd_t,
    inbound: *std.ArrayList(u8),
    decoder: *protocol.Decoder,
    timeout_ms: u64,
) anyerror!protocol.Frame {
    const deadline = connection_mod.monotonicMs() + timeout_ms;
    while (true) {
        var rest: []const u8 = inbound.items;
        const maybe = decoder.next(allocator, &rest) catch return error.Protocol;
        const consumed = inbound.items.len - rest.len;
        if (maybe) |frame| {
            const remaining = inbound.items.len - consumed;
            if (remaining != 0) {
                std.mem.copyForwards(u8, inbound.items[0..remaining], inbound.items[consumed..]);
            }
            inbound.shrinkRetainingCapacity(remaining);
            return frame;
        }
        inbound.clearRetainingCapacity();

        var scratch: [4096]u8 = undefined;
        while (true) {
            const count = transport.read(&scratch) catch |err| switch (err) {
                error.WouldBlock => {
                    try wait(fd, c.POLL.IN, deadline);
                    continue;
                },
                error.EndOfStream => return error.EndOfStream,
                error.Failed => return error.Protocol,
            };
            if (count == 0) return error.EndOfStream;
            try inbound.appendSlice(allocator, scratch[0..count]);
            break;
        }
    }
}

fn wait(fd: ?c.fd_t, events: i16, deadline: u64) Error!void {
    const descriptor = fd orelse return error.Timeout;
    while (true) {
        const now = connection_mod.monotonicMs();
        if (now >= deadline) return error.Timeout;
        var pollfd = [_]c.pollfd{.{ .fd = descriptor, .events = events, .revents = 0 }};
        const result = c.poll(&pollfd, 1, @intCast(deadline - now));
        if (result > 0) return;
        if (result == 0) return error.Timeout;
        if (c.errno(@as(c_int, -1)) == .INTR) continue;
        return error.Protocol;
    }
}

test {
    _ = @import("control-test.zig");
}
