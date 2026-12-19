//! `davincid bridge`: a transparent byte transport between stdin/stdout and the
//! local daemon socket.
//!
//! The bridge owns no protocol state. It copies bytes unchanged, starts a
//! daemon when the socket is absent, half-closes on stdin EOF and applies
//! backpressure with one bounded buffer per direction. Only diagnostics go to
//! stderr; stdout carries protocol bytes alone.

const std = @import("std");
const c = std.c;
const socket = @import("socket.zig");
const pty = @import("pty");

const relay_buffer_bytes: usize = 64 * 1024;
const start_timeout_ms: u64 = 5_000;
const retry_ms: u64 = 10;

pub const Config = struct {
    input_fd: c.fd_t = 0,
    output_fd: c.fd_t = 1,
    start_daemon: bool = true,
    /// Used by tests. When null the account home determines the path.
    socket_path: ?[:0]const u8 = null,
};

/// Entry point for `davincid bridge`.
pub fn run(init: std.process.Init.Minimal) u8 {
    return serve(init.environ.block.slice.ptr, .{});
}

fn serve(envp: [*:null]const ?[*:0]const u8, config: Config) u8 {
    socket.ignoreSigpipe() catch {
        report("could not ignore SIGPIPE");
        return 1;
    };

    var home_buffer: [c.PATH_MAX]u8 = undefined;
    var path_buffer: [c.PATH_MAX]u8 = undefined;
    const path = config.socket_path orelse if (std.c.getenv("DAVINCI_SOCKET")) |value|
        std.mem.span(value)
    else blk: {
        const home = socket.accountHome(&home_buffer) catch |err| {
            report(@errorName(err));
            return 1;
        };
        break :blk socket.pathForHome(home, &path_buffer) catch |err| {
            report(@errorName(err));
            return 1;
        };
    };

    const fd = connectOrStart(envp, path, config.start_daemon) catch |err| {
        report(@errorName(err));
        return 1;
    };
    defer _ = c.close(fd);

    relay(fd, config.input_fd, config.output_fd) catch |err| {
        report(@errorName(err));
        return 1;
    };
    return 0;
}

fn report(message: []const u8) void {
    std.debug.print("davincid bridge: {s}\n", .{message});
}

/// Connects, starting the daemon when it is not yet listening.
fn connectOrStart(envp: [*:null]const ?[*:0]const u8, path: [:0]const u8, start: bool) !c.fd_t {
    if (connectOnce(path)) |fd| return fd else |err| switch (err) {
        error.NoSocket, error.Refused, error.Interrupted => {},
        else => return err,
    }
    if (!start) return error.NotRunning;

    try spawnDaemon(envp, path);
    const deadline = nowMs() + start_timeout_ms;
    while (nowMs() < deadline) {
        sleepMs(retry_ms);
        if (connectOnce(path)) |fd| return fd else |err| switch (err) {
            error.NoSocket, error.Refused, error.Interrupted => {},
            else => return err,
        }
    }
    return error.StartTimeout;
}

const ConnectError = error{
    Socket,
    SocketPathTooLong,
    NoSocket,
    Refused,
    Interrupted,
    Connect,
    Fcntl,
};

fn connectOnce(path: [:0]const u8) ConnectError!c.fd_t {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);

    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0) catch
        return error.SocketPathTooLong;
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);

    if (c.connect(fd, @ptrCast(&address), address.len) != 0) {
        return switch (c.errno(@as(c_int, -1))) {
            .NOENT => error.NoSocket,
            .CONNREFUSED => error.Refused,
            .INTR => error.Interrupted,
            else => error.Connect,
        };
    }
    try setNonblocking(fd);
    if (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) < 0) return error.Fcntl;
    return fd;
}

fn setNonblocking(fd: c.fd_t) ConnectError!void {
    const flags = c.fcntl(fd, c.F.GETFL, @as(c_int, 0));
    if (flags < 0) return error.Fcntl;
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    if (c.fcntl(fd, c.F.SETFL, flags | nonblock) < 0) return error.Fcntl;
}

/// Starts the daemon with the same allowlist a pane uses. The environment that
/// started the bridge may hold agent configuration, session ids and secrets;
/// the daemon's environment reaches every pane, so it must not carry them.
fn spawnDaemon(envp: [*:null]const ?[*:0]const u8, path: [:0]const u8) !void {
    var buffer: [4096]u8 = undefined;
    const executable = try selfExecutable(&buffer);

    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const env = try daemonEnvironment(allocator, envp, path);

    const pointers = try allocator.allocSentinel(?[*:0]const u8, env.len, null);
    for (env, 0..) |item, slot| pointers[slot] = item.ptr;
    _ = try spawnExecutable(executable, pointers.ptr);
}

/// The environment the daemon starts with when the bridge auto-starts it.
/// `davincid` reads only DAVINCI_SOCKET from its environment; the rest is the
/// same allowlist a pane uses, so locale, time zone, TMPDIR and the SSH agent
/// socket keep working without carrying the launching shell's state.
fn daemonEnvironment(
    allocator: std.mem.Allocator,
    envp: [*:null]const ?[*:0]const u8,
    path: [:0]const u8,
) ![]const [:0]const u8 {
    var env: std.ArrayList([:0]const u8) = .empty;
    try env.append(allocator, try std.fmt.allocPrintSentinel(allocator, "DAVINCI_SOCKET={s}", .{path}, 0));
    try env.append(allocator, "PATH=" ++ pty.default_path);
    var has_locale = false;
    var index: usize = 0;
    while (envp[index]) |entry| : (index += 1) {
        const bytes = std.mem.span(entry);
        const end = std.mem.indexOfScalar(u8, bytes, '=') orelse continue;
        if (end == 0) continue;
        const key = bytes[0..end];
        if (!pty.allowsInherited(key, bytes[end + 1 ..])) continue;
        if (pty.localeFromInherited(key)) has_locale = true;
        try env.append(allocator, try allocator.dupeSentinel(u8, bytes, 0));
    }
    if (!has_locale) try env.append(allocator, "LANG=en_US.UTF-8");
    return env.items;
}

fn selfExecutable(buffer: []u8) ![:0]const u8 {
    var size: u32 = @intCast(buffer.len);
    if (c._NSGetExecutablePath(buffer.ptr, &size) != 0) return error.ExecutablePath;
    const length = std.mem.indexOfScalar(u8, buffer, 0) orelse return error.ExecutablePath;
    return buffer[0..length :0];
}

/// Spawns `executable` in a new session with stdin and stdout on /dev/null, so
/// the daemon cannot write to the bridge's stdout and survives its terminal.
/// stderr stays inherited for startup diagnostics. The caller may ignore the
/// pid; the daemon outlives the bridge.
fn spawnExecutable(
    executable: [:0]const u8,
    envp: [*:null]const ?[*:0]const u8,
) !c.pid_t {
    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.SpawnActions;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);

    const devnull = c.open("/dev/null", .{ .ACCMODE = .RDWR });
    if (devnull < 0) return error.OpenDevNull;
    defer _ = c.close(devnull);
    if (c.posix_spawn_file_actions_adddup2(&actions, devnull, 0) != 0) return error.SpawnActions;
    if (c.posix_spawn_file_actions_adddup2(&actions, devnull, 1) != 0) return error.SpawnActions;

    var attributes: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attributes) != 0) return error.SpawnAttributes;
    defer _ = c.posix_spawnattr_destroy(&attributes);
    if (c.posix_spawnattr_setflags(&attributes, .{ .SETSID = true }) != 0) return error.SpawnAttributes;

    var pid: c.pid_t = undefined;
    const argv = [_:null]?[*:0]const u8{ executable.ptr, null };
    if (c.posix_spawn(&pid, executable.ptr, &actions, &attributes, &argv, envp) != 0)
        return error.Spawn;
    return pid;
}

const Watch = enum { socket, input, output };

/// Copies bytes until the socket reaches EOF and every byte has been written.
fn relay(socket_fd: c.fd_t, input_fd: c.fd_t, output_fd: c.fd_t) !void {
    try setNonblocking(socket_fd);

    var state: Relay = .{ .socket_fd = socket_fd, .input_fd = input_fd, .output_fd = output_fd };
    while (true) {
        if (state.socket_eof and state.pendingOutput() == 0) return;
        if (!state.socket_write_shutdown and state.input_eof and state.pendingInput() == 0)
            state.shutdownWrite();

        var fds: [3]c.pollfd = undefined;
        var kinds: [3]Watch = undefined;
        var count: usize = 0;

        var socket_events: i16 = 0;
        if (state.pendingInput() != 0) socket_events |= c.POLL.OUT;
        if (!state.socket_eof and state.pendingOutput() == 0) socket_events |= c.POLL.IN;
        if (socket_events != 0) {
            fds[count] = .{ .fd = socket_fd, .events = socket_events, .revents = 0 };
            kinds[count] = .socket;
            count += 1;
        }
        if (!state.input_eof and state.pendingInput() == 0) {
            fds[count] = .{ .fd = input_fd, .events = c.POLL.IN, .revents = 0 };
            kinds[count] = .input;
            count += 1;
        }
        if (state.pendingOutput() != 0) {
            fds[count] = .{ .fd = output_fd, .events = c.POLL.OUT, .revents = 0 };
            kinds[count] = .output;
            count += 1;
        }

        const ready = c.poll(&fds, @intCast(count), -1);
        if (ready < 0) {
            if (c.errno(ready) == .INTR) continue;
            return error.Poll;
        }
        if (ready == 0) continue;

        for (fds[0..count], kinds[0..count]) |pollfd, kind| {
            const flags = pollfd.revents;
            if (flags & (c.POLL.IN | c.POLL.OUT | c.POLL.ERR | c.POLL.HUP | c.POLL.NVAL) == 0)
                continue;
            switch (kind) {
                .input => try state.readInput(),
                .socket => {
                    try state.writeSocket();
                    try state.readSocket();
                },
                .output => try state.writeOutput(),
            }
        }
    }
}

const Relay = struct {
    socket_fd: c.fd_t,
    input_fd: c.fd_t,
    output_fd: c.fd_t,
    input_buffer: [relay_buffer_bytes]u8 = undefined,
    input_length: usize = 0,
    input_offset: usize = 0,
    output_buffer: [relay_buffer_bytes]u8 = undefined,
    output_length: usize = 0,
    output_offset: usize = 0,
    input_eof: bool = false,
    socket_eof: bool = false,
    socket_write_shutdown: bool = false,

    fn pendingInput(self: *const Relay) usize {
        return self.input_length - self.input_offset;
    }

    fn pendingOutput(self: *const Relay) usize {
        return self.output_length - self.output_offset;
    }

    fn clearInput(self: *Relay) void {
        self.input_length = 0;
        self.input_offset = 0;
    }

    fn clearOutput(self: *Relay) void {
        self.output_length = 0;
        self.output_offset = 0;
    }

    fn shutdownWrite(self: *Relay) void {
        self.socket_write_shutdown = true;
        while (c.shutdown(self.socket_fd, c.SHUT.WR) != 0) {
            if (c.errno(@as(c_int, -1)) != .INTR) return;
        }
    }

    fn readInput(self: *Relay) !void {
        if (self.input_eof or self.pendingInput() != 0) return;
        const count = c.read(self.input_fd, &self.input_buffer, self.input_buffer.len);
        if (count > 0) {
            self.input_length = @intCast(count);
            self.input_offset = 0;
            return;
        }
        if (count == 0) {
            self.input_eof = true;
            return;
        }
        switch (c.errno(count)) {
            .AGAIN, .INTR => return,
            else => return error.ReadInput,
        }
    }

    fn writeSocket(self: *Relay) !void {
        while (self.pendingInput() != 0) {
            const bytes = self.input_buffer[self.input_offset..self.input_length];
            const count = c.write(self.socket_fd, bytes.ptr, bytes.len);
            if (count > 0) {
                self.input_offset += @intCast(count);
                continue;
            }
            if (count == 0) {
                self.clearInput();
                self.input_eof = true;
                self.socket_write_shutdown = true;
                return;
            }
            switch (c.errno(count)) {
                .AGAIN, .INTR => return,
                .PIPE, .CONNRESET, .NOTCONN => {
                    // The peer stopped reading. Keep the daemon-to-stdout
                    // direction until it closes, but stop consuming stdin.
                    self.clearInput();
                    self.input_eof = true;
                    self.socket_write_shutdown = true;
                    return;
                },
                else => return error.WriteSocket,
            }
        }
        self.clearInput();
    }

    fn readSocket(self: *Relay) !void {
        if (self.socket_eof or self.pendingOutput() != 0) return;
        const count = c.read(self.socket_fd, &self.output_buffer, self.output_buffer.len);
        if (count > 0) {
            self.output_length = @intCast(count);
            self.output_offset = 0;
            return;
        }
        if (count == 0) {
            self.socket_eof = true;
            return;
        }
        switch (c.errno(count)) {
            .AGAIN, .INTR => return,
            .CONNRESET, .NOTCONN => {
                self.socket_eof = true;
                return;
            },
            else => return error.ReadSocket,
        }
    }

    fn writeOutput(self: *Relay) !void {
        while (self.pendingOutput() != 0) {
            const bytes = self.output_buffer[self.output_offset..self.output_length];
            const count = c.write(self.output_fd, bytes.ptr, bytes.len);
            if (count > 0) {
                self.output_offset += @intCast(count);
                continue;
            }
            if (count == 0) {
                self.clearOutput();
                return error.OutputClosed;
            }
            switch (c.errno(count)) {
                .AGAIN, .INTR => return,
                .PIPE, .CONNRESET, .NOTCONN => {
                    self.clearOutput();
                    return error.OutputClosed;
                },
                else => return error.WriteOutput,
            }
        }
        self.clearOutput();
    }
};

fn nowMs() u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn sleepMs(milliseconds: u64) void {
    const request: c.timespec = .{
        .sec = @intCast(milliseconds / 1000),
        .nsec = @intCast((milliseconds % 1000) * std.time.ns_per_ms),
    };
    _ = c.nanosleep(&request, null);
}

const testing = std.testing;

test "relay half-closes stdin and still returns daemon output" {
    var socket_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &socket_fds));
    var input_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&input_fds));
    var output_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&output_fds));
    defer _ = c.close(socket_fds[1]);
    defer _ = c.close(input_fds[0]);
    defer _ = c.close(input_fds[1]);
    defer _ = c.close(output_fds[0]);
    defer _ = c.close(output_fds[1]);

    const Server = struct {
        fn run(fd: c.fd_t) void {
            var seen: [16]u8 = undefined;
            var count: usize = 0;
            while (count < seen.len) {
                const n = c.read(fd, seen[count..].ptr, seen.len - count);
                if (n <= 0) break;
                count += @intCast(n);
            }
            if (!std.mem.eql(u8, seen[0..count], "ping")) return;
            _ = c.write(fd, "pong", 4);
            _ = c.shutdown(fd, c.SHUT.WR);
        }
    };
    const thread = try std.Thread.spawn(.{}, Server.run, .{socket_fds[1]});
    defer thread.join();

    try testing.expectEqual(@as(isize, 4), c.write(input_fds[1], "ping", 4));
    _ = c.close(input_fds[1]);

    try relay(socket_fds[0], input_fds[0], output_fds[1]);
    _ = c.close(output_fds[1]);

    var received: [16]u8 = undefined;
    var length: usize = 0;
    while (length < received.len) {
        const n = c.read(output_fds[0], received[length..].ptr, received.len - length);
        if (n <= 0) break;
        length += @intCast(n);
    }
    try testing.expectEqualStrings("pong", received[0..length]);
}

test "relay copies a payload larger than its buffers in both directions" {
    var socket_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &socket_fds));
    var input_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&input_fds));
    var output_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&output_fds));
    defer _ = c.close(socket_fds[1]);
    defer _ = c.close(input_fds[0]);
    defer _ = c.close(output_fds[0]);
    defer _ = c.close(output_fds[1]);

    const payload = try testing.allocator.alloc(u8, 512 * 1024);
    defer testing.allocator.free(payload);
    for (payload, 0..) |*byte, index| byte.* = @truncate(index);

    const Server = struct {
        fn run(fd: c.fd_t) void {
            var buffer: [4096]u8 = undefined;
            while (true) {
                const n = c.read(fd, &buffer, buffer.len);
                if (n <= 0) break;
                var offset: usize = 0;
                while (offset < n) {
                    const written = c.write(fd, buffer[offset..].ptr, @as(usize, @intCast(n)) - offset);
                    if (written <= 0) return;
                    offset += @intCast(written);
                }
            }
            _ = c.shutdown(fd, c.SHUT.WR);
        }
    };
    const Writer = struct {
        fn run(fd: c.fd_t, bytes: []const u8) void {
            var offset: usize = 0;
            while (offset < bytes.len) {
                const n = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
                if (n <= 0) break;
                offset += @intCast(n);
            }
            _ = c.close(fd);
        }
    };
    const Sink = struct {
        bytes: []u8,
        length: usize = 0,

        fn run(self: *@This(), fd: c.fd_t) void {
            while (self.length < self.bytes.len) {
                const n = c.read(fd, self.bytes[self.length..].ptr, self.bytes.len - self.length);
                if (n <= 0) break;
                self.length += @intCast(n);
            }
        }
    };

    const received = try testing.allocator.alloc(u8, payload.len);
    defer testing.allocator.free(received);
    var sink: Sink = .{ .bytes = received };

    const reader = try std.Thread.spawn(.{}, Sink.run, .{ &sink, output_fds[0] });
    var reader_joined = false;
    defer if (!reader_joined) reader.join();
    const server = try std.Thread.spawn(.{}, Server.run, .{socket_fds[1]});
    defer server.join();
    const writer = try std.Thread.spawn(.{}, Writer.run, .{ input_fds[1], payload });
    defer writer.join();

    try relay(socket_fds[0], input_fds[0], output_fds[1]);
    _ = c.close(output_fds[1]);
    reader.join();
    reader_joined = true;

    try testing.expectEqual(payload.len, sink.length);
    try testing.expectEqualSlices(u8, payload, received);
}

test "every v0 protocol frame passes through unchanged" {
    const protocol = @import("protocol");

    var stream: std.ArrayList(u8) = .empty;
    defer stream.deinit(testing.allocator);
    const payload = [4]u8{ 0x00, 0x01, 0x80, 0xff };
    inline for (comptime protocol.MessageType.all) |message_type| {
        var buffer: [protocol.header_len + payload.len]u8 = undefined;
        const control = @backingInt(message_type) < @backingInt(protocol.MessageType.snapshot_begin);
        const zero_sequence = (control and message_type != .event) or message_type == .output_ack or message_type == .clipboard;
        const frame = try protocol.encode(&buffer, .{
            .message_type = message_type,
            .stream_id = if (control) 0 else 0x0102030405060708,
            .sequence = if (zero_sequence) 0 else 0x1122334455667788,
            .payload = if (message_type == .snapshot_end) &.{} else &payload,
        });
        try stream.appendSlice(testing.allocator, frame);
    }

    var socket_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &socket_fds));
    var input_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&input_fds));
    var output_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&output_fds));
    defer _ = c.close(socket_fds[1]);
    defer _ = c.close(input_fds[0]);
    defer _ = c.close(output_fds[0]);
    defer _ = c.close(output_fds[1]);

    const Echo = struct {
        fn run(fd: c.fd_t) void {
            var buffer: [2048]u8 = undefined;
            var length: usize = 0;
            while (length < buffer.len) {
                const n = c.read(fd, buffer[length..].ptr, buffer.len - length);
                if (n <= 0) break;
                length += @intCast(n);
            }
            var offset: usize = 0;
            while (offset < length) {
                const n = c.write(fd, buffer[offset..].ptr, length - offset);
                if (n <= 0) return;
                offset += @intCast(n);
            }
            _ = c.shutdown(fd, c.SHUT.WR);
        }
    };
    const server = try std.Thread.spawn(.{}, Echo.run, .{socket_fds[1]});
    defer server.join();

    try testing.expectEqual(@as(isize, @intCast(stream.items.len)), c.write(input_fds[1], stream.items.ptr, stream.items.len));
    _ = c.close(input_fds[1]);

    try relay(socket_fds[0], input_fds[0], output_fds[1]);
    _ = c.close(output_fds[1]);

    const received = try testing.allocator.alloc(u8, stream.items.len);
    defer testing.allocator.free(received);
    var length: usize = 0;
    while (length < received.len) {
        const n = c.read(output_fds[0], received[length..].ptr, received.len - length);
        if (n <= 0) break;
        length += @intCast(n);
    }
    try testing.expectEqualSlices(u8, stream.items, received[0..length]);
}

test "relay reports a closed stdout" {
    try socket.ignoreSigpipe();

    var socket_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &socket_fds));
    var input_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&input_fds));
    var output_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&output_fds));
    defer _ = c.close(socket_fds[1]);
    defer _ = c.close(input_fds[0]);
    defer _ = c.close(output_fds[1]);
    // The read end is closed, so every write to stdout fails with EPIPE.
    _ = c.close(output_fds[0]);

    const Server = struct {
        fn run(fd: c.fd_t) void {
            var buffer: [16]u8 = undefined;
            while (true) {
                const n = c.read(fd, &buffer, buffer.len);
                if (n <= 0) break;
            }
            _ = c.write(fd, "pong", 4);
            _ = c.shutdown(fd, c.SHUT.WR);
        }
    };
    const server = try std.Thread.spawn(.{}, Server.run, .{socket_fds[1]});
    defer server.join();

    try testing.expectEqual(@as(isize, 1), c.write(input_fds[1], "x", 1));
    _ = c.close(input_fds[1]);

    try testing.expectError(error.OutputClosed, relay(socket_fds[0], input_fds[0], output_fds[1]));
}

test "serve fails when the socket is absent and starting is disabled" {
    var template: [48:0]u8 = undefined;
    const prefix = "/private/tmp/davinci-bridge-missing.XXXXXX";
    @memcpy(template[0..prefix.len], prefix);
    template[prefix.len] = 0;
    const made = mkdtemp(&template) orelse return error.TempDirectory;
    const directory = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, directory) catch {};

    var path_buffer: [c.PATH_MAX]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buffer, "{s}/missing.sock", .{directory}, 0);

    var empty = [_:null]?[*:0]const u8{null};
    const envp: [*:null]const ?[*:0]const u8 = @ptrCast(&empty);
    try testing.expectEqual(@as(u8, 1), serve(envp, .{ .socket_path = path, .start_daemon = false }));
}

test "connectOnce reaches a listening unix socket" {
    var template: [40:0]u8 = undefined;
    const prefix = "/private/tmp/davinci-bridge.XXXXXX";
    @memcpy(template[0..prefix.len], prefix);
    template[prefix.len] = 0;
    const made = mkdtemp(&template) orelse return error.TempDirectory;
    const directory = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, directory) catch {};

    var path_buffer: [c.PATH_MAX]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buffer, "{s}/sock", .{directory}, 0);

    const listener = try bindUnix(path);
    defer _ = c.close(listener);
    try testing.expectEqual(@as(c_int, 0), c.listen(listener, 1));

    const fd = try connectOnce(path);
    defer _ = c.close(fd);
    try testing.expect(fd >= 0);
}

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;

fn bindUnix(path: [:0]const u8) !c.fd_t {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = try std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0);
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    if (c.bind(fd, @ptrCast(&address), address.len) != 0) return error.Bind;
    return fd;
}

test "spawnExecutable starts a detached child" {
    var empty = [_:null]?[*:0]const u8{null};
    const envp: [*:null]const ?[*:0]const u8 = @ptrCast(&empty);
    const pid = try spawnExecutable("/usr/bin/true", envp);
    var status: c_int = 0;
    try testing.expectEqual(pid, c.waitpid(pid, &status, 0));
    try testing.expectEqual(@as(c_int, 0), status);
}

test "a real daemon handshake passes through the bridge" {
    const service_mod = @import("service.zig");
    const protocol = @import("protocol");

    var template: [48:0]u8 = undefined;
    const prefix = "/private/tmp/davinci-bridge-proto.XXXXXX";
    @memcpy(template[0..prefix.len], prefix);
    template[prefix.len] = 0;
    const made = mkdtemp(&template) orelse return error.TempDirectory;
    const home = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home) catch {};

    var path_buffer: [c.PATH_MAX]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buffer, "{s}/Library/Application Support/daVinci/run/davincid.sock", .{home}, 0);

    const listener = try socket.Listener.open(home, 4);
    var service = service_mod.Service.init(std.heap.c_allocator, listener, .{ .daemon_id = @splat(7) }) catch |err| {
        listener.close();
        return err;
    };
    defer service.deinit();

    var stop = std.atomic.Value(bool).init(false);
    const Loop = struct {
        fn run(instance: *service_mod.Service, flag: *std.atomic.Value(bool)) void {
            const wait: c.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
            while (!flag.load(.acquire)) instance.step(&wait) catch return;
        }
    };
    const loop = try std.Thread.spawn(.{}, Loop.run, .{ &service, &stop });

    var input_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&input_fds));
    var output_fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&output_fds));
    defer _ = c.close(input_fds[0]);
    defer _ = c.close(output_fds[0]);
    defer _ = c.close(output_fds[1]);

    const hello = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = "cli",
        .engine_build_id = "libghostty-vt-1.0.2",
    }, .{});
    defer testing.allocator.free(hello);
    var frame_buffer: [2048]u8 = undefined;
    const hello_frame = try protocol.encode(&frame_buffer, .{ .message_type = .hello, .payload = hello });
    try testing.expectEqual(@as(isize, @intCast(hello_frame.len)), c.write(input_fds[1], hello_frame.ptr, hello_frame.len));
    _ = c.close(input_fds[1]);

    const fd = try connectOnce(path);
    try relay(fd, input_fds[0], output_fds[1]);
    _ = c.close(fd);
    _ = c.close(output_fds[1]);

    stop.store(true, .release);
    loop.join();

    var received: [8192]u8 = undefined;
    var length: usize = 0;
    while (length < received.len) {
        const n = c.read(output_fds[0], received[length..].ptr, received.len - length);
        if (n <= 0) break;
        length += @intCast(n);
    }

    var decoder = protocol.Decoder.init(@import("protocol").limits.control_json_max);
    defer decoder.deinit(testing.allocator);
    var rest: []const u8 = received[0..length];
    const welcome = (try decoder.next(testing.allocator, &rest)) orelse return error.MissingWelcome;
    defer welcome.deinit(testing.allocator);
    try testing.expectEqual(protocol.MessageType.welcome, welcome.header.message_type);
}

test "daemon auto-start receives only the allowlisted environment" {
    const inherited = [_:null]?[*:0]const u8{
        "OPENCODE_CONFIG_CONTENT=x",
        "TMUX=x",
        "PATH=/tmp/evil:/usr/bin",
        "LANG=fr_FR.UTF-8",
        "SSH_AUTH_SOCK=/tmp/agent.sock",
        "TMPDIR=relative",
        null,
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const env = try daemonEnvironment(arena.allocator(), &inherited, "/tmp/davinci-test.sock");

    const expected = [_][]const u8{
        "DAVINCI_SOCKET=/tmp/davinci-test.sock",
        "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG=fr_FR.UTF-8",
        "SSH_AUTH_SOCK=/tmp/agent.sock",
    };
    try testing.expectEqual(expected.len, env.len);
    for (expected, env) |entry, actual| try testing.expectEqualStrings(entry, actual);
}

test "daemon auto-start gets the UTF-8 fallback when no locale arrived" {
    const inherited = [_:null]?[*:0]const u8{ "TMUX=x", null };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const env = try daemonEnvironment(arena.allocator(), &inherited, "/tmp/davinci-sock");

    const expected = [_][]const u8{
        "DAVINCI_SOCKET=/tmp/davinci-sock",
        "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG=en_US.UTF-8",
    };
    try testing.expectEqual(expected.len, env.len);
    for (expected, env) |entry, actual| try testing.expectEqualStrings(entry, actual);
}
