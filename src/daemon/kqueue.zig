//! Darwin readiness queue. The owning daemon thread applies every change.

const std = @import("std");
const c = std.c;

pub const Queue = struct {
    fd: c.fd_t,

    pub fn open() error{ Kqueue, Cloexec }!Queue {
        const fd = c.kqueue();
        if (fd < 0) return error.Kqueue;
        errdefer _ = c.close(fd);
        while (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) < 0) {
            if (c.errno(@as(c_int, -1)) != .INTR) return error.Cloexec;
        }
        return .{ .fd = fd };
    }

    pub fn close(queue: Queue) void {
        _ = c.close(queue.fd);
    }

    // Applying one change with no returned events lets kevent report
    // registration failures through errno, independently of ready I/O.
    pub fn change(queue: Queue, event: c.Kevent) error{ Register, ProcessGone }!void {
        var no_events: [0]c.Kevent = .{};
        while (true) {
            const rc = c.kevent(queue.fd, @ptrCast(&event), 1, &no_events, 0, null);
            if (rc == 0) return;
            switch (c.errno(rc)) {
                .INTR => continue,
                .NOENT => if (event.flags & c.EV.DELETE != 0) return,
                .SRCH => if (event.filter == c.EVFILT.PROC) return error.ProcessGone,
                else => {},
            }
            return error.Register;
        }
    }

    pub fn wait(queue: Queue, events: []c.Kevent, timeout: ?*const c.timespec) error{Poll}![]c.Kevent {
        const no_changes: [0]c.Kevent = .{};
        const count = c.kevent(queue.fd, &no_changes, 0, events.ptr, @intCast(events.len), timeout);
        if (count < 0) {
            // A caller with a deadline can recompute it before the next turn.
            if (c.errno(count) == .INTR) return events[0..0];
            return error.Poll;
        }
        return events[0..@intCast(count)];
    }
};
