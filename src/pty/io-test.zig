//! Exercises PTY I/O against Darwin's kernel and a real raw-mode child.

const std = @import("std");
const c = std.c;
const testing = std.testing;
const pty_mod = @import("pty.zig");
const Pty = pty_mod.Pty;
const io = @import("io.zig");
const sys = @import("sys.zig");
const spawn = @import("spawn.zig");
const Queue = @import("input-queue.zig").Queue;

const default_size: pty_mod.Size = .{ .cols = 80, .rows = 24 };
const turn_budget = 64 * 1024;
const mib = 1024 * 1024;
const input_limits: Pty.InputLimits = .{ .user = 16 * mib, .reply = mib };
const launcher_path: [:0]const u8 = @import("pty_test_options").launcher_path ++ "";

fn now() u64 {
    var ts: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &ts) != 0) @panic("clock_gettime failed");
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

fn waitReady(master: c.fd_t, events: i16, deadline: u64) !i16 {
    var fd: c.pollfd = .{ .fd = master, .events = events, .revents = 0 };
    while (now() < deadline) {
        const ready = c.poll(@ptrCast(&fd), 1, 50);
        if (ready > 0) return fd.revents;
        if (ready < 0 and c.errno(ready) != .INTR) return error.Poll;
    }
    return error.Timeout;
}

fn sleepMs(ms: c_int) void {
    _ = c.poll(&[0]c.pollfd{}, 0, ms);
}

fn cleanupChild(pty: *Pty, owned_pid: ?c.pid_t) void {
    if (owned_pid) |pid| _ = c.kill(pid, .KILL);
    // A child can be stuck closing its slave while the master stays open.
    pty.close();
    const pid = owned_pid orelse return;
    while (true) {
        const result = c.waitpid(pid, null, 0);
        if (result == pid) return;
        if (result < 0 and c.errno(result) != .INTR) @panic("waitpid failed");
    }
}

fn expectStopped(owned_pid: *?c.pid_t) !void {
    const pid = owned_pid.* orelse return error.ChildDidNotStop;
    const deadline = now() + 5 * std.time.ns_per_s;
    while (now() < deadline) {
        var status: c_int = undefined;
        const result = c.waitpid(pid, &status, c.W.NOHANG | c.W.UNTRACED);
        if (result == pid) {
            if (c.W.IFSTOPPED(@bitCast(status))) return;
            // waitpid consumed the exit status, so cleanup no longer owns
            // this PID and must not signal it.
            owned_pid.* = null;
            return error.ChildDidNotStop;
        }
        if (result < 0) switch (c.errno(result)) {
            .INTR => continue,
            .CHILD => {
                owned_pid.* = null;
                return error.ChildDidNotStop;
            },
            else => return error.Waitpid,
        };
        sleepMs(1);
    }
    return error.Timeout;
}

fn startShell(script: [:0]const u8) !spawn.Child {
    var child = try spawn.spawnWithLauncher(testing.allocator, launcher_path, .{
        .argv = &.{ "/bin/sh", "-c", script },
        .env = &.{ "PATH=/usr/bin:/bin", "LANG=C" },
        .size = default_size,
    }, null);
    errdefer cleanupChild(&child.pty, child.pid);
    _ = try waitReady(child.pty.master, c.POLL.IN, now() + 5 * std.time.ns_per_s);
    var ready: [1]u8 = undefined;
    const result = child.pty.drainRead(&ready);
    try testing.expectEqual(@as(usize, 1), result.count);
    try testing.expectEqual(@as(u8, 'R'), ready[0]);
    return child;
}

fn startStoppedRawReader() !spawn.Child {
    var child = try startShell("stty raw -echo && printf R && kill -STOP $$ && exec /bin/cat");
    var owned_pid: ?c.pid_t = child.pid;
    errdefer cleanupChild(&child.pty, owned_pid);
    try expectStopped(&owned_pid);
    return child;
}

fn pumpEcho(pty: *Pty, expected_parts: []const []const u8, slow: bool) !void {
    const deadline = now() + 30 * std.time.ns_per_s;
    var part: usize = 0;
    var offset: usize = 0;
    var next_pause: usize = 16 * 1024;
    var total: usize = 0;
    var buffer: [turn_budget]u8 = undefined;
    while (part < expected_parts.len) {
        var events: i16 = c.POLL.IN;
        if (pty.wantsWrite()) events |= c.POLL.OUT;
        const ready = try waitReady(pty.master, events, deadline);
        try testing.expect(ready & (c.POLL.ERR | c.POLL.HUP | c.POLL.NVAL) == 0);
        if (ready & c.POLL.IN != 0) {
            const read = pty.drainRead(&buffer);
            try testing.expect(read.stop == .budget or read.stop == .would_block);
            var received = buffer[0..read.count];
            while (received.len > 0) {
                try testing.expect(part < expected_parts.len);
                const expected = expected_parts[part][offset..];
                const count = @min(received.len, expected.len);
                try testing.expect(std.mem.eql(u8, expected[0..count], received[0..count]));
                offset += count;
                received = received[count..];
                if (offset == expected_parts[part].len) {
                    part += 1;
                    offset = 0;
                }
            }
            total += read.count;
            // Pausing the output consumer backpressures cat's writes and
            // therefore its reads through the bounded kernel PTY buffers.
            if (slow and total >= next_pause) {
                sleepMs(1);
                next_pause = total + 16 * 1024;
            }
        }
        if (ready & c.POLL.OUT != 0) {
            const write = pty.flushWrite(turn_budget);
            try testing.expect(write.count <= turn_budget);
            try testing.expect(write.stop == .budget or write.stop == .would_block or write.stop == .empty);
        }
    }
    try testing.expect(!pty.wantsWrite());
    var trailing = [1]c.pollfd{.{ .fd = pty.master, .events = c.POLL.IN, .revents = 0 }};
    try testing.expectEqual(@as(c_int, 0), c.poll(&trailing, 1, 30));
}

test "PTY drain coalesces multiple kernel reads within one turn" {
    // Datagram boundaries force separate read(2) calls even though all
    // bytes are ready before the turn, independent of Darwin's PTY buffer.
    var sockets: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.DGRAM, 0, &sockets));
    defer for (sockets) |fd| {
        _ = c.close(fd);
    };
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    try testing.expectEqual(@as(c_int, 0), c.fcntl(sockets[0], c.F.SETFL, nonblock));
    for ([_][]const u8{ "first", "second", "third" }) |chunk| {
        try testing.expectEqual(@as(isize, @intCast(chunk.len)), c.write(sockets[1], chunk.ptr, chunk.len));
    }

    var buffer: [turn_budget]u8 = undefined;
    const result = io.drainRead(sockets[0], &buffer);
    try testing.expect(result.stop == .would_block);
    try testing.expect(std.mem.eql(u8, "firstsecondthird", buffer[0..result.count]));
}

test "PTY drain respects the caller budget and distinguishes would-block and EOF" {
    const pair = try Pty.openWithSlave(default_size, null);
    var pty = pair.pty;
    defer pty.close();
    var slave = pair.slave;
    defer if (slave >= 0) {
        _ = c.close(slave);
    };
    var buffer: [turn_budget]u8 = undefined;
    try testing.expect(pty.drainRead(&buffer).stop == .would_block);

    const payload: [1024]u8 = @splat('x');
    // Keep the fixture nonblocking so a kernel buffer change fails instead
    // of hanging the test before the master can drain.
    const status = c.fcntl(slave, c.F.GETFL);
    try testing.expect(status >= 0);
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    try testing.expectEqual(@as(c_int, 0), c.fcntl(slave, c.F.SETFL, status | nonblock));
    try testing.expectEqual(@as(isize, payload.len), c.write(slave, &payload, payload.len));
    const first = pty.drainRead(buffer[0..97]);
    try testing.expectEqual(@as(usize, 97), first.count);
    try testing.expect(first.stop == .budget);
    try testing.expect(std.mem.eql(u8, payload[0..first.count], buffer[0..first.count]));
    const tail = pty.drainRead(&buffer);
    try testing.expectEqual(payload.len - first.count, tail.count);
    try testing.expect(tail.stop == .would_block);
    try testing.expect(std.mem.eql(u8, payload[first.count..], buffer[0..tail.count]));

    _ = c.close(slave);
    slave = -1;
    const end = pty.drainRead(&buffer);
    try testing.expectEqual(@as(usize, 0), end.count);
    try testing.expect(end.stop == .eof);
    pty.close();
    const closed = pty.drainRead(&buffer);
    try testing.expectEqual(c.E.BADF, closed.stop.failed);
}

test "PTY stopped-child fixture relinquishes ownership if waitpid reaps the child" {
    var child = try startShell("printf R; kill -STOP $$; exit 0");
    var owned_pid: ?c.pid_t = child.pid;
    defer cleanupChild(&child.pty, owned_pid);
    try expectStopped(&owned_pid);
    try testing.expectEqual(@as(?c.pid_t, child.pid), owned_pid);
    try testing.expectEqual(@as(c_int, 0), c.kill(child.pid, .CONT));
    try testing.expectError(error.ChildDidNotStop, expectStopped(&owned_pid));
    try testing.expectEqual(@as(?c.pid_t, null), owned_pid);
}

test "PTY delivers a 10 MiB paste byte-exact under backpressure" {
    var allocations = testing.FailingAllocator.init(testing.allocator, .{});
    var child = try startStoppedRawReader();
    defer cleanupChild(&child.pty, child.pid);
    const payload = try testing.allocator.alloc(u8, 10 * mib);
    defer testing.allocator.free(payload);
    var rng = std.Random.DefaultPrng.init(42);
    rng.random().bytes(payload);

    try child.pty.configureInput(allocations.allocator(), input_limits);
    try testing.expect(!child.pty.wantsWrite());
    try child.pty.enqueueInput(.{ .paste = 1 }, payload);
    try testing.expectError(error.QueueFull, child.pty.enqueueInput(.user, payload[0 .. 7 * mib]));
    const blocked = child.pty.flushWrite(turn_budget);
    try testing.expect(blocked.stop == .would_block);
    try testing.expect(blocked.count > 0 and blocked.count < turn_budget);
    try testing.expect(child.pty.wantsWrite());
    const allocated = allocations.allocated_bytes;
    try testing.expect(allocated <= 2 * (input_limits.user + input_limits.reply));

    try testing.expectEqual(@as(c_int, 0), c.kill(child.pid, .CONT));
    try pumpEcho(&child.pty, &.{payload}, true);
    try testing.expectEqual(allocated, allocations.allocated_bytes);
    try testing.expectEqual(allocated, allocations.freed_bytes);
    try testing.expect(child.pty.flushWrite(turn_budget).stop == .empty);
}

test "PTY cancellation removes only unsent bytes from the selected 10 MiB paste" {
    var child = try startStoppedRawReader();
    defer cleanupChild(&child.pty, child.pid);
    try child.pty.configureInput(testing.allocator, input_limits);
    const payload = try testing.allocator.alloc(u8, 10 * mib);
    defer testing.allocator.free(payload);
    var rng = std.Random.DefaultPrng.init(41);
    rng.random().bytes(payload);
    try child.pty.enqueueInput(.{ .paste = 12 }, payload);
    try child.pty.enqueueInput(.reply, "reply");
    try child.pty.enqueueInput(.{ .paste = 13 }, "keep paste");
    try child.pty.enqueueInput(.user, "user");
    try child.pty.enqueueInput(.{ .paste = 12 }, "drop tail");

    const budgeted = child.pty.flushWrite(23);
    try testing.expectEqual(@as(usize, 23), budgeted.count);
    try testing.expect(budgeted.stop == .budget);
    const blocked = child.pty.flushWrite(turn_budget);
    try testing.expect(blocked.stop == .would_block);
    const sent = budgeted.count + blocked.count;
    try testing.expect(sent < payload.len);
    try testing.expectEqual(payload.len - sent + "drop tail".len, child.pty.cancelPaste(12));
    try testing.expectEqual(@as(usize, 0), child.pty.cancelPaste(12));
    try child.pty.enqueueInput(.reply, "last");
    try testing.expect(child.pty.wantsWrite());

    try testing.expectEqual(@as(c_int, 0), c.kill(child.pid, .CONT));
    try pumpEcho(&child.pty, &.{ payload[0..sent], "reply", "keep paste", "user", "last" }, false);
    try child.pty.enqueueInput(.{ .paste = 99 }, "only entry");
    try testing.expectEqual(@as(usize, "only entry".len), child.pty.cancelPaste(99));
    try testing.expect(!child.pty.wantsWrite());
}

test "PTY input bounds include small-entry overhead and leave room for replies" {
    var allocations = testing.FailingAllocator.init(testing.allocator, .{});
    var pty = try Pty.open(default_size, null);
    defer pty.close();
    try testing.expectError(error.InputNotConfigured, pty.enqueueInput(.user, "x"));
    const limits: Pty.InputLimits = .{ .user = 4096, .reply = 2048 };
    try pty.configureInput(allocations.allocator(), limits);
    try testing.expectError(error.InputAlreadyConfigured, pty.configureInput(testing.allocator, limits));
    for (0..limits.user) |_| {
        pty.enqueueInput(.user, "x") catch |err| {
            try testing.expectEqual(error.QueueFull, err);
            break;
        };
    } else return error.QueueAcceptedTooManySmallEntries;
    try pty.enqueueInput(.reply, "y");
    try testing.expect(allocations.allocated_bytes <= 2 * (limits.user + limits.reply));
    try testing.expect(pty.wantsWrite());
    pty.close();
    try testing.expect(!pty.wantsWrite());
    try testing.expectEqual(allocations.allocated_bytes, allocations.freed_bytes);
}

test "PTY input preserves state on allocation and I/O failures" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 3 });
    var queue: Queue = .{};
    defer queue.deinit();
    try queue.configure(failing.allocator(), input_limits);
    try queue.enqueue(.{ .paste = 1 }, "one");
    try testing.expectError(error.OutOfMemory, queue.enqueue(.{ .paste = 2 }, "two"));
    const result = queue.flushWrite(-1, turn_budget);
    try testing.expectEqual(@as(usize, 0), result.count);
    try testing.expectEqual(c.E.BADF, result.stop.failed);
    try testing.expect(queue.wantsWrite());
    try testing.expectEqual(@as(usize, 0), queue.cancelPaste(2));
    try testing.expectEqual(@as(usize, 3), queue.cancelPaste(1));
    try testing.expect(!queue.wantsWrite());
    try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
}

test "PTY resize applies cells and pixels and reports failure without changing cached size" {
    const pair = try Pty.openWithSlave(default_size, null);
    var pty = pair.pty;
    defer pty.close();
    defer _ = c.close(pair.slave);
    const size: pty_mod.Size = .{ .cols = 112, .rows = 41, .x_pixels = 896, .y_pixels = 656 };
    try pty.resize(size, null);
    var kernel: c.winsize = undefined;
    try testing.expectEqual(@as(c_int, 0), sys.ioctl(pair.slave, c.T.IOCGWINSZ, &kernel));
    try testing.expectEqual(size.cols, kernel.col);
    try testing.expectEqual(size.rows, kernel.row);
    try testing.expectEqual(size.x_pixels, kernel.xpixel);
    try testing.expectEqual(size.y_pixels, kernel.ypixel);
    try testing.expectError(error.InvalidSize, pty.resize(.{ .cols = 0, .rows = 40 }, null));
    try testing.expectEqual(size, pty.size);

    pty.close();
    var diag: pty_mod.Diagnostic = undefined;
    try testing.expectError(error.Winsize, pty.resize(default_size, &diag));
    try testing.expectEqual(pty_mod.Step.winsize, diag.step);
    try testing.expectEqual(c.E.BADF, diag.errno);
    try testing.expectEqual(size, pty.size);
}

test "PTY kernel resize signals the foreground process group" {
    var child = try startShell("trap 'stty size; exit 0' WINCH; printf R; while :; do read -r line; done");
    defer cleanupChild(&child.pty, child.pid);
    try child.pty.resize(.{ .cols = 121, .rows = 37 }, null);
    // Let the shell act on a pending trap even if its read was restarted.
    try child.pty.configureInput(testing.allocator, input_limits);
    try child.pty.enqueueInput(.user, "\n");
    const write = child.pty.flushWrite(turn_budget);
    try testing.expect(write.stop == .empty or write.stop == .eof);
    const deadline = now() + 5 * std.time.ns_per_s;
    var buf: [128]u8 = undefined;
    var len: usize = 0;
    while (true) {
        _ = try waitReady(child.pty.master, c.POLL.IN, deadline);
        const read = child.pty.drainRead(buf[len..]);
        len += read.count;
        if (read.stop == .eof) break;
        if (read.stop != .would_block) return error.UnexpectedRead;
    }
    try testing.expect(std.mem.indexOf(u8, buf[0..len], "37 121") != null);
}
