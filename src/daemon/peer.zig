//! One authenticated socket peer: bounded framing, the HELLO/WELCOME
//! bootstrap and an ordered, bounded outgoing queue.
//!
//! The connection never interprets application methods. Its owner supplies a
//! handler for ready frames and is responsible for per-connection tables.

const std = @import("std");
const c = std.c;
const protocol = @import("protocol");
const limits = protocol.limits;
const handshake = @import("handshake.zig");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    daemon_id: [16]u8,
    engine_build_id: []const u8 = handshake.default_engine_build_id,
    advertised_limits: handshake.Limits = .{},
    /// Absolute monotonic deadlines, in milliseconds.
    handshake_deadline_ms: u64 = limits.handshake_deadline_ms,
    partial_frame_deadline_ms: u64 = limits.partial_frame_deadline_ms,
    outgoing_max: usize = limits.live_queue_per_client_max,
    /// Bytes one peer may move per loop turn, so a flooding peer cannot
    /// starve the listener or other peers.
    read_budget: usize = limits.pty_read_budget,
    write_budget: usize = limits.pty_read_budget,
};

pub const Error = error{
    EndOfStream,
    Disconnected,
    ReadFailed,
    WriteFailed,
    Deadline,
    QueueFull,
    UnexpectedHandshake,
    NotHello,
    Stale,
};

pub const State = enum { awaiting_hello, ready, closed };

pub const Connection = struct {
    fd: c.fd_t,
    options: Options,
    decoder: protocol.Decoder,
    state: State = .awaiting_hello,
    version: u32 = 0,
    engine_matches: bool = false,
    handshake_deadline: u64,
    frame_started: ?u64 = null,
    handshake_done: bool = false,
    outgoing: std.ArrayList(u8) = .empty,
    outgoing_offset: usize = 0,

    pub fn init(fd: c.fd_t, options: Options, now_ms: u64) Connection {
        return .{
            .fd = fd,
            .options = options,
            .decoder = protocol.Decoder.init(limits.frame_payload_max),
            .handshake_deadline = now_ms + options.handshake_deadline_ms,
        };
    }

    pub fn deinit(self: *Connection, gpa: Allocator) void {
        self.decoder.deinit(gpa);
        self.outgoing.deinit(gpa);
        _ = c.close(self.fd);
        self.* = undefined;
    }

    pub fn hasPendingWrite(self: *const Connection) bool {
        return self.outgoing_offset < self.outgoing.items.len;
    }

    pub fn nextDeadline(self: *const Connection) ?u64 {
        var earliest: ?u64 = null;
        if (!self.handshake_done and self.state != .closed)
            earliest = self.handshake_deadline;
        if (self.frame_started) |started| {
            const deadline = started + self.options.partial_frame_deadline_ms;
            earliest = if (earliest) |current| @min(current, deadline) else deadline;
        }
        return earliest;
    }

    pub fn expired(self: *const Connection, now_ms: u64) bool {
        const deadline = self.nextDeadline() orelse return false;
        return now_ms >= deadline;
    }

    /// Reads until would-block, dispatching every complete ready frame.
    /// `handler.onFrame(connection, frame)` runs before the frame is freed.
    pub fn onReadable(self: *Connection, gpa: Allocator, scratch: []u8, now_ms: u64, handler: anytype) !void {
        if (self.state == .closed) return Error.Stale;
        if (self.expired(now_ms)) return Error.Deadline;

        var total: usize = 0;
        while (total < self.options.read_budget) {
            const want = @min(scratch.len, self.options.read_budget - total);
            const count = c.read(self.fd, scratch.ptr, want);
            if (count > 0) {
                total += @intCast(count);
                try self.consume(gpa, scratch[0..@intCast(count)], now_ms, handler);
                continue;
            }
            if (count == 0) return Error.EndOfStream;
            switch (c.errno(count)) {
                .AGAIN => return,
                .INTR => continue,
                .CONNRESET, .NOTCONN => return Error.Disconnected,
                else => return Error.ReadFailed,
            }
        }
    }

    fn consume(self: *Connection, gpa: Allocator, bytes: []const u8, now_ms: u64, handler: anytype) !void {
        var input = bytes;
        while (true) {
            const maybe = self.decoder.next(gpa, &input) catch |err| {
                self.state = .closed;
                return err;
            };
            const frame = maybe orelse {
                self.noteFrameState(now_ms);
                return;
            };
            // A complete frame starts the next frame's deadline from scratch.
            self.frame_started = null;
            defer frame.deinit(gpa);
            self.handleFrame(gpa, frame, handler) catch |err| {
                self.state = .closed;
                return err;
            };
        }
    }

    fn noteFrameState(self: *Connection, now_ms: u64) void {
        if (self.decoder.inFrame()) {
            if (self.frame_started == null) self.frame_started = now_ms;
        } else {
            self.frame_started = null;
        }
    }

    fn handleFrame(self: *Connection, gpa: Allocator, frame: protocol.Frame, handler: anytype) !void {
        switch (self.state) {
            .closed => return Error.Stale,
            .awaiting_hello => {
                const hello = handshake.decodeHello(gpa, frame) catch |err| switch (err) {
                    error.NotHello => return Error.NotHello,
                    else => return err,
                };
                defer hello.deinit();
                self.version = try handshake.selectVersion(&hello);
                self.engine_matches = handshake.engineMatches(&hello, self.options.engine_build_id);

                const payload = try handshake.encodeWelcome(gpa, &.{
                    .daemon_id = self.options.daemon_id,
                    .engine_build_id = self.options.engine_build_id,
                    .limits = self.options.advertised_limits,
                });
                defer gpa.free(payload);
                try self.queue(gpa, .{ .message_type = .welcome, .payload = payload });
                self.state = .ready;
                // Put the complete WELCOME ahead of any pipelined application
                // frame before the owner dispatches it.
                _ = try self.flush();
            },
            .ready => {
                if (frame.header.message_type == .hello or frame.header.message_type == .welcome)
                    return Error.UnexpectedHandshake;
                try handler.onFrame(self, frame);
            },
        }
    }

    /// Queues one frame without copying the payload twice. The queue length
    /// is bounded; callers resynchronize instead of growing past it.
    pub fn queue(self: *Connection, gpa: Allocator, outgoing: protocol.Outgoing) !void {
        self.compact();
        const header = try protocol.encodeHeader(outgoing);
        const length = protocol.header_len + outgoing.payload.len;
        if (self.pendingBytes() + length > self.options.outgoing_max) return Error.QueueFull;
        try self.outgoing.ensureUnusedCapacity(gpa, length);
        self.outgoing.appendSliceAssumeCapacity(&header);
        self.outgoing.appendSliceAssumeCapacity(outgoing.payload);
    }

    /// Writes as much as the nonblocking socket accepts. Returns true when
    /// the queue is empty. A partial write keeps the offset for next turn.
    pub fn flush(self: *Connection) !bool {
        var written: usize = 0;
        while (self.outgoing_offset < self.outgoing.items.len) {
            if (written >= self.options.write_budget) return false;
            const bytes = self.outgoing.items[self.outgoing_offset..];
            const want = @min(bytes.len, self.options.write_budget - written);
            const count = c.write(self.fd, bytes.ptr, want);
            if (count > 0) {
                self.outgoing_offset += @intCast(count);
                written += @intCast(count);
                continue;
            }
            if (count == 0) return false;
            switch (c.errno(count)) {
                .AGAIN => return false,
                .INTR => continue,
                .PIPE, .CONNRESET, .NOTCONN => return Error.Disconnected,
                else => return Error.WriteFailed,
            }
        }
        self.outgoing.clearRetainingCapacity();
        self.outgoing_offset = 0;
        if (self.state == .ready) self.handshake_done = true;
        return true;
    }

    fn pendingBytes(self: *const Connection) usize {
        return self.outgoing.items.len - self.outgoing_offset;
    }

    fn compact(self: *Connection) void {
        if (self.outgoing_offset == 0) return;
        if (self.outgoing_offset < 64 * 1024 and self.outgoing_offset * 2 < self.outgoing.items.len) return;
        const keep = self.outgoing.items.len - self.outgoing_offset;
        std.mem.copyForwards(u8, self.outgoing.items[0..keep], self.outgoing.items[self.outgoing_offset..]);
        self.outgoing.shrinkRetainingCapacity(keep);
        self.outgoing_offset = 0;
    }
};

pub fn monotonicMs() u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

const testing = std.testing;
const encoder = protocol.encoder;

const Recorder = struct {
    frames: usize = 0,
    last_type: ?protocol.MessageType = null,

    pub fn onFrame(self: *Recorder, _: *Connection, frame: protocol.Frame) !void {
        self.frames += 1;
        self.last_type = frame.header.message_type;
    }
};

const fixture = struct {
    fn pair() ![2]c.fd_t {
        var fds: [2]c.fd_t = undefined;
        const result = c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &fds);
        if (result != 0) return error.SocketPair;
        for (fds) |fd| {
            _ = c.fcntl(fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true })));
            _ = c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
        }
        return fds;
    }

    fn send(fd: c.fd_t, message_type: protocol.MessageType, payload: []const u8) !void {
        var buffer: [4096]u8 = undefined;
        const bytes = try encoder.encode(&buffer, .{ .message_type = message_type, .payload = payload });
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
            if (count > 0) {
                offset += @intCast(count);
                continue;
            }
            if (count < 0 and c.errno(count) == .AGAIN) {
                sleepMs(1);
                continue;
            }
            return error.WriteFailed;
        }
    }

    fn hello(allocator: Allocator, engine: []const u8) ![]u8 {
        return std.json.Stringify.valueAlloc(allocator, .{
            .min_version = 0,
            .max_version = 0,
            .client_kind = "app",
            .engine_build_id = engine,
        }, .{});
    }
};

fn sleepMs(ms: u64) void {
    const request: c.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = c.nanosleep(&request, null);
}

fn readFrame(allocator: Allocator, fd: c.fd_t) !protocol.Frame {
    var scratch: [4096]u8 = undefined;
    var decoder = protocol.Decoder.init(limits.control_json_max);
    defer decoder.deinit(allocator);
    const deadline = monotonicMs() + 2_000;
    while (monotonicMs() < deadline) {
        const count = c.read(fd, &scratch, scratch.len);
        if (count > 0) {
            var rest: []const u8 = scratch[0..@intCast(count)];
            if (try decoder.next(allocator, &rest)) |frame| return frame;
            continue;
        }
        if (count < 0 and c.errno(count) == .AGAIN) {
            sleepMs(1);
            continue;
        }
        return error.ReadFailed;
    }
    return error.Timeout;
}

test "peer completes the handshake before dispatching application frames" {
    const fds = try fixture.pair();
    var connection = Connection.init(fds[0], .{
        .daemon_id = @splat(1),
        .engine_build_id = "engine-a",
    }, monotonicMs());
    defer connection.deinit(testing.allocator);
    var scratch: [4096]u8 = undefined;
    var recorder: Recorder = .{};

    const payload = try fixture.hello(testing.allocator, "engine-a");
    defer testing.allocator.free(payload);
    try fixture.send(fds[1], .hello, payload);
    try connection.onReadable(testing.allocator, &scratch, monotonicMs(), &recorder);
    try testing.expectEqual(State.ready, connection.state);
    try testing.expect(connection.engine_matches);
    try testing.expectEqual(@as(usize, 0), recorder.frames);
    try testing.expect(try connection.flush());

    const welcome = try readFrame(testing.allocator, fds[1]);
    defer welcome.deinit(testing.allocator);
    try testing.expectEqual(protocol.MessageType.welcome, welcome.header.message_type);
    const parsed = try protocol.control.parseObject(testing.allocator, welcome.payload);
    defer parsed.deinit();
    try testing.expectEqualStrings("engine-a", parsed.value.object.get("engine_build_id").?.string);
    try testing.expectEqualStrings("01010101010101010101010101010101", parsed.value.object.get("daemon_id").?.string);
}

test "a mismatched engine is reported but control frames remain valid" {
    const fds = try fixture.pair();
    var connection = Connection.init(fds[0], .{
        .daemon_id = @splat(2),
        .engine_build_id = "engine-a",
    }, monotonicMs());
    defer connection.deinit(testing.allocator);
    var scratch: [4096]u8 = undefined;
    var recorder: Recorder = .{};

    const payload = try fixture.hello(testing.allocator, "engine-b");
    defer testing.allocator.free(payload);
    try fixture.send(fds[1], .hello, payload);
    try connection.onReadable(testing.allocator, &scratch, monotonicMs(), &recorder);
    try testing.expectEqual(State.ready, connection.state);
    try testing.expect(!connection.engine_matches);
    try testing.expect(try connection.flush());
    const welcome = try readFrame(testing.allocator, fds[1]);
    defer welcome.deinit(testing.allocator);
    try testing.expectEqual(protocol.MessageType.welcome, welcome.header.message_type);
}

test "application frames before HELLO and repeated handshakes are rejected" {
    const fds = try fixture.pair();
    var connection = Connection.init(fds[0], .{ .daemon_id = @splat(3) }, monotonicMs());
    defer connection.deinit(testing.allocator);
    var scratch: [4096]u8 = undefined;
    var recorder: Recorder = .{};

    try fixture.send(fds[1], .request, "{}");
    try testing.expectError(Error.NotHello, connection.onReadable(testing.allocator, &scratch, monotonicMs(), &recorder));
    try testing.expectEqual(State.closed, connection.state);

    const other = try fixture.pair();
    var second = Connection.init(other[0], .{ .daemon_id = @splat(4) }, monotonicMs());
    defer second.deinit(testing.allocator);
    const payload = try fixture.hello(testing.allocator, handshake.default_engine_build_id);
    defer testing.allocator.free(payload);
    try fixture.send(other[1], .hello, payload);
    try second.onReadable(testing.allocator, &scratch, monotonicMs(), &recorder);
    try testing.expect(try second.flush());
    try fixture.send(other[1], .hello, payload);
    try testing.expectError(Error.UnexpectedHandshake, second.onReadable(testing.allocator, &scratch, monotonicMs(), &recorder));
    _ = c.close(other[1]);
}

test "one byte at a time still completes the handshake and application frames" {
    const fds = try fixture.pair();
    var connection = Connection.init(fds[0], .{ .daemon_id = @splat(5) }, monotonicMs());
    defer connection.deinit(testing.allocator);
    var scratch: [4096]u8 = undefined;
    var recorder: Recorder = .{};

    const payload = try fixture.hello(testing.allocator, handshake.default_engine_build_id);
    defer testing.allocator.free(payload);
    var buffer: [2048]u8 = undefined;
    const hello_bytes = try encoder.encode(&buffer, .{ .message_type = .hello, .payload = payload });
    for (0..hello_bytes.len) |index| {
        const one = hello_bytes[index..][0..1];
        const count = c.write(fds[1], one.ptr, one.len);
        try testing.expectEqual(@as(isize, 1), count);
        try connection.onReadable(testing.allocator, &scratch, monotonicMs(), &recorder);
    }
    try testing.expectEqual(State.ready, connection.state);
    try testing.expect(try connection.flush());
    const welcome = try readFrame(testing.allocator, fds[1]);
    defer welcome.deinit(testing.allocator);

    try fixture.send(fds[1], .request, "{\"request_id\":0,\"method\":\"server.status\",\"params\":{}}");
    try connection.onReadable(testing.allocator, &scratch, monotonicMs(), &recorder);
    try testing.expectEqual(@as(usize, 1), recorder.frames);
    try testing.expectEqual(protocol.MessageType.request, recorder.last_type.?);
}

test "deadlines use absolute monotonic time and do not slide" {
    const fds = try fixture.pair();
    var connection = Connection.init(fds[0], .{
        .daemon_id = @splat(6),
        .handshake_deadline_ms = 2_000,
        .partial_frame_deadline_ms = 10_000,
    }, 1_000);
    defer connection.deinit(testing.allocator);
    var scratch: [4096]u8 = undefined;
    var recorder: Recorder = .{};

    try testing.expect(!connection.expired(2_999));
    try testing.expect(connection.expired(3_000));
    try testing.expectError(Error.Deadline, connection.onReadable(testing.allocator, &scratch, 3_000, &recorder));

    const payload = try fixture.hello(testing.allocator, handshake.default_engine_build_id);
    defer testing.allocator.free(payload);
    try fixture.send(fds[1], .hello, payload);
    try connection.onReadable(testing.allocator, &scratch, 1_500, &recorder);
    try testing.expectEqual(State.ready, connection.state);
    try testing.expect(try connection.flush());
    try testing.expectEqual(@as(?u64, null), connection.nextDeadline());

    var dummy: [10]u8 = @splat(0);
    const header = try protocol.encodeHeader(.{ .message_type = .request, .payload = &dummy });
    const half = header.len / 2;
    try testing.expectEqual(@as(isize, @intCast(half)), c.write(fds[1], header[0..half].ptr, half));
    try connection.onReadable(testing.allocator, &scratch, 1_500, &recorder);
    try testing.expect(connection.frame_started != null);
    try testing.expect(!connection.expired(11_499));
    try testing.expect(connection.expired(11_500));
}

test "the outgoing queue is bounded before it copies a payload" {
    const fds = try fixture.pair();
    var connection = Connection.init(fds[0], .{
        .daemon_id = @splat(7),
        .outgoing_max = 64,
    }, monotonicMs());
    defer connection.deinit(testing.allocator);
    var payload: [100]u8 = @splat('x');
    try testing.expectError(Error.QueueFull, connection.queue(testing.allocator, .{
        .message_type = .event,
        .payload = &payload,
    }));
    try testing.expectEqual(@as(usize, 0), connection.outgoing.items.len);
}
