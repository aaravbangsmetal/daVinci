//! One owner thread schedules control readiness and PTY I/O. The loop owns
//! adopted PTYs, and borrows control descriptors until they are unwatched.

const std = @import("std");
const c = std.c;
const pty = @import("pty");
const Pty = pty.Pty;
const limits = @import("protocol").limits;
const Queue = @import("kqueue.zig").Queue;

extern "c" fn tcgetpgrp(fd: c.fd_t) c.pid_t;

pub const PaneHandle = enum(u64) { _ };
pub const ControlHandle = enum(u64) { _ };

pub const Stop = union(enum) {
    read_eof,
    read_failed: c.E,
    write_eof,
    write_failed: c.E,
};

pub const ControlReady = struct {
    read: bool = false,
    write: bool = false,
    eof: bool = false,
    write_eof: bool = false,
    data: isize = 0,
    flags: u32 = 0,
};

const control_max = limits.clients_max + 1; // Peers and listener.
const write_budget = limits.pty_read_budget;

const Tag = packed struct(u64) {
    index: u16,
    kind: enum(u1) { pane, control },
    generation: u47,

    fn raw(tag: Tag) u64 {
        return @bitCast(tag);
    }
};

const Pane = struct {
    device: Pty,
    tag: Tag,
    child: ?ChildWatch = null,
    /// Held from adoption until the child is reaped and its output drained.
    /// Darwin flushes unread slave output when the last slave descriptor
    /// closes, so the loop keeps this reference open across the exit.
    slave: ?c.fd_t = null,
    read_enabled: bool = true,
    write_enabled: bool = false,
    write_closed: bool = false,
    /// Captured by lifecycle code while the shell is alive. Cleared with the
    /// slot; the daemon keeps the shell anchor unreaped until termination ends.
    termination: ?pty.termination.Session = null,
};

const ChildWatch = struct {
    pid: c.pid_t,
    exit_pending: bool = false,
    reap_notified: bool = false,
};

const Control = struct {
    fd: c.fd_t,
    tag: Tag,
    write_enabled: bool = false,
};

const Ready = struct {
    tag: ?Tag = null,
    read: bool = false,
    read_eof: bool = false,
    write: bool = false,
    write_eof: bool = false,
};

pub const EventLoop = struct {
    queue: Queue,
    allocator: std.mem.Allocator,
    panes: [limits.panes_max]?Pane = @splat(null),
    controls: [control_max]?Control = @splat(null),
    generation: u47 = 0,
    cursor: usize = 0,
    in_turn: bool = false,
    events: [limits.panes_max * 3 + control_max]c.Kevent = undefined,
    output: [limits.pty_read_budget]u8 = undefined,

    pub fn init(allocator: std.mem.Allocator) !EventLoop {
        return .{ .allocator = allocator, .queue = try Queue.open() };
    }

    /// Final teardown outside dispatch. Graceful session termination is
    /// driven in the loop before this last-resort cleanup.
    pub fn deinit(loop: *EventLoop) void {
        // Closing the queue removes all watches, including borrowed controls.
        loop.queue.close();
        for (&loop.panes) |*slot| {
            if (slot.*) |*pane| {
                releaseSlave(pane);
                pane.device.close();
                if (pane.child) |child| pty.abortChild(child.pid);
            }
        }
        loop.* = undefined;
    }

    /// Transfer ownership of a nonblocking PTY on success. On error the
    /// caller continues to own the descriptor and any existing input queue.
    pub fn addPane(loop: *EventLoop, device: Pty) !PaneHandle {
        return loop.adoptPane(device, null, null);
    }

    /// On success the loop owns the master, any held slave and sole reaping
    /// of the spawned direct child. On failure, the caller still owns all.
    pub fn addChild(loop: *EventLoop, child: pty.Child) !PaneHandle {
        if (child.pid <= 0) return error.InvalidChild;
        for (loop.panes) |slot| {
            if (slot) |pane| {
                if (pane.child) |watch| if (watch.pid == child.pid) return error.DuplicateChild;
            }
        }
        return loop.adoptPane(child.pty, .{ .pid = child.pid }, child.slave);
    }

    /// This PID is reserved only until the loop reaps it. Never cache it
    /// across turns for signaling. Re-resolve the handle on the owner thread.
    pub fn childPid(loop: *EventLoop, handle: PaneHandle) ?c.pid_t {
        const pane = loop.findPane(@bitCast(@backingInt(handle))) orelse return null;
        return if (pane.child) |child| child.pid else null;
    }

    /// Samples the PTY's foreground process on the owner thread. The result
    /// is a snapshot of untrusted OS bytes; callers never log it.
    pub fn processFacts(loop: *EventLoop, handle: PaneHandle) ?pty.ProcessFacts {
        const pane = loop.findPane(@bitCast(@backingInt(handle))) orelse return null;
        return pty.ProcessFacts.read(&pane.device);
    }

    /// The PTY's foreground process group, or null when the pane has no
    /// device or the terminal is gone. Used to attribute titles and progress.
    pub fn foregroundGroup(loop: *EventLoop, handle: PaneHandle) ?c.pid_t {
        const pane = loop.findPane(@bitCast(@backingInt(handle))) orelse return null;
        const pgid = tcgetpgrp(pane.device.master);
        return if (pgid > 0) pgid else null;
    }

    fn adoptPane(loop: *EventLoop, device: Pty, child: ?ChildWatch, slave: ?c.fd_t) !PaneHandle {
        try loop.checkDescriptor(device.master);
        for (&loop.panes, 0..) |*slot, index| {
            if (slot.* != null) continue;
            const tag = try loop.nextTag(@intCast(index), .pane);
            var owned = device;
            try owned.configureInput(loop.allocator, .{
                .user = limits.pending_input_per_pane_max,
                .reply = limits.pending_replies_per_pane_max,
            });
            slot.* = .{ .device = owned, .tag = tag, .child = child, .slave = slave };
            errdefer slot.* = null;
            try loop.change(device.master, c.EVFILT.READ, c.EV.ADD, tag);
            errdefer loop.change(device.master, c.EVFILT.READ, c.EV.DELETE, tag) catch {};
            if (child) |watch| {
                loop.queue.change(.{
                    .ident = @intCast(watch.pid),
                    .filter = c.EVFILT.PROC,
                    .flags = c.EV.ADD | c.EV.ONESHOT,
                    .fflags = c.NOTE.EXIT,
                    .data = 0,
                    .udata = @intCast(tag.raw()),
                }) catch |err| switch (err) {
                    // Darwin may reject the watch after the child exited.
                    // Keep the PID owned and use the usual drain/reap path.
                    error.ProcessGone => slot.*.?.child.?.exit_pending = true,
                    else => return err,
                };
            }
            return @fromBackingInt(@intCast(tag.raw()));
        }
        return error.PaneLimit;
    }

    /// Closing a master must not discard the only owner of an unreaped PID.
    pub fn removePane(loop: *EventLoop, handle: PaneHandle) error{ChildStillOwned}!void {
        const tag: Tag = @bitCast(@backingInt(handle));
        const pane = loop.findPane(tag) orelse return;
        if (pane.child != null) return error.ChildStillOwned;
        const fd = pane.device.master;
        // close(2) also clears fd watches if the explicit delete fails.
        loop.change(fd, c.EVFILT.READ, c.EV.DELETE, tag) catch {};
        if (pane.write_enabled) loop.change(fd, c.EVFILT.WRITE, c.EV.DELETE, tag) catch {};
        releaseSlave(pane);
        pane.device.close();
        loop.panes[tag.index] = null;
    }

    /// Borrow a nonblocking control descriptor. The owner must unwatch it
    /// before closing it. Control handlers consume a bounded amount per turn.
    pub fn watchControl(loop: *EventLoop, fd: c.fd_t) !ControlHandle {
        try loop.checkDescriptor(fd);
        for (&loop.controls, 0..) |*slot, index| {
            if (slot.* != null) continue;
            const tag = try loop.nextTag(@intCast(index), .control);
            slot.* = .{ .fd = fd, .tag = tag };
            errdefer slot.* = null;
            try loop.change(fd, c.EVFILT.READ, c.EV.ADD, tag);
            return @fromBackingInt(@intCast(tag.raw()));
        }
        return error.ControlLimit;
    }

    pub fn unwatchControl(loop: *EventLoop, handle: ControlHandle) !void {
        const tag: Tag = @bitCast(@backingInt(handle));
        const control = loop.findControl(tag) orelse return;
        try loop.change(control.fd, c.EVFILT.READ, c.EV.DELETE, tag);
        if (control.write_enabled) loop.change(control.fd, c.EVFILT.WRITE, c.EV.DELETE, tag) catch {};
        loop.controls[tag.index] = null;
    }

    /// Asks for write readiness on a borrowed control descriptor. Queue bytes
    /// in the handler, then disable interest when the queue drains.
    pub fn setControlWrite(loop: *EventLoop, handle: ControlHandle, enabled: bool) !void {
        const tag: Tag = @bitCast(@backingInt(handle));
        const control = loop.findControl(tag) orelse return error.StaleControl;
        if (control.write_enabled == enabled) return;
        try loop.change(control.fd, c.EVFILT.WRITE, if (enabled) c.EV.ADD else c.EV.DELETE, tag);
        control.write_enabled = enabled;
    }

    pub fn enqueueInput(loop: *EventLoop, handle: PaneHandle, kind: Pty.InputKind, bytes: []const u8) !void {
        const pane = loop.findPane(@bitCast(@backingInt(handle))) orelse return error.StalePane;
        if (pane.write_closed) return error.WriteClosed;
        // Install interest before accepting bytes. A registration failure
        // then leaves the FIFO untouched, so the caller can retry safely.
        if (bytes.len != 0) try loop.setWriteInterest(pane, true);
        pane.device.enqueueInput(kind, bytes) catch |err| {
            try loop.syncWriteInterest(pane);
            return err;
        };
        try loop.syncWriteInterest(pane);
    }

    pub fn cancelPaste(loop: *EventLoop, handle: PaneHandle, id: u64) !usize {
        const pane = loop.findPane(@bitCast(@backingInt(handle))) orelse return error.StalePane;
        const cancelled = pane.device.cancelPaste(id);
        try loop.syncWriteInterest(pane);
        return cancelled;
    }

    pub fn resize(loop: *EventLoop, handle: PaneHandle, size: pty.Size, diag: ?*pty.Diagnostic) !void {
        const pane = loop.findPane(@bitCast(@backingInt(handle))) orelse return error.StalePane;
        try pane.device.resize(size, diag);
    }

    /// The generation encoded in a pane handle. Lifecycle code uses the same
    /// value when it captures the session identity.
    pub fn paneGeneration(handle: PaneHandle) u64 {
        const tag: Tag = @bitCast(@backingInt(handle));
        return @intCast(tag.generation);
    }

    /// Record the process identity captured for a pane. The session generation
    /// must match the handle, so a later stale handle cannot name a pane slot
    /// that has been reused.
    pub fn identifyPane(loop: *EventLoop, handle: PaneHandle, session: pty.termination.Session) !void {
        const tag: Tag = @bitCast(@backingInt(handle));
        const pane = loop.findPane(tag) orelse return error.StalePane;
        if (session.generation != paneGeneration(handle)) return error.GenerationMismatch;
        pane.termination = session;
    }

    /// Run one termination phase for the session recorded for this pane. The
    /// caller sends `.hangup`, waits the grace period, then sends `.kill` and
    /// closes the master. A stale or unidentified handle never signals.
    pub fn requestTermination(
        loop: *EventLoop,
        handle: PaneHandle,
        phase: pty.termination.Phase,
    ) !pty.termination.Report {
        const tag: Tag = @bitCast(@backingInt(handle));
        const pane = loop.findPane(tag) orelse return error.StalePane;
        const session = pane.termination orelse return error.NotIdentified;
        return pty.termination.request(&session, @intCast(tag.generation), phase);
    }

    /// Poll once and dispatch through handler.onControl(loop, handle, ready),
    /// handler.onOutput(loop, handle, bytes) and
    /// handler.onStop(loop, handle, stop, has_pending_input). When adopting
    /// children, also provide handler.onChildExit(loop, handle, status), and
    /// optionally handler.onBeforeChildReap(loop, handle, pid). That hook runs
    /// once after the last drain and before waitpid, so the owner can move the
    /// pane to a closing state without inventing a termination path. It must
    /// not remove the pane: the loop still owns the unreaped child. A child
    /// adopted with a held slave keeps it open until after the exit drain.
    /// Callbacks may change registrations. Output is borrowed for the call.
    pub fn runOnce(loop: *EventLoop, timeout: ?*const c.timespec, handler: anytype) !void {
        if (loop.in_turn) return error.ReentrantTurn;
        loop.in_turn = true;
        defer loop.in_turn = false;
        try loop.dispatch(try loop.queue.wait(&loop.events, loop.exitTimeout(timeout)), handler);
    }

    const exit_retry: c.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };

    fn exitTimeout(loop: *const EventLoop, timeout: ?*const c.timespec) ?*const c.timespec {
        if (timeout) |requested| {
            if (requested.sec == 0 and requested.nsec <= exit_retry.nsec) return requested;
        }
        // A one-shot NOTE_EXIT has no follow-up event when waitpid has not
        // caught up yet. Retry promptly without spinning or stalling other I/O.
        for (&loop.panes) |*slot| {
            if (slot.*) |*pane| {
                if (pane.child) |child| if (child.exit_pending) return &exit_retry;
            }
        }
        return timeout;
    }

    fn dispatch(loop: *EventLoop, events: []const c.Kevent, handler: anytype) !void {
        // Latch one-shot process events before any callback can return an
        // error. Control callbacks still run before pane callbacks.
        for (events) |event| {
            if (event.filter != c.EVFILT.PROC) continue;
            const tag: Tag = @bitCast(@as(u64, event.udata));
            const pane = loop.findPane(tag) orelse continue;
            const child = if (pane.child) |*watch| watch else continue;
            if (event.ident != @as(usize, @intCast(child.pid))) continue;
            if (event.flags & c.EV.ERROR != 0) return error.Readiness;
            if (event.fflags & c.NOTE.EXIT != 0) child.exit_pending = true;
        }

        // A control callback can remove a pane or another control that also
        // appears in this batch. Resolve every token against current state.
        for (events) |event| {
            const tag: Tag = @bitCast(@as(u64, event.udata));
            const control = loop.findControl(tag) orelse continue;
            if (event.ident != @as(usize, @intCast(control.fd))) continue;
            if (event.flags & c.EV.ERROR != 0) return error.Readiness;
            const handle: ControlHandle = @fromBackingInt(@intCast(tag.raw()));
            switch (event.filter) {
                c.EVFILT.READ => try handler.onControl(loop, handle, .{
                    .read = true,
                    .eof = event.flags & c.EV.EOF != 0,
                    .data = event.data,
                    .flags = event.fflags,
                }),
                c.EVFILT.WRITE => {
                    if (!control.write_enabled) continue;
                    try handler.onControl(loop, handle, .{
                        .write = true,
                        .write_eof = event.flags & c.EV.EOF != 0,
                        .data = event.data,
                        .flags = event.fflags,
                    });
                },
                else => continue,
            }
        }

        var ready: [limits.panes_max]Ready = @splat(.{});
        for (events) |event| {
            const tag: Tag = @bitCast(@as(u64, event.udata));
            const pane = loop.findPane(tag) orelse continue;
            if (event.ident != @as(usize, @intCast(pane.device.master))) continue;
            if (event.flags & c.EV.ERROR != 0) return error.Readiness;
            const flags = &ready[tag.index];
            const eof = event.flags & c.EV.EOF != 0;
            switch (event.filter) {
                c.EVFILT.READ => {
                    flags.read = pane.read_enabled;
                    flags.read_eof = flags.read_eof or eof;
                },
                c.EVFILT.WRITE => {
                    flags.write = pane.write_enabled;
                    flags.write_eof = flags.write_eof or eof;
                },
                else => continue,
            }
            flags.tag = tag;
        }
        try loop.serviceReady(&ready, handler);
    }

    fn serviceReady(loop: *EventLoop, ready: []const Ready, handler: anytype) !void {
        const start = loop.cursor;
        var first = true;
        for (0..ready.len) |offset| {
            const index = (start + offset) % ready.len;
            const pane = if (loop.panes[index]) |*current| current else continue;
            const tag = pane.tag;
            const flags = ready[index];
            const current_flags = if (flags.tag != null and flags.tag.?.raw() == tag.raw()) flags else Ready{};
            const exited = if (pane.child) |child| child.exit_pending else false;
            if (!exited and !current_flags.read and !current_flags.write) continue;
            if (first) {
                // Rotate among ready panes even if live slots are sparse.
                loop.cursor = (index + 1) % ready.len;
                first = false;
            }
            if (exited or current_flags.read) {
                const drained = try loop.serviceRead(tag, current_flags.read_eof, handler);
                if (exited and drained) try loop.reapChild(tag, handler);
            }
            if (current_flags.write) try loop.serviceWrite(tag, current_flags.write_eof, handler);
        }
    }

    /// False means the budget ran out before EOF or no-data.
    fn serviceRead(loop: *EventLoop, tag: Tag, eof: bool, handler: anytype) !bool {
        const pane = loop.findPane(tag) orelse return true;
        if (!pane.read_enabled) return true;
        const result = pane.device.drainRead(&loop.output);
        if (result.count != 0)
            try handler.onOutput(loop, @fromBackingInt(@intCast(tag.raw())), loop.output[0..result.count]);

        const stop: Stop = switch (result.stop) {
            .budget => return false,
            .would_block => if (eof) .read_eof else return true,
            .eof => .read_eof,
            .failed => |errno| .{ .read_failed = errno },
        };
        const current = loop.findPane(tag) orelse return true;
        try loop.change(current.device.master, c.EVFILT.READ, c.EV.DISABLE, tag);
        current.read_enabled = false;
        try loop.stopWrite(current);
        try handler.onStop(loop, @fromBackingInt(@intCast(tag.raw())), stop, current.device.wantsWrite());
        return true;
    }

    fn reapChild(loop: *EventLoop, tag: Tag, handler: anytype) !void {
        const pane = loop.findPane(tag) orelse return;
        if (pane.child == null) return;
        // PTY EOF alone never authorizes a wait. A NOTE_EXIT can arrive
        // before waitpid is ready, so retain ownership on WNOHANG's zero.
        const Handler = handlerType(@TypeOf(handler));
        if (!@hasDecl(Handler, "onChildExit")) return error.MissingChildExitHandler;
        const handle: PaneHandle = @fromBackingInt(@intCast(tag.raw()));
        const pid = pane.child.?.pid;
        if (!pane.child.?.reap_notified) {
            // Mark before the callback so a later turn cannot repeat it.
            pane.child.?.reap_notified = true;
            if (@hasDecl(Handler, "onBeforeChildReap"))
                try handler.onBeforeChildReap(loop, handle, pid);
        }
        const status = pty.reapChild(pid) catch |err| {
            // We must not signal or wait on this PID again after ECHILD.
            pane.child = null;
            releaseSlave(pane);
            return err;
        } orelse return;
        pane.child = null;
        // The exit is final only after the last drain. Releasing the held
        // slave now lets a later read reach EOF; the kernel discards nothing
        // because every queued byte was delivered above.
        releaseSlave(pane);
        try handler.onChildExit(loop, handle, status);
    }

    /// Drop the slave reference kept for an exited child. After the final
    /// drain it holds no unread output, so the last close is safe.
    fn releaseSlave(pane: *Pane) void {
        if (pane.slave) |slave| {
            _ = c.close(slave);
            pane.slave = null;
        }
    }

    fn serviceWrite(loop: *EventLoop, tag: Tag, eof: bool, handler: anytype) !void {
        const pane = loop.findPane(tag) orelse return;
        if (!pane.write_enabled) return;
        const result = pane.device.flushWrite(write_budget);
        const stop: Stop = switch (result.stop) {
            .empty, .budget => return loop.syncWriteInterest(pane),
            .would_block => if (eof) .write_eof else return,
            .eof => .write_eof,
            .failed => |errno| .{ .write_failed = errno },
        };
        try loop.stopWrite(pane);
        try handler.onStop(loop, @fromBackingInt(@intCast(tag.raw())), stop, pane.device.wantsWrite());
    }

    fn stopWrite(loop: *EventLoop, pane: *Pane) !void {
        try loop.setWriteInterest(pane, false);
        pane.write_closed = true;
    }

    fn syncWriteInterest(loop: *EventLoop, pane: *Pane) !void {
        try loop.setWriteInterest(pane, !pane.write_closed and pane.device.wantsWrite());
    }

    fn setWriteInterest(loop: *EventLoop, pane: *Pane, enabled: bool) !void {
        if (pane.write_enabled == enabled) return;
        try loop.change(pane.device.master, c.EVFILT.WRITE, if (enabled) c.EV.ADD else c.EV.DELETE, pane.tag);
        pane.write_enabled = enabled;
    }

    fn change(loop: *EventLoop, fd: c.fd_t, filter: i16, flags: u16, tag: Tag) !void {
        try loop.queue.change(.{
            .ident = @intCast(fd),
            .filter = filter,
            .flags = flags,
            .fflags = 0,
            .data = 0,
            .udata = @intCast(tag.raw()),
        });
    }

    fn handlerType(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .pointer => |pointer| pointer.child,
            else => T,
        };
    }

    fn nextTag(loop: *EventLoop, index: u16, kind: @FieldType(Tag, "kind")) !Tag {
        if (loop.generation == std.math.maxInt(u47)) return error.GenerationExhausted;
        loop.generation += 1;
        return .{ .index = index, .kind = kind, .generation = loop.generation };
    }

    fn findPane(loop: *EventLoop, tag: Tag) ?*Pane {
        if (tag.kind != .pane or tag.index >= loop.panes.len) return null;
        if (loop.panes[tag.index]) |*pane| {
            if (pane.tag.raw() == tag.raw()) return pane;
        }
        return null;
    }

    fn findControl(loop: *EventLoop, tag: Tag) ?*Control {
        if (tag.kind != .control or tag.index >= loop.controls.len) return null;
        if (loop.controls[tag.index]) |*control| {
            if (control.tag.raw() == tag.raw()) return control;
        }
        return null;
    }

    fn checkDescriptor(loop: *EventLoop, fd: c.fd_t) !void {
        if (fd < 0) return error.InvalidDescriptor;
        // kqueue identifies a watch by descriptor and filter. A duplicate
        // add would replace the first registration and strand its handle.
        for (loop.controls) |slot| {
            if (slot) |control| if (control.fd == fd) return error.DuplicateDescriptor;
        }
        for (loop.panes) |slot| {
            if (slot) |pane| if (pane.device.master == fd) return error.DuplicateDescriptor;
        }
    }
};

test "captured readiness cannot reach a reused pane slot and descriptor" {
    const testing = std.testing;
    const size: pty.Size = .{ .cols = 80, .rows = 24 };
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();

    const Handler = struct {
        removed: PaneHandle,
        control_fd: c.fd_t,
        control_seen: bool = false,
        output: usize = 0,

        pub fn onControl(self: *@This(), event_loop: *EventLoop, _: ControlHandle, _: ControlReady) !void {
            var byte: [1]u8 = undefined;
            try testing.expectEqual(@as(isize, 1), c.read(self.control_fd, &byte, byte.len));
            try event_loop.removePane(self.removed);
            self.control_seen = true;
        }

        pub fn onOutput(self: *@This(), _: *EventLoop, _: PaneHandle, bytes: []const u8) !void {
            self.output += bytes.len;
        }

        pub fn onStop(_: *@This(), _: *EventLoop, _: PaneHandle, _: Stop, _: bool) !void {
            return error.UnexpectedStop;
        }
    };

    var pipe: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&pipe));
    defer for (pipe) |fd| {
        _ = c.close(fd);
    };
    try testing.expectEqual(@as(c_int, 0), c.fcntl(pipe[0], c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true }))));
    const control = try loop.watchControl(pipe[0]);

    var old = try pty.Pty.openWithSlave(size, null);
    defer _ = c.close(old.slave);
    const old_handle = loop.addPane(old.pty) catch |err| {
        old.pty.close();
        return err;
    };
    const old_fd = old.pty.master;
    try testing.expectEqual(@as(isize, 1), c.write(old.slave, "x", 1));
    try testing.expectEqual(@as(isize, 1), c.write(pipe[1], "c", 1));
    const timeout: c.timespec = .{ .sec = 0, .nsec = 100 * std.time.ns_per_ms };
    const events = try loop.queue.wait(&loop.events, &timeout);
    try testing.expectEqual(@as(usize, 2), events.len);
    const captured = for (events) |event| {
        if (event.udata == @backingInt(old_handle)) break event;
    } else return error.MissingPaneEvent;

    var handler: Handler = .{ .removed = old_handle, .control_fd = pipe[0] };
    try loop.dispatch(events, &handler);
    try testing.expect(handler.control_seen);
    try testing.expectEqual(@as(usize, 0), handler.output);

    var replacement = try pty.Pty.openWithSlave(size, null);
    defer _ = c.close(replacement.slave);
    const replacement_handle = loop.addPane(replacement.pty) catch |err| {
        replacement.pty.close();
        return err;
    };
    try testing.expectEqual(old_fd, replacement.pty.master);
    const old_tag: Tag = @bitCast(@backingInt(old_handle));
    const new_tag: Tag = @bitCast(@backingInt(replacement_handle));
    try testing.expectEqual(old_tag.index, new_tag.index);
    try testing.expect(old_tag.generation != new_tag.generation);
    try testing.expectError(error.StalePane, loop.enqueueInput(old_handle, .user, "x"));
    try testing.expectEqual(@as(isize, 1), c.write(replacement.slave, "z", 1));

    try loop.dispatch(&.{captured}, &handler);
    try testing.expectEqual(@as(usize, 0), handler.output);
    try loop.runOnce(&timeout, &handler);
    try testing.expectEqual(@as(usize, 1), handler.output);
    try loop.unwatchControl(control);
}

test {
    _ = @import("child-exit-test.zig");
}
