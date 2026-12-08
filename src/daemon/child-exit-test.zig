//! Kernel integration tests with one direct child in the endurance loop.

const std = @import("std");
const c = std.c;
const testing = std.testing;
const pty = @import("pty");
const scheduler = @import("event-loop.zig");
const EventLoop = scheduler.EventLoop;
const PaneHandle = scheduler.PaneHandle;

const wait: c.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
const poll: c.timespec = .{ .sec = 0, .nsec = 0 };
const size: pty.Size = .{ .cols = 80, .rows = 24 };

extern "c" fn cfmakeraw(settings: *c.termios) void;

const Started = struct {
    child: pty.Child,
    exited: c.fd_t = -1,
};

/// Use a raw PTY and direct posix_spawn to isolate the scheduler. The PTY
/// module's separate spawn tests cover daVinci's controlling-TTY launcher.
///
/// The child is adopted with a held slave, like the daemon's own spawn path.
fn start(script: [*:0]const u8) !pty.Child {
    return (try startObserved(script, false, true)).child;
}

/// A child without a held slave, so closing its last slave descriptor
/// produces PTY EOF the way a daemon that holds no reference observes it.
fn startUnheld(script: [*:0]const u8) !pty.Child {
    return (try startObserved(script, false, false)).child;
}

/// With `observe`, fd 3 in the child is a pipe whose EOF means it has exited.
/// This observes exit without consuming the status or touching the PTY buffer:
/// a waitid(WNOWAIT) probe discards buffered output on Darwin. With `hold`,
/// ownership of the slave moves to the returned child.
fn startObserved(script: [*:0]const u8, observe: bool, hold: bool) !Started {
    var opened = try pty.Pty.openWithSlave(size, null);
    errdefer opened.pty.close();
    var slave_owned = true;
    defer {
        if (slave_owned) _ = c.close(opened.slave);
    }

    var settings: c.termios = undefined;
    try testing.expectEqual(@as(c_int, 0), c.tcgetattr(opened.slave, &settings));
    cfmakeraw(&settings);
    try testing.expectEqual(@as(c_int, 0), c.tcsetattr(opened.slave, .NOW, &settings));

    var notify: [2]c.fd_t = .{ -1, -1 };
    if (observe) try testing.expectEqual(@as(c_int, 0), c.pipe(&notify));
    errdefer for (notify) |fd| {
        if (fd >= 0) _ = c.close(fd);
    };

    var actions: c.posix_spawn_file_actions_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_init(&actions));
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    for (0..3) |fd|
        try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_adddup2(&actions, opened.slave, @intCast(fd)));
    if (observe)
        try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_adddup2(&actions, notify[1], 3));
    var attrs: c.posix_spawnattr_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.posix_spawnattr_init(&attrs));
    defer _ = c.posix_spawnattr_destroy(&attrs);
    try testing.expectEqual(@as(c_int, 0), c.posix_spawnattr_setflags(&attrs, .{ .CLOEXEC_DEFAULT = true }));

    var pid: c.pid_t = undefined;
    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", script };
    try testing.expectEqual(@as(c_int, 0), c.posix_spawn(&pid, "/bin/sh", &actions, &attrs, &argv, &.{null}));
    if (observe) {
        _ = c.close(notify[1]);
        notify[1] = -1;
    }
    if (hold) slave_owned = false;
    return .{
        .child = .{ .pid = pid, .pty = opened.pty, .slave = if (hold) opened.slave else null },
        .exited = notify[0],
    };
}

const Trace = struct {
    handle: PaneHandle,
    pid: c.pid_t,
    expected: []const u8,
    seen: usize = 0,
    read_eof: bool = false,
    status: ?pty.ExitStatus = null,
    bytes_at_exit: usize = 0,
    reap_notified: bool = false,

    pub fn onControl(_: *Trace, _: *EventLoop, _: scheduler.ControlHandle, _: scheduler.ControlReady) !void {
        return error.UnexpectedControl;
    }

    pub fn onBeforeChildReap(self: *Trace, loop: *EventLoop, handle: PaneHandle, pid: c.pid_t) !void {
        try testing.expectEqual(self.handle, handle);
        try testing.expectEqual(self.pid, pid);
        try testing.expect(!self.reap_notified);
        // The child is still owned and un-reaped when the hook runs.
        try testing.expectEqual(@as(?c.pid_t, pid), loop.childPid(handle));
        self.reap_notified = true;
    }

    pub fn onOutput(self: *Trace, loop: *EventLoop, handle: PaneHandle, bytes: []const u8) !void {
        try testing.expectEqual(self.handle, handle);
        try testing.expectEqual(if (self.status == null) self.pid else null, loop.childPid(handle));
        try testing.expect(bytes.len <= self.expected.len - self.seen);
        try testing.expectEqualSlices(u8, self.expected[self.seen..][0..bytes.len], bytes);
        self.seen += bytes.len;
    }

    pub fn onStop(self: *Trace, _: *EventLoop, handle: PaneHandle, stop: scheduler.Stop, pending: bool) !void {
        try testing.expectEqual(self.handle, handle);
        try testing.expect(!pending);
        try testing.expectEqual(.read_eof, std.meta.activeTag(stop));
        try testing.expect(!self.read_eof);
        self.read_eof = true;
    }

    pub fn onChildExit(self: *Trace, loop: *EventLoop, handle: PaneHandle, status: pty.ExitStatus) !void {
        try testing.expectEqual(self.handle, handle);
        try testing.expect(self.reap_notified);
        try testing.expect(self.status == null);
        try testing.expectEqual(@as(?c.pid_t, null), loop.childPid(handle));
        try expectReaped(self.pid);
        self.bytes_at_exit = self.seen;
        self.status = status;
    }

    fn turn(self: *Trace, loop: *EventLoop, deadline: u64) !void {
        if (try now() >= deadline) return error.ChildExitTimedOut;
        try loop.runOnce(&wait, self);
    }

    fn untilExit(self: *Trace, loop: *EventLoop, deadline: u64) !void {
        while (self.status == null) try self.turn(loop, deadline);
    }
};

fn now() !u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return error.Clock;
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

fn expectReaped(pid: c.pid_t) !void {
    const rc = c.waitpid(pid, null, c.W.NOHANG);
    try testing.expectEqual(@as(c.pid_t, -1), rc);
    try testing.expectEqual(c.E.CHILD, c.errno(rc));
}

fn openFdCount() usize {
    var count: usize = 0;
    for (0..1024) |fd| {
        if (c.fcntl(@intCast(fd), c.F.GETFD) != -1) count += 1;
    }
    return count;
}

fn adopt(loop: *EventLoop, child: pty.Child, expected: []const u8) !Trace {
    const handle = try loop.addChild(child);
    return .{ .handle = handle, .pid = child.pid, .expected = expected };
}

/// Waits for the child's exit note without reaping it, so the loop's first
/// turn starts after a real exit while the child's held slave remains open.
fn waitForExit(pid: c.pid_t, deadline: u64) !void {
    const Queue = @import("kqueue.zig").Queue;
    const queue = try Queue.open();
    defer queue.close();
    queue.change(.{
        .ident = @intCast(pid),
        .filter = c.EVFILT.PROC,
        .flags = c.EV.ADD | c.EV.ONESHOT,
        .fflags = c.NOTE.EXIT,
        .data = 0,
        .udata = 0,
    }) catch |err| switch (err) {
        // The child can finish before the watch exists.
        error.ProcessGone => return,
        else => return err,
    };
    var events: [1]c.Kevent = undefined;
    while (true) {
        const timeout: c.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
        const ready = try queue.wait(&events, &timeout);
        if (ready.len != 0) return;
        if (try now() >= deadline) return error.ChildExitTimedOut;
    }
}

test "10000 immediate PTY exits preserve output, reap once and release descriptors" {
    const baseline = openFdCount();
    {
        var loop = try EventLoop.init(testing.allocator);
        defer loop.deinit();
        const loop_baseline = openFdCount();
        const end = try now() + 180 * std.time.ns_per_s;
        for (0..10_000) |index| {
            const began = try now();
            if (began >= end) return error.ChildEnduranceTimedOut;
            var child = try start("printf 'last-bytes'; exit 73");
            var trace = adopt(&loop, child, "last-bytes") catch |err| {
                child.abort();
                return err;
            };
            try trace.untilExit(&loop, @min(end, began + 2 * std.time.ns_per_s));
            try testing.expectEqual(pty.ExitStatus{ .exited = 73 }, trace.status.?);
            try testing.expectEqual(trace.expected.len, trace.bytes_at_exit);
            try loop.removePane(trace.handle);
            if (index % 100 == 0) try testing.expectEqual(loop_baseline, openFdCount());
        }
        try testing.expectEqual(loop_baseline, openFdCount());
        try expectReaped(-1);
    }
    try testing.expectEqual(baseline, openFdCount());
}

test "a child that exits before the first turn is drained before exit is published" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    var started = try startObserved("printf 'last-bytes'; exit 73", true, true);
    defer {
        if (started.exited >= 0) _ = c.close(started.exited);
    }
    try waitForExit(started.child.pid, try now() + 2 * std.time.ns_per_s);

    var trace = adopt(&loop, started.child, "last-bytes") catch |err| {
        started.child.abort();
        return err;
    };
    const end = try now() + 2 * std.time.ns_per_s;
    try trace.untilExit(&loop, end);
    try testing.expectEqual(pty.ExitStatus{ .exited = 73 }, trace.status.?);
    try testing.expectEqual(trace.expected.len, trace.bytes_at_exit);
    try loop.removePane(trace.handle);
}

test "adopting an already exited child drains output and reaps once" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    var started = try startObserved("printf 'early'; exit 42", true, true);
    defer {
        if (started.exited >= 0) _ = c.close(started.exited);
    }
    var owned = true;
    defer if (owned) started.child.abort();

    // EOF on fd 3 says the child exited, without consuming its status or
    // discarding the PTY buffer the way waitid(WNOWAIT) does on Darwin.
    var byte: [1]u8 = undefined;
    while (true) {
        const n = c.read(started.exited, &byte, byte.len);
        if (n == 0) break;
        if (n < 0) {
            if (c.errno(n) == .INTR) continue;
            return error.ExitNotify;
        }
    }
    _ = c.close(started.exited);
    started.exited = -1;

    var trace = try adopt(&loop, started.child, "early");
    owned = false;
    const end = try now() + 2 * std.time.ns_per_s;
    try trace.untilExit(&loop, end);
    try testing.expectEqual(pty.ExitStatus{ .exited = 42 }, trace.status.?);
    try testing.expectEqual(trace.expected.len, trace.bytes_at_exit);
    try loop.runOnce(&poll, &trace);
}

test "PTY EOF does not reap a stopped child, which reports its eventual signal exit" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    var child = try startUnheld("exec 0<&- 1>&- 2>&-; kill -STOP $$");
    var trace = adopt(&loop, child, "") catch |err| {
        child.abort();
        return err;
    };
    const end = try now() + 2 * std.time.ns_per_s;
    while (!trace.read_eof) try trace.turn(&loop, end);
    try testing.expect(trace.status == null);
    try testing.expectEqual(@as(?c.pid_t, child.pid), loop.childPid(trace.handle));
    try testing.expectError(error.ChildStillOwned, loop.removePane(trace.handle));
    try testing.expectEqual(@as(c_int, 0), c.kill(child.pid, .KILL));
    try trace.untilExit(&loop, end);
    try testing.expectEqual(pty.ExitStatus{ .signaled = .KILL }, trace.status.?);
    try loop.removePane(trace.handle);
}

test "a background descendant can write after the leader was drained and reaped" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    var child = try start(
        "exec 3<&0; (IFS= read -r line && printf '%s' \"$line\") <&3 & printf 'lead'; exit 17",
    );
    var trace = adopt(&loop, child, "leadlater") catch |err| {
        child.abort();
        return err;
    };
    const end = try now() + 2 * std.time.ns_per_s;
    try trace.untilExit(&loop, end);
    try testing.expectEqual(pty.ExitStatus{ .exited = 17 }, trace.status.?);
    try testing.expectEqual(@as(usize, 4), trace.bytes_at_exit);
    try testing.expect(!trace.read_eof);
    try loop.enqueueInput(trace.handle, .user, "later\n");
    while (!trace.read_eof) try trace.turn(&loop, end);
    try testing.expectEqual(trace.expected.len, trace.seen);
    try loop.removePane(trace.handle);
}

test "loop teardown closes and reaps a still-owned direct child" {
    const baseline = openFdCount();
    var pid: c.pid_t = undefined;
    {
        var loop = try EventLoop.init(testing.allocator);
        defer loop.deinit();
        var child = try start("kill -STOP $$");
        _ = adopt(&loop, child, "") catch |err| {
            child.abort();
            return err;
        };
        pid = child.pid;
    }
    try expectReaped(pid);
    try testing.expectEqual(baseline, openFdCount());
}
