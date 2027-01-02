//! Attach tests over a scripted in-process daemon.

const std = @import("std");
const client = @import("client");
const protocol = @import("protocol");
const terminal = @import("terminal");
const attach = @import("attach.zig");

const testing = std.testing;
const view: client.attach.ViewSize = .{ .cols = 20, .rows = 4 };

const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

fn makeSnapshot(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var context: u8 = 0;
    const authority = try terminal.Authority.init(allocator, view.terminalSize(), .{
        .continuation_bytes = protocol.limits.parser_continuation_max,
        .scrollback_bytes = protocol.limits.scrollback_per_pane_max,
        .image_bytes = protocol.limits.image_data_per_pane_max,
    }, .{ .context = &context, .reply = NoCallbacks.reply, .effect = NoCallbacks.effect });
    defer authority.deinit();
    try authority.write(text);
    var encoded = try authority.encodeSnapshot(allocator, 1 << 20);
    defer encoded.deinit();
    const bytes = try allocator.alloc(u8, encoded.len);
    var offset: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[offset..][0..chunk.len], chunk);
        offset += chunk.len;
    }
    return bytes;
}

fn appendFrame(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    kind: protocol.MessageType,
    stream: u64,
    sequence: u64,
    payload: []const u8,
) !void {
    const length = try protocol.encodedLen(payload.len);
    const bytes = try allocator.alloc(u8, length);
    defer allocator.free(bytes);
    _ = try protocol.encode(bytes, .{
        .message_type = kind,
        .stream_id = stream,
        .sequence = sequence,
        .payload = payload,
    });
    try list.appendSlice(allocator, bytes);
}

fn nowMs() u64 {
    var time: std.c.timespec = undefined;
    if (std.c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

const Reader = struct {
    allocator: std.mem.Allocator,
    transport: client.transport.Transport,
    decoder: protocol.Decoder,
    buffer: std.ArrayList(u8) = .empty,
    position: usize = 0,

    fn init(allocator: std.mem.Allocator, transport: client.transport.Transport) Reader {
        return .{
            .allocator = allocator,
            .transport = transport,
            .decoder = protocol.Decoder.init(protocol.limits.frame_payload_max),
        };
    }

    fn deinit(self: *Reader) void {
        self.decoder.deinit(self.allocator);
        self.buffer.deinit(self.allocator);
        self.* = undefined;
    }

    fn next(self: *Reader, timeout_ms: i32) !protocol.Frame {
        const deadline = nowMs();
        while (true) {
            var rest: []const u8 = self.buffer.items[self.position..];
            if (self.decoder.next(self.allocator, &rest) catch return error.Protocol) |frame| {
                self.position = self.buffer.items.len - rest.len;
                return frame;
            }
            if (nowMs() - deadline > @as(u64, @intCast(timeout_ms))) return error.Timeout;
            if (self.position != 0) {
                const remaining = self.buffer.items.len - self.position;
                std.mem.copyForwards(u8, self.buffer.items[0..remaining], self.buffer.items[self.position..]);
                self.buffer.shrinkRetainingCapacity(remaining);
                self.position = 0;
            }
            var polls = [_]std.posix.pollfd{.{
                .fd = self.transport.readFd() orelse return error.Closed,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            _ = std.posix.poll(&polls, timeout_ms) catch return error.Protocol;
            if (polls[0].revents == 0) return error.Timeout;
            var scratch: [4096]u8 = undefined;
            const count = self.transport.read(&scratch) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => return error.Closed,
            };
            try self.buffer.appendSlice(self.allocator, scratch[0..count]);
        }
    }

    fn send(self: *Reader, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            offset += self.transport.write(bytes[offset..]) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => return error.Closed,
            };
        }
    }
};

fn daemon(allocator: std.mem.Allocator, transport: client.transport.Transport, close_after_output: bool) void {
    var reader = Reader.init(allocator, transport);
    defer reader.deinit();
    defer transport.close();

    sendScript(&reader) catch {};
    if (close_after_output) return;
    // Hold the stream open while the client detaches.
    _ = reader.next(5000) catch {};
}

fn sendScript(reader: *Reader) !void {
    const allocator = std.heap.page_allocator;
    const hello_frame = try reader.next(5000);
    defer hello_frame.deinit(allocator);
    if (hello_frame.header.message_type != .hello) return error.Protocol;

    const welcome = try protocol.handshake.encodeWelcome(allocator, &.{
        .daemon_id = @splat(9),
        .engine_build_id = "libghostty-vt-1.0.2",
        .limits = .{},
    });
    defer allocator.free(welcome);
    var outgoing = std.ArrayList(u8).empty;
    defer outgoing.deinit(allocator);
    try appendFrame(&outgoing, allocator, .welcome, 0, 0, welcome);
    try reader.send(outgoing.items);
    outgoing.clearRetainingCapacity();

    const request_frame = try reader.next(5000);
    defer request_frame.deinit(allocator);
    if (request_frame.header.message_type != .request) return error.Protocol;

    const attached =
        "{\"request_id\":0,\"result\":{\"stream_id\":3,\"epoch\":7}}";
    try appendFrame(&outgoing, allocator, .response, 0, 0, attached);

    const snapshot = try makeSnapshot(allocator, "hello\r\n");
    defer allocator.free(snapshot);
    var begin: [20]u8 = undefined;
    const begin_payload = try protocol.binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = 7,
        .size = .{ .cols = view.cols, .rows = view.rows, .cell_w = 0, .cell_h = 0 },
        .length = snapshot.len,
    } });
    try appendFrame(&outgoing, allocator, .snapshot_begin, 3, 10, begin_payload);
    var offset: usize = 0;
    while (offset < snapshot.len) {
        const length = @min(terminal.Snapshot.chunk_bytes, snapshot.len - offset);
        try appendFrame(&outgoing, allocator, .snapshot_chunk, 3, 0, snapshot[offset..][0..length]);
        offset += length;
    }
    try appendFrame(&outgoing, allocator, .snapshot_end, 3, 0, &.{});

    // A program query must be consumed by the mirror, never forwarded.
    try appendFrame(&outgoing, allocator, .output, 3, 11, "world \x1b[6n\x07");
    try reader.send(outgoing.items);
}

fn readOutput(fd: std.posix.fd_t, allocator: std.mem.Allocator) ![]u8 {
    var out = std.ArrayList(u8).empty;
    defer out.deinit(allocator);
    var buffer: [4096]u8 = undefined;
    while (true) {
        const count = std.posix.read(fd, &buffer) catch |err| switch (err) {
            error.WouldBlock => break,
            else => return err,
        };
        if (count == 0) break;
        try out.appendSlice(allocator, buffer[0..count]);
    }
    return out.toOwnedSlice(allocator);
}

test "attach renders the mirror and never forwards a program query" {
    const pair = try client.transport.socketPair(testing.allocator);

    var input: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&input));
    defer {
        _ = std.c.close(input[0]);
        _ = std.c.close(input[1]);
    }
    var output: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&output));
    defer {
        _ = std.c.close(output[0]);
        _ = std.c.close(output[1]);
    }
    const flags = std.c.fcntl(output[0], std.c.F.GETFL);
    _ = std.c.fcntl(output[0], std.c.F.SETFL, flags | @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true })));

    const thread = try std.Thread.spawn(.{}, daemon, .{ std.heap.page_allocator, pair.b, true });

    const outcome = attach.runInner(testing.allocator, pair.a, .{
        .pane_id = 0x0123456789abcdef0123456789abcdef,
        .view_size = view,
        .input_fd = input[0],
        .output_fd = output[1],
    });
    thread.join();

    const bytes = try readOutput(output[0], testing.allocator);
    defer testing.allocator.free(bytes);
    try testing.expectEqual(attach.Reason.daemon_lost, outcome.reason);
    try testing.expect(std.mem.indexOf(u8, bytes, "hello") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, "world") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, "\x1b[6n") == null);
}

test "attach returns on the detach chord" {
    const pair = try client.transport.socketPair(testing.allocator);

    var input: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&input));
    defer {
        _ = std.c.close(input[0]);
        _ = std.c.close(input[1]);
    }
    var output: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&output));
    defer {
        _ = std.c.close(output[0]);
        _ = std.c.close(output[1]);
    }

    const written = std.c.write(input[1], "\x1cd".ptr, 2);
    try testing.expectEqual(@as(isize, 2), written);

    const thread = try std.Thread.spawn(.{}, daemon, .{ std.heap.page_allocator, pair.b, false });

    const outcome = attach.runInner(testing.allocator, pair.a, .{
        .pane_id = 1,
        .view_size = view,
        .input_fd = input[0],
        .output_fd = output[1],
    });
    thread.join();

    try testing.expectEqual(attach.Reason.detached, outcome.reason);
    try testing.expectEqual(attach.exit_ok, outcome.code);
}

/// Wait for the first rendered frame before simulating keyboard input. This
/// creates the render-then-input ordering without a sleep or a real TTY.
fn checkKeyboardAfterRender(reader: *Reader, input_fd: std.posix.fd_t, output_fd: std.posix.fd_t) !void {
    try sendScript(reader);
    var polls = [_]std.posix.pollfd{.{
        .fd = output_fd,
        .events = std.posix.POLL.IN,
        .revents = 0,
    }};
    _ = try std.posix.poll(&polls, 5000);
    if (polls[0].revents & std.posix.POLL.IN == 0) return error.RenderTimeout;
    // Wait for the first INPUT before writing again. The reads cannot
    // coalesce, so this also catches replay of a previous keyboard buffer.
    try testing.expectEqual(@as(isize, 1), std.c.write(input_fd, "x".ptr, 1));
    try expectKeyboardFrame(reader, 1, "x");
    try testing.expectEqual(@as(isize, 1), std.c.write(input_fd, "y".ptr, 1));
    try expectKeyboardFrame(reader, 2, "y");
}

fn expectKeyboardFrame(reader: *Reader, sequence: u64, expected: []const u8) !void {
    // Attach/output acknowledgements may precede the actual input.
    for (0..16) |_| {
        const frame = try reader.next(5000);
        defer frame.deinit(reader.allocator);
        if (frame.header.message_type != .input) continue;
        try testing.expectEqual(@as(u64, 3), frame.header.stream_id);
        try testing.expectEqual(sequence, frame.header.sequence);
        try testing.expectEqualStrings(expected, frame.payload);
        return;
    }
    return error.MissingInput;
}

fn keyboardDaemon(
    transport: client.transport.Transport,
    input_fd: std.posix.fd_t,
    output_fd: std.posix.fd_t,
    failure: *?anyerror,
) void {
    var reader = Reader.init(std.heap.page_allocator, transport);
    defer reader.deinit();
    defer transport.close();
    checkKeyboardAfterRender(&reader, input_fd, output_fd) catch |err| {
        failure.* = err;
    };
}

test "attach forwards only keyboard bytes after rendering a frame" {
    const pair = try client.transport.socketPair(testing.allocator);
    var input: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&input));
    defer {
        _ = std.c.close(input[0]);
        _ = std.c.close(input[1]);
    }
    var output: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&output));
    defer {
        _ = std.c.close(output[0]);
        _ = std.c.close(output[1]);
    }

    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, keyboardDaemon, .{
        pair.b, input[1], output[0], &failure,
    });
    const outcome = attach.runInner(testing.allocator, pair.a, .{
        .pane_id = 1,
        .view_size = view,
        .input_fd = input[0],
        .output_fd = output[1],
    });
    thread.join();

    if (failure) |err| return err;
    try testing.expectEqual(attach.Reason.daemon_lost, outcome.reason);
}
