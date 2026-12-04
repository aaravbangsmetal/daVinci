//! Deterministic reconnect delays.
//!
//! The clock is supplied by the caller so tests can advance time without
//! sleeping. A successful attach resets the sequence; a failed attempt only
//! advances it.
//!
//! `stagger_ms` spreads many machines across a window of retry phases. A shared
//! network outage otherwise makes every connection retry in the same tick when
//! the link returns. The phase is stable for a machine, so a retry keeps its
//! place instead of competing with the others after every attempt.

const std = @import("std");

pub const Options = struct {
    initial_ms: u64 = 250,
    max_ms: u64 = 8 * std.time.ms_per_s,
    /// Width of the per-machine phase window. Zero keeps the plain doubling.
    stagger_ms: u64 = 0,
    /// Stable machine seed. Zero derives nothing; callers pass an identity.
    seed: u64 = 0,
};

pub const Backoff = struct {
    options: Options,
    next_ms: u64,
    offset_ms: u64,
    attempt: u32 = 0,

    pub fn init(options: Options) Backoff {
        const initial = @max(@as(u64, 1), @min(options.initial_ms, options.max_ms));
        return .{
            .options = options,
            .next_ms = initial,
            .offset_ms = staggerOffset(options.seed, @min(options.stagger_ms, options.max_ms)),
        };
    }

    /// The delay the current attempt should use.
    pub fn peek(self: *const Backoff) u64 {
        return addSat(self.next_ms, self.offset_ms);
    }

    /// Returns the delay for this attempt and prepares the next, larger one.
    pub fn next(self: *Backoff) u64 {
        const delay = self.next_ms;
        self.attempt +|= 1;
        const doubled = std.math.mul(u64, delay, 2) catch self.options.max_ms;
        self.next_ms = @min(self.options.max_ms, doubled);
        return addSat(delay, self.offset_ms);
    }

    pub fn reset(self: *Backoff) void {
        self.attempt = 0;
        self.next_ms = @max(@as(u64, 1), @min(self.options.initial_ms, self.options.max_ms));
    }

    /// The stable part of this machine's retry phase.
    pub fn offset(self: *const Backoff) u64 {
        return self.offset_ms;
    }
};

/// A stable offset in `[0, span)` from a machine seed. This is a hash, not a
/// random source, so the same machine keeps the same phase across attempts and
/// process restarts while different machines spread out.
pub fn staggerOffset(seed: u64, span: u64) u64 {
    if (span == 0) return 0;
    var value = seed;
    value +%= 0x9e3779b97f4a7c15;
    value = (value ^ (value >> 30)) *% 0xbf58476d1ce4e5b9;
    value = (value ^ (value >> 27)) *% 0x94d049bb133111eb;
    value ^= value >> 31;
    return value % span;
}

fn addSat(a: u64, b: u64) u64 {
    return std.math.add(u64, a, b) catch std.math.maxInt(u64);
}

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

test "stagger keeps a machine's phase stable and spreads machines" {
    const span = 1000;
    var first = Backoff.init(.{ .initial_ms = 250, .max_ms = 8000, .stagger_ms = span, .seed = 7 });
    const phase = first.offset();
    try testing.expect(phase < span);
    try testing.expectEqual(addSat(250, phase), first.next());
    try testing.expectEqual(addSat(500, phase), first.next());
    try testing.expectEqual(addSat(1000, phase), first.next());

    first.reset();
    try testing.expectEqual(addSat(250, phase), first.peek());
    try testing.expectEqual(phase, first.offset());

    // Consecutive machine seeds must not share the same instant.
    var previous: ?u64 = null;
    var distinct: usize = 0;
    var smallest: u64 = span;
    var largest: u64 = 0;
    var seed: u64 = 0;
    while (seed < 64) : (seed += 1) {
        var backoff = Backoff.init(.{ .initial_ms = 250, .max_ms = 8000, .stagger_ms = span, .seed = seed });
        const value = backoff.offset();
        if (previous == null or value != previous.?) distinct += 1;
        previous = value;
        smallest = @min(smallest, value);
        largest = @max(largest, value);
    }
    try testing.expect(distinct >= 60);
    try testing.expect(largest - smallest >= span / 2);
}

test "stagger never exceeds the maximum plus its window" {
    var backoff = Backoff.init(.{ .initial_ms = 250, .max_ms = 2000, .stagger_ms = 500, .seed = 1 });
    var previous: u64 = 0;
    for (0..32) |_| {
        const delay = backoff.next();
        try testing.expect(delay >= 250);
        try testing.expect(delay <= 2500);
        try testing.expect(delay >= previous);
        previous = delay;
    }
    try testing.expectEqual(addSat(2000, backoff.offset()), backoff.next());
}

test "zero stagger leaves the original delays untouched" {
    var backoff = Backoff.init(.{ .initial_ms = 250, .max_ms = 2000, .seed = 9 });
    try testing.expectEqual(@as(u64, 0), backoff.offset());
    try testing.expectEqual(@as(u64, 250), backoff.next());
    try testing.expectEqual(@as(u64, 500), backoff.next());
}
