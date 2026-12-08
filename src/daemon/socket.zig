//! Per-user Unix listener for the local daemon.
//!
//! The runtime directory and socket belong to the daemon's uid and nobody
//! else. A lock file makes the first process the only daemon for a runtime
//! directory; a socket left by a crashed daemon is removed only while the
//! caller holds that lock. Descriptors are nonblocking and close-on-exec.

const std = @import("std");
const c = std.c;

const socket_name = "davincid.sock";
const lock_name = "davincid.lock";
const directory_flags: c.O = .{ .DIRECTORY = true, .NOFOLLOW = true, .CLOEXEC = true };
const buffer_bytes: c_int = 64 * 1024;

extern "c" fn getpeereid(fd: c.fd_t, uid: *c.uid_t, gid: *c.gid_t) c_int;

pub const Listener = struct {
    fd: c.fd_t,
    runtime_fd: c.fd_t,
    lock_fd: c.fd_t,
    socket_node: c.Stat,
    uid: c.uid_t,

    /// Opens the listener for `home` and takes the runtime lock. Runs during
    /// single-threaded startup because bind uses the process umask.
    pub fn open(home: []const u8, backlog: u32) !Listener {
        const address = try socketAddress(home);
        const uid = c.geteuid();

        const old_mask = c.umask(0o077);
        defer _ = c.umask(old_mask);

        const home_fd = try openHome(home, uid);
        defer _ = c.close(home_fd);
        const library_fd = try ensureOwnedDir(home_fd, "Library", uid, false);
        defer _ = c.close(library_fd);
        const support_fd = try ensureOwnedDir(library_fd, "Application Support", uid, false);
        defer _ = c.close(support_fd);
        const product_fd = try ensureOwnedDir(support_fd, "daVinci", uid, true);
        defer _ = c.close(product_fd);
        const runtime_fd = try ensureOwnedDir(product_fd, "run", uid, true);
        return bindRuntime(runtime_fd, address, backlog);
    }

    /// Opens the listener at an explicit socket path. The directory is the
    /// runtime directory, so two profiles with different paths get separate
    /// locks, logs and child environments. The file name must stay
    /// `davincid.sock`; the directory must already exist.
    pub fn openPath(path: []const u8, backlog: u32) !Listener {
        if (path.len < 2 or path[0] != '/' or std.mem.indexOfScalar(u8, path, 0) != null)
            return error.InvalidPath;
        const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return error.InvalidPath;
        if (slash == 0 or slash + 1 >= path.len) return error.InvalidPath;
        if (!std.mem.eql(u8, path[slash + 1 ..], socket_name)) return error.InvalidSocketName;

        const address = try socketAddressForPath(path);
        const uid = c.geteuid();
        const old_mask = c.umask(0o077);
        defer _ = c.umask(old_mask);
        const runtime_fd = try openHome(path[0..slash], uid);
        return bindRuntime(runtime_fd, address, backlog);
    }

    /// Opens the listener at the account home of the calling process.
    pub fn openAccount(backlog: u32) !Listener {
        var buffer: [4096]u8 = undefined;
        return open(try accountHome(&buffer), backlog);
    }

    /// Unwatch the listener and close its accepted peers before calling close.
    pub fn close(self: Listener) void {
        _ = c.close(self.fd);
        unlinkSocket(self.runtime_fd, self.socket_node);
        _ = c.close(self.lock_fd);
        _ = c.close(self.runtime_fd);
    }

    pub const Acceptance = union(enum) {
        exhausted,
        skipped,
        peer: c.fd_t,
    };

    /// One accept attempt. The caller owns descriptors returned as peers.
    pub fn accept(self: Listener) !Acceptance {
        const fd = c.accept(self.fd, null, null);
        if (fd < 0) return switch (c.errno(fd)) {
            .AGAIN => .exhausted,
            .INTR, .CONNABORTED => .skipped,
            else => error.Accept,
        };

        prepareStream(fd) catch {
            _ = c.close(fd);
            return .skipped;
        };
        if (!ownsPeer(fd, self.uid)) {
            _ = c.close(fd);
            return .skipped;
        }
        setBuffers(fd) catch {
            _ = c.close(fd);
            return .skipped;
        };
        return .{ .peer = fd };
    }
};

/// Locks, binds and listens in an already-open runtime directory. Takes
/// ownership of `runtime_fd`; every failure closes it.
fn bindRuntime(runtime_fd: c.fd_t, address: c.sockaddr.un, backlog: u32) !Listener {
    errdefer _ = c.close(runtime_fd);
    const uid = c.geteuid();
    const lock_fd = try acquireLock(runtime_fd, uid);
    errdefer _ = c.close(lock_fd);
    try removeStaleSocket(runtime_fd, uid, &address);

    const fd = try openStream();
    errdefer _ = c.close(fd);
    try setBuffers(fd);

    const bind_mask = c.umask(0o177);
    const bind_result = c.bind(fd, @ptrCast(&address), address.len);
    _ = c.umask(bind_mask);
    if (bind_result != 0) return error.Bind;

    const node = (try entry(runtime_fd, socket_name)) orelse return error.MissingSocket;
    const full_path = (try entry(c.AT.FDCWD, @ptrCast(&address.path))) orelse return error.MissingSocket;
    if (!sameFile(node, full_path) or !c.S.ISSOCK(node.mode) or node.uid != uid) return error.UnsafeSocket;
    errdefer unlinkSocket(runtime_fd, node);
    if (node.mode & 0o7777 != 0o600) return error.UnsafeSocket;
    if (c.listen(fd, backlog) != 0) return error.Listen;
    return .{ .fd = fd, .runtime_fd = runtime_fd, .lock_fd = lock_fd, .socket_node = node, .uid = uid };
}

/// Reads the calling user's home directory into `buffer`.
pub fn accountHome(buffer: []u8) ![]const u8 {
    var record: c.passwd = undefined;
    var result: ?*c.passwd = null;
    const rc = c.getpwuid_r(c.getuid(), &record, buffer.ptr, buffer.len, &result);
    if (rc != 0) return error.AccountLookup;
    const account = result orelse return error.AccountNotFound;
    const home = account.dir orelse return error.AccountLookup;
    return std.mem.span(home);
}

/// Writes the local socket path for `home` into `buffer`. The bridge and the
/// daemon must agree on this path, so both derive it here.
pub fn pathForHome(home: []const u8, buffer: []u8) ![:0]const u8 {
    if (home.len < 2 or home[0] != '/' or std.mem.indexOfScalar(u8, home, 0) != null)
        return error.InvalidHome;
    return std.fmt.bufPrintSentinel(buffer, "{s}/Library/Application Support/daVinci/run/" ++ socket_name, .{home}, 0) catch
        return error.SocketPathTooLong;
}

pub fn ignoreSigpipe() !void {
    const action: c.Sigaction = .{
        .handler = .{ .handler = c.SIG.IGN },
        .mask = 0,
        .flags = 0,
    };
    if (c.sigaction(.PIPE, &action, null) != 0) return error.Signal;
}

fn socketAddress(home: []const u8) !c.sockaddr.un {
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const path = try pathForHome(home, &address.path);
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + path.len);
    return address;
}

fn socketAddressForPath(path: []const u8) !c.sockaddr.un {
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = try std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0);
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    return address;
}

fn openHome(home: []const u8, uid: c.uid_t) !c.fd_t {
    var fd = c.open("/", directory_flags);
    if (fd < 0) return error.OpenDirectory;
    errdefer _ = c.close(fd);
    var components = std.mem.splitScalar(u8, home[1..], '/');
    while (components.next()) |component| {
        if (component.len == 0 or std.mem.eql(u8, component, ".") or std.mem.eql(u8, component, ".."))
            return error.InvalidHome;
        var buf: [104]u8 = undefined;
        const child = try openDir(fd, try std.fmt.bufPrintSentinel(&buf, "{s}", .{component}, 0));
        _ = c.close(fd);
        fd = child;
        const info = try metadata(fd);
        const sticky_root = info.uid == 0 and info.mode & 0o1000 != 0;
        if ((info.uid != uid and info.uid != 0) or (info.mode & 0o022 != 0 and !sticky_root))
            return error.UnsafeDirectory;
        if (components.index == null and info.uid != uid) return error.UnsafeDirectory;
    }
    return fd;
}

fn ensureOwnedDir(parent: c.fd_t, name: [:0]const u8, uid: c.uid_t, private: bool) !c.fd_t {
    const result = c.mkdirat(parent, name, 0o700);
    if (result != 0 and c.errno(result) != .EXIST) return error.MakeDirectory;
    const fd = try openDir(parent, name);
    errdefer _ = c.close(fd);
    const info = try metadata(fd);
    if (info.uid != uid or info.mode & 0o022 != 0) return error.UnsafeDirectory;
    if (private and info.mode & 0o7777 != 0o700) return error.UnsafeDirectory;
    return fd;
}

fn openDir(parent: c.fd_t, name: [:0]const u8) !c.fd_t {
    const fd = c.openat(parent, name, directory_flags);
    if (fd < 0) return error.OpenDirectory;
    return fd;
}

fn acquireLock(runtime_fd: c.fd_t, uid: c.uid_t) !c.fd_t {
    const fd = c.openat(runtime_fd, lock_name, .{
        .ACCMODE = .RDWR,
        .CREAT = true,
        .CLOEXEC = true,
        .NOFOLLOW = true,
        .NONBLOCK = true,
        .NOCTTY = true,
    }, @as(c_int, 0o600));
    if (fd < 0) return error.OpenLock;
    errdefer _ = c.close(fd);
    const info = try metadata(fd);
    if (!c.S.ISREG(info.mode) or info.uid != uid or info.mode & 0o7777 != 0o600 or info.nlink != 1)
        return error.UnsafeLock;
    while (true) {
        const result = c.flock(fd, c.LOCK.EX | c.LOCK.NB);
        if (result == 0) return fd;
        switch (c.errno(result)) {
            .INTR => continue,
            .AGAIN => return error.AlreadyRunning,
            else => return error.Lock,
        }
    }
}

fn removeStaleSocket(runtime_fd: c.fd_t, uid: c.uid_t, address: *const c.sockaddr.un) !void {
    const node = (try entry(runtime_fd, socket_name)) orelse return;
    if (!c.S.ISSOCK(node.mode) or node.uid != uid or node.nlink != 1) return error.UnsafeSocket;
    const fd = try openStream();
    defer _ = c.close(fd);
    const result = c.connect(fd, @ptrCast(address), address.len);
    if (result == 0 or c.errno(result) != .CONNREFUSED) return error.SocketOccupied;
    const current = (try entry(runtime_fd, socket_name)) orelse return error.MissingSocket;
    if (!sameFile(node, current)) return error.UnsafeSocket;
    if (c.unlinkat(runtime_fd, socket_name, 0) != 0) return error.RemoveSocket;
}

fn unlinkSocket(runtime_fd: c.fd_t, expected: c.Stat) void {
    const current = (entry(runtime_fd, socket_name) catch return) orelse return;
    if (sameFile(expected, current)) _ = c.unlinkat(runtime_fd, socket_name, 0);
}

fn sameFile(left: c.Stat, right: c.Stat) bool {
    return left.dev == right.dev and left.ino == right.ino;
}

fn entry(fd: c.fd_t, name: [*:0]const u8) !?c.Stat {
    var info: c.Stat = undefined;
    const result = c.fstatat(fd, name, &info, c.AT.SYMLINK_NOFOLLOW);
    if (result == 0) return info;
    if (c.errno(result) == .NOENT) return null;
    return error.Stat;
}

fn metadata(fd: c.fd_t) !c.Stat {
    var info: c.Stat = undefined;
    if (c.fstat(fd, &info) != 0) return error.Stat;
    return info;
}

fn openStream() !c.fd_t {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    try prepareStream(fd);
    return fd;
}

fn prepareStream(fd: c.fd_t) !void {
    try setFlags(fd, c.F.SETFD, c.FD_CLOEXEC);
    try setFlags(fd, c.F.SETFL, @bitCast(c.O{ .NONBLOCK = true }));
}

fn setFlags(fd: c.fd_t, command: c_int, value: c_int) !void {
    while (true) {
        const result = c.fcntl(fd, command, value);
        if (result == 0) return;
        if (c.errno(result) != .INTR) return error.SocketFlags;
    }
}

fn setBuffers(fd: c.fd_t) !void {
    if (c.setsockopt(fd, c.SOL.SOCKET, c.SO.SNDBUF, &buffer_bytes, @sizeOf(c_int)) != 0 or
        c.setsockopt(fd, c.SOL.SOCKET, c.SO.RCVBUF, &buffer_bytes, @sizeOf(c_int)) != 0)
        return error.SocketBuffers;
}

fn ownsPeer(fd: c.fd_t, expected: c.uid_t) bool {
    var uid: c.uid_t = undefined;
    var gid: c.gid_t = undefined;
    return getpeereid(fd, &uid, &gid) == 0 and uid == expected;
}

test {
    _ = Listener.open;
    _ = Listener.openPath;
    _ = Listener.openAccount;
    _ = Listener.accept;
    _ = Listener.close;
    _ = ignoreSigpipe;
}

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;

const TestHome = struct {
    home: [:0]u8,

    fn init(allocator: std.mem.Allocator) !TestHome {
        var template: [32:0]u8 = undefined;
        const prefix = "/private/tmp/davinci.XXXXXX";
        @memcpy(template[0..prefix.len], prefix);
        template[prefix.len] = 0;
        const made = mkdtemp(&template) orelse return error.TempDirectory;
        return .{ .home = try allocator.dupeSentinel(u8, std.mem.span(made), 0) };
    }

    fn deinit(self: *TestHome, allocator: std.mem.Allocator) void {
        std.Io.Dir.cwd().deleteTree(std.testing.io, self.home) catch {};
        allocator.free(self.home);
    }

    fn path(self: *const TestHome, buffer: []u8, comptime suffix: []const u8) ![:0]const u8 {
        return std.fmt.bufPrintSentinel(buffer, "{s}" ++ suffix, .{self.home}, 0);
    }
};

fn statPath(path: [:0]const u8) !c.Stat {
    var info: c.Stat = undefined;
    if (c.stat(path, &info) != 0) return error.Stat;
    return info;
}

fn expectMissing(path: [:0]const u8) !void {
    var info: c.Stat = undefined;
    try std.testing.expect(c.stat(path, &info) != 0);
    try std.testing.expectEqual(c.E.NOENT, c.errno(@as(c_int, -1)));
}

fn connectRaw(path: [:0]const u8) !c.fd_t {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = try std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0);
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    if (c.connect(fd, @ptrCast(&address), address.len) != 0) return error.Connect;
    return fd;
}

fn bindRaw(path: [:0]const u8) !c.fd_t {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = try std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0);
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    const old_mask = c.umask(0o177);
    const result = c.bind(fd, @ptrCast(&address), address.len);
    _ = c.umask(old_mask);
    if (result != 0) return error.Bind;
    return fd;
}

fn isNonblocking(fd: c.fd_t) bool {
    const flags = c.fcntl(fd, c.F.GETFL, @as(c_int, 0));
    return flags >= 0 and flags & @as(c_int, @bitCast(c.O{ .NONBLOCK = true })) != 0;
}

fn isCloexec(fd: c.fd_t) bool {
    const flags = c.fcntl(fd, c.F.GETFD, @as(c_int, 0));
    return flags >= 0 and flags & c.FD_CLOEXEC != 0;
}

test "listener creates a private runtime, accepts an owned peer and unlinks on close" {
    const testing = std.testing;
    var home = try TestHome.init(testing.allocator);
    defer home.deinit(testing.allocator);

    var listener = try Listener.open(home.home, 4);
    var closed = false;
    defer if (!closed) listener.close();

    var runtime_buffer: [c.PATH_MAX]u8 = undefined;
    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const runtime = try home.path(&runtime_buffer, "/Library/Application Support/daVinci/run");
    const socket_path = try home.path(&socket_buffer, "/Library/Application Support/daVinci/run/" ++ socket_name);

    const runtime_info = try statPath(runtime);
    try testing.expect(c.S.ISDIR(runtime_info.mode));
    try testing.expectEqual(@as(c.uid_t, @intCast(c.geteuid())), runtime_info.uid);
    try testing.expectEqual(@as(u16, 0o700), runtime_info.mode & 0o7777);

    const socket_info = try statPath(socket_path);
    try testing.expect(c.S.ISSOCK(socket_info.mode));
    try testing.expectEqual(@as(c.uid_t, @intCast(c.geteuid())), socket_info.uid);
    try testing.expectEqual(@as(u16, 0o600), socket_info.mode & 0o7777);
    try testing.expect(isNonblocking(listener.fd));
    try testing.expect(isCloexec(listener.fd));

    const client = try connectRaw(socket_path);
    defer _ = c.close(client);
    const peer = switch (try listener.accept()) {
        .peer => |fd| fd,
        .exhausted => return error.NoPeer,
        .skipped => return error.SkippedPeer,
    };
    defer _ = c.close(peer);
    try testing.expect(isNonblocking(peer));
    try testing.expect(isCloexec(peer));
    try testing.expect(ownsPeer(peer, @intCast(c.geteuid())));

    var value: c_int = 0;
    var len: c.socklen_t = @sizeOf(c_int);
    try testing.expectEqual(@as(c_int, 0), c.getsockopt(peer, c.SOL.SOCKET, c.SO.SNDBUF, &value, &len));
    try testing.expect(value > 8192);

    listener.close();
    closed = true;
    try expectMissing(socket_path);
}

test "a custom socket path binds its own runtime directory" {
    const testing = std.testing;
    var home = try TestHome.init(testing.allocator);
    defer home.deinit(testing.allocator);

    var custom_buffer: [c.PATH_MAX]u8 = undefined;
    var run_buffer: [c.PATH_MAX]u8 = undefined;
    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const custom = try home.path(&custom_buffer, "/profile");
    const run = try home.path(&run_buffer, "/profile/run");
    try testing.expectEqual(@as(c_int, 0), c.mkdir(custom, 0o700));
    try testing.expectEqual(@as(c_int, 0), c.mkdir(run, 0o700));
    const socket_path = try home.path(&socket_buffer, "/profile/run/" ++ socket_name);

    var listener = try Listener.openPath(socket_path, 1);
    var closed = false;
    defer if (!closed) listener.close();

    const client = try connectRaw(socket_path);
    defer _ = c.close(client);
    const peer = switch (try listener.accept()) {
        .peer => |fd| fd,
        .exhausted => return error.NoPeer,
        .skipped => return error.SkippedPeer,
    };
    defer _ = c.close(peer);

    listener.close();
    closed = true;
    try expectMissing(socket_path);
}

test "the lock admits one listener and a stale socket is replaced" {
    const testing = std.testing;
    var home = try TestHome.init(testing.allocator);
    defer home.deinit(testing.allocator);

    var first = try Listener.open(home.home, 1);
    try testing.expectError(error.AlreadyRunning, Listener.open(home.home, 1));
    first.close();

    var buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try home.path(&buffer, "/Library/Application Support/daVinci/run/" ++ socket_name);
    const stale = try bindRaw(socket_path);
    _ = c.close(stale);
    _ = try statPath(socket_path);

    var second = try Listener.open(home.home, 1);
    defer second.close();
    const info = try statPath(socket_path);
    try testing.expect(c.S.ISSOCK(info.mode));
}

test "an unsafe runtime mode is rejected" {
    const testing = std.testing;
    var home = try TestHome.init(testing.allocator);
    defer home.deinit(testing.allocator);

    var library_buffer: [c.PATH_MAX]u8 = undefined;
    var support_buffer: [c.PATH_MAX]u8 = undefined;
    var product_buffer: [c.PATH_MAX]u8 = undefined;
    const library = try home.path(&library_buffer, "/Library");
    const support = try home.path(&support_buffer, "/Library/Application Support");
    const product = try home.path(&product_buffer, "/Library/Application Support/daVinci");
    try testing.expectEqual(@as(c_int, 0), c.mkdir(library, 0o700));
    try testing.expectEqual(@as(c_int, 0), c.mkdir(support, 0o700));
    try testing.expectEqual(@as(c_int, 0), c.mkdir(product, 0o755));

    try testing.expectError(error.UnsafeDirectory, Listener.open(home.home, 1));
}

test "ignoring SIGPIPE keeps a closed peer from killing the daemon" {
    const testing = std.testing;
    try ignoreSigpipe();

    var fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &fds));
    try testing.expectEqual(@as(c_int, 0), c.close(fds[0]));
    defer _ = c.close(fds[1]);

    var wrote: usize = 0;
    while (wrote < 2) : (wrote += 1) {
        const result = c.write(fds[1], "x", 1);
        if (result < 0) {
            try testing.expectEqual(c.E.PIPE, c.errno(result));
            return;
        }
    }
    return error.PipeStillOpen;
}
