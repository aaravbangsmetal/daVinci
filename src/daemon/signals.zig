//! Process termination signals through a self-pipe.
//!
//! macOS kqueue has no signal filter, and a handler cannot touch daemon state.
//! The handler writes one byte to a nonblocking pipe instead; the daemon's
//! existing control readiness then drains it on the owner thread. A stop that
//! arrives between loop turns stays readable until that turn, so it is never
//! lost to a check/wait race.

const std = @import("std");
const c = std.c;

const max_signals = 4;

pub const termination = [_]c.SIG{ .TERM, .INT };

var handler_write_fd: c.fd_t = -1;

pub const Relay = struct {
    read_fd: c.fd_t,
    write_fd: c.fd_t,
    installed: [max_signals]c.SIG = @splat(.TERM),
    previous: [max_signals]c.Sigaction = @splat(.{ .handler = .{ .handler = null }, .mask = 0, .flags = 0 }),
    count: usize = 0,

    pub fn install(which: []const c.SIG) !Relay {
        if (which.len > max_signals) return error.TooManySignals;
        var fds: [2]c.fd_t = undefined;
        if (c.pipe(&fds) != 0) return error.Pipe;
        errdefer for (fds) |fd| {
            _ = c.close(fd);
        };
        for (fds) |fd| {
            _ = c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
            _ = c.fcntl(fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true })));
        }

        handler_write_fd = fds[1];
        const action: c.Sigaction = .{
            .handler = .{ .handler = handle },
            .mask = 0,
            .flags = 0,
        };
        var relay = Relay{ .read_fd = fds[0], .write_fd = fds[1] };
        for (which) |signal| {
            var previous: c.Sigaction = undefined;
            if (c.sigaction(signal, &action, &previous) != 0) {
                relay.deinit();
                return error.Signal;
            }
            relay.installed[relay.count] = signal;
            relay.previous[relay.count] = previous;
            relay.count += 1;
        }
        return relay;
    }

    pub fn deinit(self: *Relay) void {
        for (self.installed[0..self.count], self.previous[0..self.count]) |signal, previous| {
            _ = c.sigaction(signal, &previous, null);
        }
        self.count = 0;
        handler_write_fd = -1;
        _ = c.close(self.read_fd);
        _ = c.close(self.write_fd);
    }

    /// Drain every queued signal byte and return the most recent number.
    pub fn drain(self: *Relay) ?c_int {
        var last: ?c_int = null;
        var buffer: [64]u8 = undefined;
        while (true) {
            const result = c.read(self.read_fd, &buffer, buffer.len);
            switch (c.errno(result)) {
                .SUCCESS => {
                    const count: usize = @intCast(result);
                    if (count == 0) return last;
                    for (buffer[0..count]) |byte| last = @as(c_int, byte);
                },
                .INTR => continue,
                .AGAIN => return last,
                else => return last,
            }
        }
    }
};

fn handle(signal: c.SIG) callconv(.c) void {
    const fd = handler_write_fd;
    if (fd < 0) return;
    const byte: [1]u8 = .{@intCast(@backingInt(signal) & 0xff)};
    _ = c.write(fd, &byte, 1);
}

const testing = std.testing;

test "relay records a signal and drains it on the owner thread" {
    var relay = try Relay.install(&[_]c.SIG{.USR1});
    defer relay.deinit();

    try testing.expectEqual(@as(c_int, 0), c.raise(.USR1));
    var received: ?c_int = null;
    for (0..100) |_| {
        if (relay.drain()) |signal| {
            received = signal;
            break;
        }
        const pause: c.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };
        _ = c.nanosleep(&pause, null);
    }
    try testing.expectEqual(@as(?c_int, @intCast(@backingInt(c.SIG.USR1))), received);
}
