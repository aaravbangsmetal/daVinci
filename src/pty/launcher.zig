//! Private davincid mode that acquires a controlling terminal and execs in
//! the same PID. The socket carries only the target environment and statuses.

const std = @import("std");
const c = std.c;
const sys = @import("sys.zig");
const pty = @import("pty.zig");
const login_session = @import("login-session.zig");

pub const argument = "--pty-launch";
pub const fd: c.fd_t = 3;

// Darwin ARG_MAX from sys/syslimits.h. execve also checks the combined
// arguments and environment against the running kernel's limit.
const arg_max = 1024 * 1024;
const env_header_size = @sizeOf(u32);
const launch_timeout_ms = 2000;

const Report = [2]u16;
const ReportKind = enum(u16) { ready, channel, tty, exec };

pub const Failure = struct {
    step: pty.Step,
    errno: c.E,
};

pub fn encodeEnvironment(
    allocator: std.mem.Allocator,
    env: []const [:0]const u8,
) error{ OutOfMemory, InvalidArgument, EnvironmentTooLarge }![]u8 {
    var size: usize = 0;
    for (env) |entry| {
        if (std.mem.indexOfScalar(u8, entry, 0) != null) return error.InvalidArgument;
        if (entry.len >= arg_max - size) return error.EnvironmentTooLarge;
        size += entry.len + 1;
    }
    const payload = try allocator.alloc(u8, env_header_size + size);
    const length: u32 = @intCast(size);
    @memcpy(payload[0..env_header_size], std.mem.asBytes(&length));
    var offset: usize = env_header_size;
    for (env) |entry| {
        @memcpy(payload[offset..][0 .. entry.len + 1], entry[0 .. entry.len + 1]);
        offset += entry.len + 1;
    }
    return payload;
}

/// Called only in the fresh image after posix_spawn has created a session and
/// installed the PTY on fd 0–2. No shell runs between us and the target.
pub fn run(args: []const [*:0]const u8) noreturn {
    // A second launcher exec runs another private mode in the same terminal
    // and session. It never reads the launch channel, which was close-on-exec.
    if (args.len >= 3) {
        const mode = std.mem.span(args[2]);
        if (std.mem.eql(u8, mode, login_session.supervisor_marker))
            login_session.runSupervisor(args[3..]);
        if (std.mem.eql(u8, mode, login_session.wrapper_marker))
            login_session.runWrapper(args[3..]);
    }

    if (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) == -1)
        fail(.channel, pty.lastErrno());
    if (args.len < 4) fail(.channel, .INVAL);

    var length: u32 = undefined;
    if (!readExact(fd, std.mem.asBytes(&length))) fail(.channel, .IO);
    if (length > arg_max) fail(.channel, .@"2BIG");
    const gpa = std.heap.c_allocator;
    const environment = gpa.alloc(u8, length) catch fail(.channel, .NOMEM);
    if (!readExact(fd, environment)) fail(.channel, .IO);
    if (environment.len != 0 and environment[environment.len - 1] != 0)
        fail(.channel, .INVAL);

    const envp = gpa.allocSentinel(?[*:0]const u8, std.mem.count(u8, environment, &.{0}), null) catch
        fail(.channel, .NOMEM);
    var index: usize = 0;
    var offset: usize = 0;
    for (environment, 0..) |byte, end| {
        if (byte != 0) continue;
        envp[index] = environment[offset..end :0].ptr;
        index += 1;
        offset = end + 1;
    }

    if (sys.ioctl(0, sys.TIOCSCTTY, @as(c_int, 0)) == -1) fail(.tty, pty.lastErrno());
    if (!sendReport(.ready, .SUCCESS)) c._exit(126);

    // The C startup vector remains null-terminated after skipping our prefix.
    const argv: [*:null]const ?[*:0]const u8 = @ptrCast(args.ptr + 3);
    _ = c.execve(args[2], argv, envp.ptr);
    fail(.exec, pty.lastErrno());
}

fn fail(kind: ReportKind, errno: c.E) noreturn {
    _ = sendReport(kind, errno);
    c._exit(126);
}

fn sendReport(kind: ReportKind, errno: c.E) bool {
    const report: Report = .{ @backingInt(kind), @backingInt(errno) };
    var remaining: []const u8 = std.mem.asBytes(&report);
    while (remaining.len != 0) {
        const n = c.send(fd, remaining.ptr, remaining.len, c.MSG.NOSIGNAL);
        if (n < 0 and pty.lastErrno() == .INTR) continue;
        if (n <= 0) return false;
        remaining = remaining[@intCast(n)..];
    }
    return true;
}

fn readExact(socket: c.fd_t, buffer: []u8) bool {
    var remaining = buffer;
    while (remaining.len != 0) {
        const n = c.read(socket, remaining.ptr, remaining.len);
        if (n < 0 and pty.lastErrno() == .INTR) continue;
        if (n <= 0) return false;
        remaining = remaining[@intCast(n)..];
    }
    return true;
}

/// Send the environment without exposing it to the launcher's dynamic loader.
/// A ready report followed by close-on-exec EOF acknowledges successful setup.
/// A child killed after the ready report is observable through its wait status.
pub fn exchange(socket: c.fd_t, payload: []const u8) ?Failure {
    const deadline = (monotonicMs() orelse return channelFailure(pty.lastErrno())) + launch_timeout_ms;
    var remaining = payload;
    while (remaining.len != 0) {
        if (waitFor(socket, c.POLL.OUT, deadline)) |errno| return channelFailure(errno);
        const n = c.send(socket, remaining.ptr, remaining.len, c.MSG.DONTWAIT | c.MSG.NOSIGNAL);
        if (n <= 0) {
            const errno = if (n == 0) c.E.PIPE else pty.lastErrno();
            if (errno == .INTR or errno == .AGAIN) continue;
            return channelFailure(errno);
        }
        remaining = remaining[@intCast(n)..];
    }

    var ready = false;
    var report: Report = undefined;
    const bytes = std.mem.asBytes(&report);
    var received: usize = 0;
    while (true) {
        if (waitFor(socket, c.POLL.IN, deadline)) |errno| return channelFailure(errno);
        const n = c.recv(socket, bytes[received..].ptr, bytes.len - received, c.MSG.DONTWAIT);
        if (n < 0) {
            const errno = pty.lastErrno();
            if (errno == .INTR or errno == .AGAIN) continue;
            return channelFailure(errno);
        }
        if (n == 0) return if (ready and received == 0) null else channelFailure(.IO);
        received += @intCast(n);
        if (received != bytes.len) continue;

        const errno: c.E = @fromBackingInt(report[1]);
        switch (report[0]) {
            @backingInt(ReportKind.ready) => {
                if (ready or errno != .SUCCESS) return channelFailure(.IO);
                ready = true;
                received = 0;
            },
            @backingInt(ReportKind.channel) => return channelFailure(errno),
            @backingInt(ReportKind.tty) => return .{ .step = .controlling_tty, .errno = errno },
            @backingInt(ReportKind.exec) => return .{ .step = .exec, .errno = errno },
            else => return channelFailure(.IO),
        }
    }
}

fn channelFailure(errno: c.E) Failure {
    return .{ .step = .launch_channel, .errno = errno };
}

fn waitFor(socket: c.fd_t, events: i16, deadline: i64) ?c.E {
    var pollfds = [_]c.pollfd{.{ .fd = socket, .events = events, .revents = 0 }};
    while (true) {
        const now = monotonicMs() orelse return pty.lastErrno();
        // Look at the socket even when the deadline has passed. A busy machine
        // can delay this process after the launcher has already answered, and
        // the clock alone would then fail a launch that succeeded.
        const rc = c.poll(&pollfds, 1, @intCast(@max(deadline - now, 0)));
        if (rc > 0) return null;
        if (rc == 0) return .TIMEDOUT;
        const errno = pty.lastErrno();
        if (errno != .INTR) return errno;
    }
}

fn monotonicMs() ?i64 {
    var now: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &now) != 0) return null;
    return now.sec * 1000 + @divTrunc(now.nsec, 1_000_000);
}

test "launch deadline: an answer already waiting is read after the deadline" {
    var sockets: [2]c.fd_t = undefined;
    try std.testing.expectEqual(0, c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &sockets));
    defer _ = c.close(sockets[0]);
    const expired = monotonicMs().? - 1;

    // Nothing to read yet: an expired deadline still times out at once.
    try std.testing.expectEqual(c.E.TIMEDOUT, waitFor(sockets[0], c.POLL.IN, expired).?);

    // A report, then the close-on-exec end of file, are both still delivered.
    try std.testing.expectEqual(1, c.write(sockets[1], "r", 1));
    try std.testing.expectEqual(null, waitFor(sockets[0], c.POLL.IN, expired));
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(1, c.read(sockets[0], &byte, 1));
    _ = c.close(sockets[1]);
    try std.testing.expectEqual(null, waitFor(sockets[0], c.POLL.IN, expired));
}
