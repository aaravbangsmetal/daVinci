//! Exercises the scheduler with kernel readiness and real, raw-mode PTYs.

const std = @import("std");
const c = std.c;
const testing = std.testing;
const pty = @import("pty");
const limits = @import("protocol").limits;
const scheduler = @import("event-loop.zig");
const EventLoop = scheduler.EventLoop;
const PaneHandle = scheduler.PaneHandle;
const ControlHandle = scheduler.ControlHandle;
const size: pty.Size = .{ .cols = 120, .rows = 40 };
const poll: c.timespec = .{ .sec = 0, .nsec = 0 };
const wait: c.timespec = .{ .sec = 0, .nsec = 50 * std.time.ns_per_ms };

extern "c" fn cfmakeraw(settings: *c.termios) void;

const RawPane = struct {
    handle: PaneHandle,
    slave: c.fd_t,

    fn open(loop: *EventLoop) !RawPane {
        var opened = try pty.Pty.openWithSlave(size, null);
        errdefer opened.pty.close();
        errdefer _ = c.close(opened.slave);
        var settings: c.termios = undefined;
        try testing.expectEqual(@as(c_int, 0), c.tcgetattr(opened.slave, &settings));
        cfmakeraw(&settings);
        try testing.expectEqual(@as(c_int, 0), c.tcsetattr(opened.slave, .NOW, &settings));
        return .{ .handle = try loop.addPane(opened.pty), .slave = opened.slave };
    }

    fn close(self: RawPane, loop: *EventLoop) void {
        loop.removePane(self.handle) catch @panic("raw pane unexpectedly owns a child");
        _ = c.close(self.slave);
    }
};

const ControlPipe = struct {
    fds: [2]c.fd_t,
    handle: ControlHandle,

    fn open(loop: *EventLoop) !ControlPipe {
        var fds: [2]c.fd_t = undefined;
        try testing.expectEqual(@as(c_int, 0), c.pipe(&fds));
        errdefer for (fds) |fd| {
            _ = c.close(fd);
        };
        for (fds) |fd|
            try testing.expectEqual(@as(c_int, 0), c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)));
        try setNonblocking(fds[0]);
        return .{ .fds = fds, .handle = try loop.watchControl(fds[0]) };
    }

    fn close(self: ControlPipe, loop: *EventLoop) void {
        loop.unwatchControl(self.handle) catch @panic("control unwatch failed");
        for (self.fds) |fd| _ = c.close(fd);
    }
};

fn setNonblocking(fd: c.fd_t) !void {
    try testing.expectEqual(@as(c_int, 0), c.fcntl(fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true }))));
}

fn send(fd: c.fd_t, bytes: []const u8) !void {
    try testing.expectEqual(@as(isize, @intCast(bytes.len)), c.write(fd, bytes.ptr, bytes.len));
}

const Trace = struct {
    control_fd: c.fd_t = -1,
    order: [3]enum { control, output, stop } = undefined,
    output_order: [2]PaneHandle = undefined,
    count: usize = 0,
    output_count: usize = 0,
    bytes: usize = 0,

    pub fn onControl(self: *Trace, _: *EventLoop, _: ControlHandle, _: scheduler.ControlReady) !void {
        var byte: [1]u8 = undefined;
        try testing.expectEqual(@as(isize, 1), c.read(self.control_fd, &byte, byte.len));
        self.order[self.count] = .control;
        self.count += 1;
    }

    pub fn onOutput(self: *Trace, _: *EventLoop, pane: PaneHandle, bytes: []const u8) !void {
        self.order[self.count] = .output;
        self.count += 1;
        self.output_order[self.output_count] = pane;
        self.output_count += 1;
        self.bytes += bytes.len;
    }

    pub fn onStop(self: *Trace, _: *EventLoop, _: PaneHandle, stop: scheduler.Stop, pending: bool) !void {
        try testing.expectEqual(.read_eof, std.meta.activeTag(stop));
        try testing.expect(!pending);
        self.order[self.count] = .stop;
        self.count += 1;
    }
};

test "control dispatch precedes a rotating sparse set of ready PTYs" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    const control = try ControlPipe.open(&loop);
    defer control.close(&loop);
    const left = try RawPane.open(&loop);
    defer left.close(&loop);
    const unused = try RawPane.open(&loop);
    const right = try RawPane.open(&loop);
    defer right.close(&loop);
    unused.close(&loop);

    for (0..2) |turn| {
        try send(left.slave, "l");
        try send(right.slave, "r");
        try send(control.fds[1], "c");
        var trace: Trace = .{ .control_fd = control.fds[0] };
        try loop.runOnce(&wait, &trace);
        try testing.expectEqual(@as(usize, 3), trace.count);
        try testing.expectEqual(.control, trace.order[0]);
        try testing.expectEqual(@as(usize, 2), trace.output_count);
        try testing.expectEqualSlices(PaneHandle, if (turn == 0)
            &.{ left.handle, right.handle }
        else
            &.{ right.handle, left.handle }, &trace.output_order);
    }
}

test "read budget preserves ready tail and delivers it before EOF" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    var sockets: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &sockets));
    defer _ = c.close(sockets[1]);

    // A socket supplies more than one turn of already queued bytes even
    // on systems where the kernel PTY output buffer is much smaller.
    const pane = open: {
        var stream: pty.Pty = .{ .master = sockets[0], .size = size, .slave_path_buf = undefined, .slave_path_len = 0 };
        errdefer stream.close();
        try setNonblocking(sockets[0]);
        break :open try loop.addPane(stream);
    };
    try setNonblocking(sockets[1]);
    const capacity: c_int = 4 * limits.pty_read_budget;
    try testing.expectEqual(@as(c_int, 0), c.setsockopt(sockets[1], c.SOL.SOCKET, c.SO.SNDBUF, &capacity, @sizeOf(c_int)));
    try testing.expectEqual(@as(c_int, 0), c.setsockopt(sockets[0], c.SOL.SOCKET, c.SO.RCVBUF, &capacity, @sizeOf(c_int)));
    const payload: [limits.pty_read_budget + 1]u8 = @splat('b');
    try send(sockets[1], &payload);
    try testing.expectEqual(@as(c_int, 0), c.shutdown(sockets[1], c.SHUT.WR));

    var trace: Trace = .{};
    try loop.runOnce(&poll, &trace);
    try testing.expectEqual(@as(usize, limits.pty_read_budget), trace.bytes);
    try testing.expectEqual(@as(usize, 1), trace.count);
    trace = .{};
    try loop.runOnce(&poll, &trace);
    try testing.expectEqual(@as(usize, 1), trace.bytes);
    try testing.expectEqual(@as(usize, 2), trace.count);
    try testing.expectEqual(.output, trace.order[0]);
    try testing.expectEqual(.stop, trace.order[1]);
    try testing.expectError(error.WriteClosed, loop.enqueueInput(pane, .user, "q"));

    trace = .{};
    try loop.runOnce(&poll, &trace);
    try testing.expectEqual(@as(usize, 0), trace.count);
}

test "empty, flushed, cancelled and rejected input leave no write interest" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var loop = try EventLoop.init(failing.allocator());
    defer loop.deinit();
    const pane = try RawPane.open(&loop);
    defer pane.close(&loop);
    try setNonblocking(pane.slave);

    const closed = c.dup(pane.slave);
    try testing.expect(closed >= 0);
    try testing.expectEqual(@as(c_int, 0), c.close(closed));
    try testing.expectError(error.Register, loop.watchControl(closed));
    try testing.expectError(error.DuplicateDescriptor, loop.watchControl(loop.panes[0].?.device.master));

    try testing.expectEqual(@as(usize, 0), (try loop.queue.wait(&loop.events, &poll)).len);
    try loop.enqueueInput(pane.handle, .{ .paste = 1 }, "cancel");
    try testing.expectEqual(@as(usize, 6), try loop.cancelPaste(pane.handle, 1));
    try testing.expectEqual(@as(usize, 0), (try loop.queue.wait(&loop.events, &poll)).len);

    try send(pane.slave, "r");
    try loop.enqueueInput(pane.handle, .user, "w");
    var trace: Trace = .{};
    try loop.runOnce(&wait, &trace);
    try testing.expectEqual(@as(usize, 1), trace.bytes);
    var input: [1]u8 = undefined;
    try testing.expectEqual(@as(isize, 1), c.read(pane.slave, &input, input.len));
    try testing.expectEqual(@as(u8, 'w'), input[0]);
    try testing.expectEqual(@as(usize, 0), (try loop.queue.wait(&loop.events, &poll)).len);

    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, loop.enqueueInput(pane.handle, .reply, "reply"));
    try testing.expectEqual(@as(usize, 0), (try loop.queue.wait(&loop.events, &poll)).len);
}

test "backpressured PTY resumes queued writes on later turns" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    const pane = try RawPane.open(&loop);
    defer pane.close(&loop);
    try setNonblocking(pane.slave);

    const payload: [2 * limits.pty_read_budget]u8 = @splat('w');
    try loop.enqueueInput(pane.handle, .user, &payload);
    var trace: Trace = .{};
    try loop.runOnce(&wait, &trace);
    const deadline = try now() + 5 * std.time.ns_per_s;
    var received: usize = 0;
    var buffer: [4096]u8 = undefined;
    while (received < payload.len) {
        const n = c.read(pane.slave, &buffer, buffer.len);
        if (n > 0) {
            const len: usize = @intCast(n);
            try testing.expect(len <= payload.len - received);
            try testing.expectEqualSlices(u8, payload[received..][0..len], buffer[0..len]);
            received += len;
            continue;
        }
        try testing.expect(n < 0 and c.errno(n) == .AGAIN);
        if (try now() >= deadline) return error.PtyWriteTimedOut;
        try loop.runOnce(&wait, &trace);
    }
    try testing.expectEqual(@as(usize, 0), trace.count);
    try testing.expectEqual(@as(usize, 0), (try loop.queue.wait(&loop.events, &poll)).len);
}

const Child = struct {
    pane: PaneHandle,
    pid: c.pid_t,

    fn start(loop: *EventLoop, path: [*:0]const u8) !Child {
        const raw = try RawPane.open(loop);
        errdefer raw.close(loop);

        // The test only needs a byte producer or echoer. Controlling TTY
        // and the production launcher are covered by the PTY module tests.
        var actions: c.posix_spawn_file_actions_t = undefined;
        try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_init(&actions));
        defer _ = c.posix_spawn_file_actions_destroy(&actions);
        for (0..3) |fd|
            try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_adddup2(&actions, raw.slave, @intCast(fd)));
        var attrs: c.posix_spawnattr_t = undefined;
        try testing.expectEqual(@as(c_int, 0), c.posix_spawnattr_init(&attrs));
        defer _ = c.posix_spawnattr_destroy(&attrs);
        try testing.expectEqual(@as(c_int, 0), c.posix_spawnattr_setflags(&attrs, .{ .CLOEXEC_DEFAULT = true }));
        var pid: c.pid_t = undefined;
        try testing.expectEqual(@as(c_int, 0), c.posix_spawn(&pid, path, &actions, &attrs, &.{ path, null }, &.{ "LANG=C", null }));
        _ = c.close(raw.slave);
        return .{ .pane = raw.handle, .pid = pid };
    }
};

const floods = 9;
const samples = 1000;

const FloodProbe = struct {
    control_fd: c.fd_t,
    floods: []const Child,
    echo: PaneHandle,
    counts: [floods]usize = @splat(0),
    pending: ?u8 = null,
    echoes: usize = 0,

    pub fn onControl(self: *FloodProbe, loop: *EventLoop, _: ControlHandle, _: scheduler.ControlReady) !void {
        var marker: [1]u8 = undefined;
        try testing.expectEqual(@as(isize, 1), c.read(self.control_fd, &marker, marker.len));
        try testing.expect(self.pending == null);
        try loop.enqueueInput(self.echo, .user, &marker);
        self.pending = marker[0];
    }

    pub fn onOutput(self: *FloodProbe, _: *EventLoop, pane: PaneHandle, bytes: []const u8) !void {
        try testing.expect(bytes.len <= limits.pty_read_budget);
        if (pane == self.echo) {
            const marker = self.pending orelse return error.UnexpectedEcho;
            try testing.expectEqualSlices(u8, &.{marker}, bytes);
            self.pending = null;
            self.echoes += 1;
            return;
        }
        for (self.floods, 0..) |child, index| {
            if (child.pane != pane) continue;
            self.counts[index] += bytes.len;
            return;
        }
        return error.UnknownPane;
    }

    pub fn onStop(_: *FloodProbe, _: *EventLoop, _: PaneHandle, _: scheduler.Stop, _: bool) !void {
        return error.UnexpectedProbeStop;
    }

    fn warm(self: *const FloodProbe) bool {
        for (self.counts) |count| {
            if (count < limits.pty_read_budget) return false;
        }
        return true;
    }
};

fn now() !u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return error.Clock;
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

fn runUntil(loop: *EventLoop, deadline: u64, probe: *FloodProbe) !void {
    if (try now() >= deadline) return error.FloodProbeTimedOut;
    try loop.runOnce(&wait, probe);
}

test "nine flooding PTYs advance alongside 1000 control-to-echo samples" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    const control = try ControlPipe.open(&loop);
    defer control.close(&loop);
    var children: [floods + 1]Child = undefined;
    var started: usize = 0;
    defer {
        for (children[0..started]) |child| {
            _ = c.kill(child.pid, .KILL);
            loop.removePane(child.pane) catch @panic("probe pane unexpectedly owns a child");
        }
        for (children[0..started]) |child| {
            // Darwin can wait for the master to close while exiting.
            while (c.waitpid(child.pid, null, 0) < 0 and c.errno(@as(c_int, -1)) == .INTR) {}
        }
    }
    for (&children, 0..) |*child, index| {
        child.* = try Child.start(&loop, if (index == floods) "/bin/cat" else "/usr/bin/yes");
        started += 1;
    }
    var probe: FloodProbe = .{
        .control_fd = control.fds[0],
        .floods = children[0..floods],
        .echo = children[floods].pane,
    };
    const warm_deadline = try now() + 5 * std.time.ns_per_s;
    while (!probe.warm()) try runUntil(&loop, warm_deadline, &probe);

    const before = probe.counts;
    var latencies: [samples]u64 = undefined;
    const start = try now();
    const deadline = start + 15 * std.time.ns_per_s;
    for (&latencies, 0..) |*latency, index| {
        const marker: u8 = @truncate(index);
        const sent = try now();
        try send(control.fds[1], &.{marker});
        while (probe.echoes == index) try runUntil(&loop, deadline, &probe);
        try testing.expectEqual(index + 1, probe.echoes);
        latency.* = try now() - sent;
    }
    const elapsed = try now() - start;
    const after = probe.counts;
    for (0..8) |_| try runUntil(&loop, deadline, &probe);
    try testing.expectEqual(samples, probe.echoes);

    // Use the counters at the end of the sample window. Later turns
    // exercise duplicate detection only.
    var drained: usize = 0;
    var min_bytes: usize = std.math.maxInt(usize);
    for (before, after) |initial, final| {
        try testing.expect(final > initial);
        drained += final - initial;
        min_bytes = @min(min_bytes, final - initial);
    }
    std.mem.sort(u64, &latencies, {}, std.sort.asc(u64));
    const seconds = @as(f64, @floatFromInt(elapsed)) / std.time.ns_per_s;
    std.debug.print("\nPTY flood: {d} floods, {d} echoes, {d:.1} MB/s, min {d} bytes per flood, p50 {d:.3} ms, p99 {d:.3} ms, max {d:.3} ms\n", .{
        floods,                                                                   samples,                                                                         @as(f64, @floatFromInt(drained)) / seconds / 1_000_000,               min_bytes,
        @as(f64, @floatFromInt(latencies[samples / 2 - 1])) / std.time.ns_per_ms, @as(f64, @floatFromInt(latencies[samples * 99 / 100 - 1])) / std.time.ns_per_ms, @as(f64, @floatFromInt(latencies[samples - 1])) / std.time.ns_per_ms,
    });
}

test "control write interest reports writability and can be disabled" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    var fds: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &fds));
    defer for (fds) |fd| {
        _ = c.close(fd);
    };
    try setNonblocking(fds[0]);
    const handle = try loop.watchControl(fds[0]);
    defer loop.unwatchControl(handle) catch {};
    try loop.setControlWrite(handle, true);

    const Handler = struct {
        writes: usize = 0,

        pub fn onControl(self: *@This(), event_loop: *EventLoop, control: ControlHandle, ready: scheduler.ControlReady) !void {
            try testing.expect(ready.write);
            try testing.expect(!ready.read);
            self.writes += 1;
            try event_loop.setControlWrite(control, false);
        }

        pub fn onOutput(_: *@This(), _: *EventLoop, _: PaneHandle, _: []const u8) !void {
            return error.UnexpectedOutput;
        }

        pub fn onStop(_: *@This(), _: *EventLoop, _: PaneHandle, _: scheduler.Stop, _: bool) !void {
            return error.UnexpectedStop;
        }
    };

    var handler: Handler = .{};
    try loop.runOnce(&wait, &handler);
    try testing.expectEqual(@as(usize, 1), handler.writes);
    handler = .{};
    try loop.runOnce(&poll, &handler);
    try testing.expectEqual(@as(usize, 0), handler.writes);
}

test "termination hook rejects a session from another generation" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    const raw = try RawPane.open(&loop);
    defer _ = c.close(raw.slave);

    const session: pty.termination.Session = .{
        .generation = EventLoop.paneGeneration(raw.handle) + 1,
        .leader_pid = 1,
        .leader_uuid = @splat(0),
        .uid = c.geteuid(),
    };
    try testing.expectError(error.GenerationMismatch, loop.identifyPane(raw.handle, session));
    try loop.removePane(raw.handle);
}

test "termination hook rejects a removed pane before the process boundary" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();
    const raw = try RawPane.open(&loop);
    defer _ = c.close(raw.slave);

    const session: pty.termination.Session = .{
        .generation = EventLoop.paneGeneration(raw.handle),
        .leader_pid = 1,
        .leader_uuid = @splat(0),
        .uid = c.geteuid(),
    };
    try loop.identifyPane(raw.handle, session);
    try loop.removePane(raw.handle);
    try testing.expectError(error.StalePane, loop.requestTermination(raw.handle, .kill));
}
