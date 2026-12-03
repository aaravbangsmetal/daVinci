//! Byte-stream transport interface for the client core.
//!
//! A connection needs only ordered bytes and backpressure. The local daemon
//! uses an `AF_UNIX` stream socket; an SSH bridge uses a pipe pair. Tests use
//! the same interface with an in-memory implementation, so reconnection and
//! frame-boundary failures do not depend on a real daemon.
//!
//! Reads and writes are nonblocking. `WouldBlock` means retry after the
//! descriptor is ready; every other error is final for that transport.

const std = @import("std");
const c = std.c;

pub const Error = error{ WouldBlock, EndOfStream, Failed };
pub const ConnectError = error{
    InvalidPath,
    Socket,
    Connect,
    SetFlags,
} || std.mem.Allocator.Error;

/// The two descriptors a transport may expose to a poll loop. A Unix socket
/// uses the same descriptor for both directions; a pipe pair uses two.
pub const VTable = struct {
    read: *const fn (context: *anyopaque, buffer: []u8) Error!usize,
    write: *const fn (context: *anyopaque, bytes: []const u8) Error!usize,
    close: *const fn (context: *anyopaque) void,
    read_fd: *const fn (context: *anyopaque) ?c.fd_t,
    write_fd: *const fn (context: *anyopaque) ?c.fd_t,
};

pub const Transport = struct {
    context: *anyopaque,
    vtable: *const VTable,

    pub fn read(self: Transport, buffer: []u8) Error!usize {
        return self.vtable.read(self.context, buffer);
    }

    pub fn write(self: Transport, bytes: []const u8) Error!usize {
        return self.vtable.write(self.context, bytes);
    }

    /// Closes the underlying resources. The transport is invalid afterwards.
    pub fn close(self: Transport) void {
        self.vtable.close(self.context);
    }

    pub fn readFd(self: Transport) ?c.fd_t {
        return self.vtable.read_fd(self.context);
    }

    pub fn writeFd(self: Transport) ?c.fd_t {
        return self.vtable.write_fd(self.context);
    }
};

/// One endpoint of a socket or pipe pair. The allocator owns the context, so
/// `close` frees it after closing both descriptors.
pub const Fds = struct {
    allocator: std.mem.Allocator,
    read_fd: c.fd_t,
    write_fd: c.fd_t,
    close_read: bool = true,
    close_write: bool = true,
    closed: bool = false,

    pub fn create(
        allocator: std.mem.Allocator,
        read_fd: c.fd_t,
        write_fd: c.fd_t,
        close_read: bool,
        close_write: bool,
    ) std.mem.Allocator.Error!Transport {
        const self = try allocator.create(Fds);
        self.* = .{
            .allocator = allocator,
            .read_fd = read_fd,
            .write_fd = write_fd,
            .close_read = close_read,
            .close_write = close_write,
        };
        return .{ .context = self, .vtable = &vtable };
    }

    const vtable: VTable = .{
        .read = read,
        .write = write,
        .close = closeContext,
        .read_fd = readFd,
        .write_fd = writeFd,
    };

    fn read(context: *anyopaque, buffer: []u8) Error!usize {
        const self: *Fds = @ptrCast(@alignCast(context));
        if (self.closed) return Error.EndOfStream;
        if (buffer.len == 0) return 0;
        while (true) {
            const count = c.read(self.read_fd, buffer.ptr, buffer.len);
            if (count > 0) return @intCast(count);
            if (count == 0) return Error.EndOfStream;
            switch (c.errno(count)) {
                .AGAIN => return Error.WouldBlock,
                .INTR => continue,
                .CONNRESET, .NOTCONN => return Error.EndOfStream,
                else => return Error.Failed,
            }
        }
    }

    fn write(context: *anyopaque, bytes: []const u8) Error!usize {
        const self: *Fds = @ptrCast(@alignCast(context));
        if (self.closed) return Error.EndOfStream;
        if (bytes.len == 0) return 0;
        while (true) {
            const count = c.write(self.write_fd, bytes.ptr, bytes.len);
            if (count > 0) return @intCast(count);
            if (count == 0) return Error.WouldBlock;
            switch (c.errno(count)) {
                .AGAIN => return Error.WouldBlock,
                .INTR => continue,
                .PIPE, .CONNRESET, .NOTCONN => return Error.EndOfStream,
                else => return Error.Failed,
            }
        }
    }

    fn closeContext(context: *anyopaque) void {
        const self: *Fds = @ptrCast(@alignCast(context));
        if (self.closed) return;
        self.closed = true;
        if (self.close_read) _ = c.close(self.read_fd);
        if (self.close_write and self.write_fd != self.read_fd) _ = c.close(self.write_fd);
        self.allocator.destroy(self);
    }

    fn readFd(context: *anyopaque) ?c.fd_t {
        const self: *Fds = @ptrCast(@alignCast(context));
        return if (self.closed) null else self.read_fd;
    }

    fn writeFd(context: *anyopaque) ?c.fd_t {
        const self: *Fds = @ptrCast(@alignCast(context));
        return if (self.closed) null else self.write_fd;
    }
};

pub const Pair = struct {
    a: Transport,
    b: Transport,

    pub fn close(self: *Pair) void {
        self.a.close();
        self.b.close();
        self.* = undefined;
    }
};

/// A connected `AF_UNIX` stream pair in the same process.
pub fn socketPair(allocator: std.mem.Allocator) ConnectError!Pair {
    var fds: [2]c.fd_t = undefined;
    if (c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &fds) != 0) return error.Socket;
    prepare(fds[0]) catch |err| {
        closeBoth(fds[0], fds[1]);
        return err;
    };
    prepare(fds[1]) catch |err| {
        closeBoth(fds[0], fds[1]);
        return err;
    };

    const a = Fds.create(allocator, fds[0], fds[0], true, false) catch |err| {
        closeBoth(fds[0], fds[1]);
        return err;
    };
    const b = Fds.create(allocator, fds[1], fds[1], true, false) catch |err| {
        a.close();
        _ = c.close(fds[1]);
        return err;
    };
    return .{ .a = a, .b = b };
}

/// Two unidirectional pipes, giving each endpoint a read and a write
/// descriptor. This is the shape used when SSH supplies stdin and stdout
/// separately.
pub fn pipePair(allocator: std.mem.Allocator) ConnectError!Pair {
    var a_to_b: [2]c.fd_t = undefined;
    var b_to_a: [2]c.fd_t = undefined;
    if (c.pipe(&a_to_b) != 0) return error.Socket;
    if (c.pipe(&b_to_a) != 0) {
        closeBoth(a_to_b[0], a_to_b[1]);
        return error.Socket;
    }
    const all = [_]c.fd_t{ a_to_b[0], a_to_b[1], b_to_a[0], b_to_a[1] };
    for (all) |fd| prepare(fd) catch |err| {
        for (all) |cleanup| _ = c.close(cleanup);
        return err;
    };

    const a = Fds.create(allocator, a_to_b[0], b_to_a[1], true, true) catch |err| {
        for (all) |fd| _ = c.close(fd);
        return err;
    };
    const b = Fds.create(allocator, b_to_a[0], a_to_b[1], true, true) catch |err| {
        a.close();
        _ = c.close(a_to_b[1]);
        _ = c.close(b_to_a[0]);
        return err;
    };
    return .{ .a = a, .b = b };
}

fn closeBoth(first: c.fd_t, second: c.fd_t) void {
    _ = c.close(first);
    if (second != first) _ = c.close(second);
}

/// Connects to a local daemon socket. The connect itself is blocking; the
/// returned descriptors are nonblocking.
pub fn connectUnix(allocator: std.mem.Allocator, path: []const u8) ConnectError!Transport {
    if (path.len < 2 or path.len > 103 or std.mem.indexOfScalar(u8, path, 0) != null)
        return error.InvalidPath;
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0) catch return error.InvalidPath;
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);

    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    if (c.connect(fd, @ptrCast(&address), address.len) != 0) return error.Connect;
    try prepare(fd);
    return Fds.create(allocator, fd, fd, true, false);
}

fn prepare(fd: c.fd_t) ConnectError!void {
    if (c.fcntl(fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true }))) < 0)
        return error.SetFlags;
    if (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) < 0)
        return error.SetFlags;
}

const testing = std.testing;

fn readAll(transport: Transport, buffer: []u8) ![]u8 {
    var filled: usize = 0;
    while (filled < buffer.len) {
        const count = transport.read(buffer[filled..]) catch |err| switch (err) {
            Error.WouldBlock => {
                sleepMs(1);
                continue;
            },
            else => return err,
        };
        filled += count;
    }
    return buffer[0..filled];
}

fn writeAll(transport: Transport, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const count = transport.write(bytes[offset..]) catch |err| switch (err) {
            Error.WouldBlock => {
                sleepMs(1);
                continue;
            },
            else => return err,
        };
        offset += count;
    }
}

fn sleepMs(ms: u64) void {
    const request: c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = c.nanosleep(&request, null);
}

test "a socket pair carries both directions and reports would-block" {
    var pair = try socketPair(testing.allocator);
    defer pair.close();

    try writeAll(pair.a, "hello");
    var buffer: [5]u8 = undefined;
    try testing.expectEqualStrings("hello", try readAll(pair.b, &buffer));
    try testing.expectError(Error.WouldBlock, pair.b.read(&buffer));

    try writeAll(pair.b, "world");
    try testing.expectEqualStrings("world", try readAll(pair.a, &buffer));
}

test "a pipe pair carries both directions on separate descriptors" {
    var pair = try pipePair(testing.allocator);
    defer pair.close();

    try writeAll(pair.a, "left");
    var buffer: [4]u8 = undefined;
    try testing.expectEqualStrings("left", try readAll(pair.b, &buffer));
    try writeAll(pair.b, "right");
    var bigger: [5]u8 = undefined;
    try testing.expectEqualStrings("right", try readAll(pair.a, &bigger));

    try testing.expect(pair.a.readFd().? != pair.a.writeFd().?);
    try testing.expect(pair.b.readFd().? != pair.b.writeFd().?);
}

test "closing one end makes the other end observe EOF" {
    var pair = try socketPair(testing.allocator);
    pair.a.close();
    var buffer: [1]u8 = undefined;
    try testing.expectError(Error.EndOfStream, pair.b.read(&buffer));
    pair.b.close();
}

test "invalid socket paths are rejected before opening a descriptor" {
    try testing.expectError(error.InvalidPath, connectUnix(testing.allocator, ""));
    try testing.expectError(error.InvalidPath, connectUnix(testing.allocator, "x"));
    var long: [120]u8 = @splat('a');
    try testing.expectError(error.InvalidPath, connectUnix(testing.allocator, &long));
}
