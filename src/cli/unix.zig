//! Local Unix-socket transport and daemon autostart for the CLI.

const std = @import("std");
const c = std.c;
const connection = @import("connection.zig");

pub const Options = struct {
    /// Absolute socket path. The daemon creates the parent directories.
    socket_path: [:0]const u8,
    /// Absolute daemon image, or a bare name to search on `PATH`.
    daemon_path: ?[:0]const u8 = null,
    autostart: bool = true,
};

pub const Daemon = struct {
    options: Options,
};

pub fn connector(daemon: *Daemon) connection.Connector {
    return .{ .ctx = daemon, .connectFn = connect };
}

/// The account runtime socket path. The caller owns the returned bytes.
pub fn socketPath(allocator: std.mem.Allocator) ![:0]u8 {
    const home = std.c.getenv("HOME") orelse return error.NoHome;
    return std.fmt.allocPrintSentinel(
        allocator,
        "{s}/Library/Application Support/daVinci/run/davincid.sock",
        .{std.mem.span(home)},
        0,
    );
}

/// The sibling `davincid` when argv[0] has a directory, otherwise the name for
/// a `PATH` search. The caller owns the returned bytes.
pub fn daemonPath(allocator: std.mem.Allocator, argv0: []const u8) ![:0]u8 {
    const dir = std.fs.path.dirname(argv0) orelse return allocator.dupeSentinel(u8, "davincid", 0);
    return std.fmt.allocPrintSentinel(allocator, "{s}/davincid", .{dir}, 0);
}

fn connect(context: *anyopaque, allocator: std.mem.Allocator, timeout_ms: u64) connection.Error!connection.Stream {
    const daemon: *Daemon = @ptrCast(@alignCast(context));
    const deadline = nowMs() + timeout_ms;
    var started = false;

    while (true) {
        if (try openSocket(allocator, daemon.options.socket_path)) |stream| return stream;
        if (daemon.options.autostart and !started) {
            started = true;
            try spawnDaemon(daemon.options.daemon_path orelse "davincid");
        }
        if (nowMs() >= deadline) return error.Timeout;
        sleepMs(20);
    }
}

const Sock = struct {
    allocator: std.mem.Allocator,
    fd: c.fd_t,

    fn stream(self: *Sock) connection.Stream {
        return .{
            .ctx = self,
            .readFn = read,
            .writeAllFn = writeAll,
            .closeFn = close,
        };
    }

    fn read(context: *anyopaque, buffer: []u8, timeout_ms: u64) connection.Error!usize {
        const self: *Sock = @ptrCast(@alignCast(context));
        if (buffer.len == 0) return 0;
        const deadline = nowMs() + timeout_ms;
        while (true) {
            const remaining = remainingMs(deadline);
            if (remaining == 0) return error.Timeout;
            var fds = [_]c.pollfd{.{ .fd = self.fd, .events = c.POLL.IN, .revents = 0 }};
            if (c.poll(&fds, fds.len, @intCast(remaining)) < 0) return error.Read;
            const count = c.read(self.fd, buffer.ptr, buffer.len);
            if (count > 0) return @intCast(count);
            if (count == 0) return error.EndOfStream;
            switch (c.errno(count)) {
                .AGAIN, .INTR => continue,
                else => return error.Read,
            }
        }
    }

    fn writeAll(context: *anyopaque, bytes: []const u8, timeout_ms: u64) connection.Error!void {
        const self: *Sock = @ptrCast(@alignCast(context));
        const deadline = nowMs() + timeout_ms;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const remaining = remainingMs(deadline);
            if (remaining == 0) return error.Timeout;
            var fds = [_]c.pollfd{.{ .fd = self.fd, .events = c.POLL.OUT, .revents = 0 }};
            if (c.poll(&fds, fds.len, @intCast(remaining)) < 0) return error.Write;
            const count = c.write(self.fd, bytes[offset..].ptr, bytes.len - offset);
            if (count > 0) {
                offset += @intCast(count);
                continue;
            }
            if (count == 0) return error.Write;
            switch (c.errno(count)) {
                .AGAIN, .INTR => continue,
                else => return error.Write,
            }
        }
    }

    fn close(context: *anyopaque) void {
        const self: *Sock = @ptrCast(@alignCast(context));
        _ = c.close(self.fd);
        self.allocator.destroy(self);
    }
};

fn openSocket(allocator: std.mem.Allocator, path: [:0]const u8) connection.Error!?connection.Stream {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return null;
    var owned = false;
    defer {
        if (!owned) _ = c.close(fd);
    }

    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0) catch return null;
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    if (c.connect(fd, @ptrCast(&address), address.len) != 0) return null;

    if (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) != 0) return null;
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    if (c.fcntl(fd, c.F.SETFL, nonblock) != 0) return null;

    const sock = try allocator.create(Sock);
    sock.* = .{ .allocator = allocator, .fd = fd };
    owned = true;
    return sock.stream();
}

fn spawnDaemon(image: [:0]const u8) connection.Error!void {
    var argv = [_:null]?[*:0]const u8{ image.ptr, null };

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.Spawn;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);

    const null_path = "/dev/null";
    if (c.posix_spawn_file_actions_addopen(&actions, 0, null_path, @bitCast(c.O{ .ACCMODE = .RDONLY }), 0) != 0 or
        c.posix_spawn_file_actions_addopen(&actions, 1, null_path, @bitCast(c.O{ .ACCMODE = .WRONLY }), 0) != 0 or
        c.posix_spawn_file_actions_addopen(&actions, 2, null_path, @bitCast(c.O{ .ACCMODE = .WRONLY }), 0) != 0)
        return error.Spawn;

    var attr: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attr) != 0) return error.Spawn;
    defer _ = c.posix_spawnattr_destroy(&attr);
    if (c.posix_spawnattr_setflags(&attr, .{ .SETSID = true }) != 0) return error.Spawn;

    var pid: c.pid_t = undefined;
    const rc = if (std.mem.indexOfScalar(u8, image, '/') != null)
        c.posix_spawn(&pid, image.ptr, &actions, &attr, &argv, @ptrCast(c.environ))
    else
        c.posix_spawnp(&pid, image.ptr, &actions, &attr, &argv, @ptrCast(c.environ));
    if (rc != 0) return error.Spawn;
}

fn nowMs() u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn remainingMs(deadline: u64) u64 {
    const now = nowMs();
    return if (deadline > now) deadline - now else 0;
}

fn sleepMs(ms: u64) void {
    var fds = [_]c.pollfd{};
    _ = c.poll(&fds, 0, @intCast(ms));
}

test "socket path uses the account runtime directory" {
    const testing = std.testing;
    const path = try socketPath(testing.allocator);
    defer testing.allocator.free(path);
    try testing.expect(std.mem.endsWith(u8, path, "/Library/Application Support/daVinci/run/davincid.sock"));
}

test "daemon path prefers the sibling binary" {
    const testing = std.testing;
    const path = try daemonPath(testing.allocator, "/opt/davinci/bin/davinci");
    defer testing.allocator.free(path);
    try testing.expectEqualStrings("/opt/davinci/bin/davincid", path);

    const bare = try daemonPath(testing.allocator, "davinci");
    defer testing.allocator.free(bare);
    try testing.expectEqualStrings("davincid", bare);
}
