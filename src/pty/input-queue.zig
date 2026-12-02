//! One bounded FIFO for user input, paste data and terminal replies.

const std = @import("std");
const c = std.c;

pub const Limits = struct {
    user: usize,
    reply: usize,
};

pub const Kind = union(enum) {
    user,
    reply,
    paste: u64,
};

pub const WriteResult = struct {
    count: usize,
    stop: union(enum) {
        empty,
        would_block,
        budget,
        eof,
        failed: c.E,
    },
};

pub const EnqueueError = error{ InputNotConfigured, QueueFull, OutOfMemory };

const Entry = struct {
    next: ?*Entry = null,
    kind: Kind,
    bytes: []u8,
    offset: usize = 0,

    fn charge(len: usize) usize {
        // Small inputs reserve enough to bound node overhead as well as
        // payload. Total live allocation size is at most twice the limits.
        return @max(len, @sizeOf(Entry));
    }
};

pub const Queue = struct {
    const Config = struct {
        allocator: std.mem.Allocator,
        limits: Limits,
    };

    config: ?Config = null,
    first: ?*Entry = null,
    last: ?*Entry = null,
    user_charge: usize = 0,
    reply_charge: usize = 0,

    pub fn configure(self: *Queue, allocator: std.mem.Allocator, limits: Limits) error{InputAlreadyConfigured}!void {
        if (self.config != null) return error.InputAlreadyConfigured;
        self.config = .{ .allocator = allocator, .limits = limits };
    }

    pub fn deinit(self: *Queue) void {
        while (self.first) |entry| self.remove(null, entry);
        self.* = .{};
    }

    pub fn enqueue(self: *Queue, kind: Kind, bytes: []const u8) EnqueueError!void {
        if (bytes.len == 0) return;
        const config = self.config orelse return error.InputNotConfigured;
        const reserved = self.chargeFor(kind);
        const limit = if (kind == .reply) config.limits.reply else config.limits.user;
        const charge = Entry.charge(bytes.len);
        if (charge > limit - reserved.*) return error.QueueFull;

        const entry = try config.allocator.create(Entry);
        errdefer config.allocator.destroy(entry);
        entry.* = .{ .kind = kind, .bytes = try config.allocator.dupe(u8, bytes) };
        if (self.last) |last| {
            last.next = entry;
        } else {
            self.first = entry;
        }
        self.last = entry;
        reserved.* += charge;
    }

    pub fn cancelPaste(self: *Queue, id: u64) usize {
        var dropped: usize = 0;
        var previous: ?*Entry = null;
        var next = self.first;
        while (next) |entry| {
            next = entry.next;
            if (entry.kind == .paste and entry.kind.paste == id) {
                dropped += entry.bytes.len - entry.offset;
                self.remove(previous, entry);
            } else {
                previous = entry;
            }
        }
        return dropped;
    }

    pub fn wantsWrite(self: *const Queue) bool {
        return self.first != null;
    }

    pub fn flushWrite(self: *Queue, master: c.fd_t, budget: usize) WriteResult {
        var count: usize = 0;
        while (self.first) |entry| {
            if (count == budget) return .{ .count = count, .stop = .budget };
            const remaining = entry.bytes[entry.offset..];
            const n = c.write(master, remaining.ptr, @min(remaining.len, budget - count));
            if (n == 0) return .{ .count = count, .stop = .would_block };
            if (n < 0) switch (c.errno(n)) {
                .INTR => continue,
                .AGAIN => return .{ .count = count, .stop = .would_block },
                .IO => return .{ .count = count, .stop = .eof },
                else => |errno| return .{ .count = count, .stop = .{ .failed = errno } },
            };
            const written: usize = @intCast(n);
            count += written;
            entry.offset += written;
            if (entry.offset == entry.bytes.len) self.remove(null, entry);
        }
        return .{ .count = count, .stop = .empty };
    }

    fn chargeFor(self: *Queue, kind: Kind) *usize {
        return if (kind == .reply) &self.reply_charge else &self.user_charge;
    }

    fn remove(self: *Queue, previous: ?*Entry, entry: *Entry) void {
        if (previous) |prev| {
            prev.next = entry.next;
        } else {
            self.first = entry.next;
        }
        if (self.last == entry) self.last = previous;

        self.chargeFor(entry.kind).* -= Entry.charge(entry.bytes.len);
        const allocator = self.config.?.allocator;
        allocator.free(entry.bytes);
        allocator.destroy(entry);
    }
};
