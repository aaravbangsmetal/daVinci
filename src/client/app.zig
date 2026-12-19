//! App-level client driver: one I/O thread for every machine connection.
//!
//! Connections do not own threads. `App` polls all ready descriptors in one
//! loop, then lets each connection handle reconnects and timers. Tests drive
//! `step` directly, so no test depends on scheduler timing.

const std = @import("std");
const protocol = @import("protocol");
const backoff = @import("backoff.zig");
const connection = @import("connection.zig");
const id = @import("id.zig");
const session_mod = @import("session.zig");
const transport_mod = @import("transport.zig");

const limits = protocol.limits;

pub const Options = struct {
    client_kind: protocol.handshake.ClientKind = .app,
    engine_build_id: []const u8 = connection.engine_build_id,
    session_limits: session_mod.Limits = .{},
    backoff: backoff.Options = .{},
    resync_backoff: backoff.Options = .{
        .initial_ms = limits.resync_backoff_initial_ms,
        .max_ms = limits.resync_backoff_max_ms,
    },
};

pub const Target = struct {
    machine: id.MachineId,
    transport: ?transport_mod.Transport = null,
    connector: ?connection.Connector = null,
    attach: ?connection.AttachOptions = null,
    backoff: ?backoff.Options = null,
    clipboard_write: bool = false,
};

pub const Error = error{
    DuplicateMachine,
    MachineLimit,
    AlreadyRunning,
    InvalidTarget,
    InvalidAttach,
    InvalidViewSize,
    InvalidWindow,
    InvalidEngineId,
} || std.mem.Allocator.Error || std.Thread.SpawnError;

pub const App = struct {
    allocator: std.mem.Allocator,
    options: Options,
    connections: std.ArrayList(*connection.Connection) = .empty,
    thread: ?std.Thread = null,
    running: std.atomic.Value(bool) = .init(false),
    thread_failed: bool = false,
    /// Read end of a nonblocking pipe that cuts a poll short when another
    /// thread queues input or a resize. Without it queued work waits for the
    /// next poll tick, which users feel as typing lag.
    wake_fd: ?std.posix.fd_t = null,

    pub fn init(allocator: std.mem.Allocator, options: Options) App {
        return .{ .allocator = allocator, .options = options };
    }

    pub fn deinit(self: *App) void {
        self.stop();
        for (self.connections.items) |item| {
            item.deinit();
            self.allocator.destroy(item);
        }
        self.connections.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn add(self: *App, target: Target) Error!*connection.Connection {
        if (target.transport == null and target.connector == null) return error.InvalidTarget;
        if (self.find(target.machine) != null) return error.DuplicateMachine;
        if (self.connections.items.len >= limits.machines_max) return error.MachineLimit;

        const item = try self.allocator.create(connection.Connection);
        errdefer self.allocator.destroy(item);
        item.* = try connection.Connection.init(self.allocator, .{
            .machine = target.machine,
            .client_kind = self.options.client_kind,
            .engine_build_id = self.options.engine_build_id,
            .attach = target.attach,
            .session_limits = self.options.session_limits,
            .backoff = target.backoff orelse self.options.backoff,
            .resync_backoff = self.options.resync_backoff,
            .clipboard_write = target.clipboard_write,
        }, target.transport, target.connector);
        errdefer item.deinit();
        try self.connections.append(self.allocator, item);
        return item;
    }

    /// Removes and destroys a connection. Call between `step` calls, or after
    /// `stop`; the I/O thread does not mutate the list.
    pub fn remove(self: *App, machine_id: id.MachineId) bool {
        for (self.connections.items, 0..) |item, index| {
            if (item.machine() != machine_id) continue;
            _ = self.connections.orderedRemove(index);
            item.deinit();
            self.allocator.destroy(item);
            return true;
        }
        return false;
    }

    pub fn find(self: *App, machine_id: id.MachineId) ?*connection.Connection {
        for (self.connections.items) |item| {
            if (item.machine() == machine_id) return item;
        }
        return null;
    }

    /// Every daemon-local stream ID is only meaningful with its machine.
    pub fn findStream(self: *App, scoped: id.ScopedId) ?*connection.Connection {
        const item = self.find(scoped.machine) orelse return null;
        if (item.streamId() != scoped.id) return null;
        return item;
    }

    pub fn start(self: *App) Error!void {
        if (self.thread != null) return error.AlreadyRunning;
        self.thread_failed = false;
        self.running.store(true, .release);
        errdefer self.running.store(false, .release);
        self.thread = try std.Thread.spawn(.{}, runThread, .{self});
    }

    pub fn stop(self: *App) void {
        if (self.thread) |thread| {
            self.running.store(false, .release);
            thread.join();
            self.thread = null;
        }
    }

    fn runThread(self: *App) void {
        while (self.running.load(.acquire)) {
            self.step(50) catch {
                self.thread_failed = true;
                break;
            };
        }
    }

    /// The app observed reachability return. Every disconnected machine gets
    /// its own phase-derived retry deadline instead of a shared instant.
    pub fn networkRestored(self: *App, now_ms: u64) void {
        for (self.connections.items) |item| item.networkRestored(now_ms);
    }

    /// The earliest deadline across every machine. A fully connected and idle
    /// fleet returns null, so idle cost is one fixed poll tick for the whole
    /// app, not one heartbeat per machine.
    pub fn nextWake(self: *const App, now_ms: u64) ?u64 {
        var earliest: ?u64 = null;
        for (self.connections.items) |item| {
            const wake = item.nextWake(now_ms) orelse continue;
            earliest = if (earliest) |value| @min(value, wake) else wake;
        }
        return earliest;
    }

    /// Services every connection once, then waits for readiness or the next
    /// reconnect/attach deadline. `max_wait_ms` is negative for no limit.
    pub fn step(self: *App, max_wait_ms: i32) !void {
        if (self.connections.items.len == 0) {
            if (max_wait_ms > 0) sleepMs(@intCast(max_wait_ms));
            return;
        }

        const before = connection.monotonicMs();
        for (self.connections.items) |item| item.step(before);

        var polls: [limits.machines_max * 2 + 1]std.posix.pollfd = undefined;
        var owners: [limits.machines_max * 2 + 1]Owner = undefined;
        var count: usize = 0;
        var timeout: i32 = max_wait_ms;
        const wake_index: ?usize = if (self.wake_fd) |fd| blk: {
            polls[count] = .{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 };
            count += 1;
            break :blk 0;
        } else null;

        for (self.connections.items) |item| {
            if (item.pollFd()) |fd| {
                polls[count] = .{ .fd = fd, .events = std.posix.POLL.IN | std.posix.POLL.ERR };
                owners[count] = .{ .item = item, .writable = false };
                count += 1;
            }
            if (item.writeFd()) |fd| {
                polls[count] = .{ .fd = fd, .events = std.posix.POLL.OUT | std.posix.POLL.ERR };
                owners[count] = .{ .item = item, .writable = true };
                count += 1;
            }
            if (item.nextWake(before)) |wake| {
                const wait = if (wake <= before) 0 else wake - before;
                timeout = minTimeout(timeout, wait);
            }
        }

        if (count == 0) {
            if (timeout > 0) sleepMs(@intCast(timeout));
        } else {
            _ = try std.posix.poll(polls[0..count], timeout);
            const ready_at = connection.monotonicMs();
            for (polls[0..count], owners[0..count], 0..) |poll, owner, index| {
                if (poll.revents == 0) continue;
                if (wake_index == index) {
                    drainWake(poll.fd);
                    continue;
                }
                if (owner.writable) {
                    owner.item.onWritable(ready_at);
                } else {
                    owner.item.onReadable(ready_at);
                }
            }
        }

        const after = connection.monotonicMs();
        for (self.connections.items) |item| item.step(after);
    }
};

fn drainWake(fd: std.posix.fd_t) void {
    var buffer: [64]u8 = undefined;
    while (true) {
        const read = std.c.read(fd, &buffer, buffer.len);
        if (read < @as(isize, @intCast(buffer.len))) return;
    }
}

const Owner = struct {
    item: *connection.Connection,
    writable: bool,
};

fn sleepMs(ms: u64) void {
    const request: std.c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = std.c.nanosleep(&request, null);
}

fn minTimeout(current: i32, wait_ms: u64) i32 {
    const capped: i32 = if (wait_ms > std.math.maxInt(i32)) std.math.maxInt(i32) else @intCast(wait_ms);
    if (current < 0) return capped;
    return @min(current, capped);
}

test {
    _ = @import("app-test.zig");
}
