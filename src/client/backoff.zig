//! Deterministic reconnect delays.
//!
//! The clock is supplied by the caller so tests can advance time without
//! sleeping. A successful attach resets the sequence; a failed attempt only
//! advances it.

const std = @import("std");

pub const Options = struct {
    initial_ms: u64 = 250,
    max_ms: u64 = 8 * std.time.ms_per_s,
};

pub const Backoff = struct {
    options: Options,
    next_ms: u64,
    attempt: u32 = 0,

    pub fn init(options: Options) Backoff {
        const initial = @max(@as(u64, 1), @min(options.initial_ms, options.max_ms));
        return .{ .options = options, .next_ms = initial };
    }

    /// The delay the current attempt should use.
    pub fn peek(self: *const Backoff) u64 {
        return self.next_ms;
    }

    /// Returns the delay for this attempt and prepares the next, larger one.
    pub fn next(self: *Backoff) u64 {
        const delay = self.next_ms;
        self.attempt +|= 1;
        const doubled = std.math.mul(u64, delay, 2) catch self.options.max_ms;
        self.next_ms = @min(self.options.max_ms, doubled);
        return delay;
    }

    pub fn reset(self: *Backoff) void {
        self.attempt = 0;
        self.next_ms = @max(@as(u64, 1), @min(self.options.initial_ms, self.options.max_ms));
    }
};

const testing = std.testing;

test "backoff doubles to the ceiling and resets after a success" {
    var backoff: Backoff = .init(.{ .initial_ms = 250, .max_ms = 2000 });
    try testing.expectEqual(@as(u64, 250), backoff.next());
    try testing.expectEqual(@as(u64, 500), backoff.next());
    try testing.expectEqual(@as(u64, 1000), backoff.next());
    try testing.expectEqual(@as(u64, 2000), backoff.next());
    try testing.expectEqual(@as(u64, 2000), backoff.next());
    try testing.expectEqual(@as(u32, 5), backoff.attempt);

    backoff.reset();
    try testing.expectEqual(@as(u32, 0), backoff.attempt);
    try testing.expectEqual(@as(u64, 250), backoff.peek());
    try testing.expectEqual(@as(u64, 250), backoff.next());
}

test "degenerate options stay bounded and never overflow" {
    var tiny: Backoff = .init(.{ .initial_ms = 0, .max_ms = 1 });
    try testing.expectEqual(@as(u64, 1), tiny.next());
    try testing.expectEqual(@as(u64, 1), tiny.next());

    var huge: Backoff = .init(.{ .initial_ms = std.math.maxInt(u64), .max_ms = std.math.maxInt(u64) });
    try testing.expectEqual(std.math.maxInt(u64), huge.next());
    try testing.expectEqual(std.math.maxInt(u64), huge.next());
    try testing.expectEqual(@as(u32, 2), huge.attempt);
}

test "attempt count saturates instead of wrapping" {
    var backoff: Backoff = .init(.{ .initial_ms = 1, .max_ms = 1 });
    backoff.attempt = std.math.maxInt(u32);
    _ = backoff.next();
    try testing.expectEqual(std.math.maxInt(u32), backoff.attempt);
}
