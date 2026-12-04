//! Adaptive output credit for one windowed subscription (P17.4).
//!
//! The attach contract grants a maximum window between 64 KiB and 4 MiB. A
//! stream starts at the minimum so a high-latency link does not queue a
//! multi-megabyte tail behind a keystroke, then grows toward the bandwidth-
//! delay product measured from acknowledgments. A link that predicts poorly
//! (a long stall) shrinks back to the minimum instead of waiting for an
//! overflow.
//!
//! This module only computes a byte limit. `subscriptions.Stream` keeps its
//! existing accounting, ordering and overflow behavior; adaptation can only
//! make the effective window smaller than the granted one.

const std = @import("std");
const limits = @import("protocol").limits;

pub const min_limit: u32 = limits.remote_output_window_min;
pub const max_limit: u32 = limits.remote_output_window_max;

/// A round trip at or below this is local enough that credit should not be
/// the bottleneck. The daemon and client share a socket in that case.
pub const local_rtt_ms: u64 = 2;

/// A sample older than this is treated as evidence of a stalled link rather
/// than a normal acknowledgment.
pub const stall_ms: u64 = 500;

pub const Adaptive = struct {
    granted: u32,
    limit: u32,
    srtt_ms: u64 = 0,
    rate_bytes_per_second: u64 = 0,
    last_ack_ms: ?u64 = null,
    last_acked_bytes: u64 = 0,
    samples: usize = 0,

    pub fn init(granted: u32) Adaptive {
        return .{
            .granted = granted,
            .limit = @min(granted, min_limit),
        };
    }

    /// The window the stream may actually use right now.
    pub fn effective(self: *const Adaptive) u32 {
        return @min(self.granted, self.limit);
    }

    /// Observe one cumulative acknowledgment. `sent_at_ms` is the time the
    /// highest acknowledged sequence was queued; `newly_acked` is the byte
    /// delta since the previous acknowledgment for this stream.
    pub fn observeAck(self: *Adaptive, now_ms: u64, sent_at_ms: u64, newly_acked: u64) void {
        if (self.granted == 0) return;

        if (now_ms >= sent_at_ms) {
            const rtt = now_ms - sent_at_ms;
            if (rtt <= stall_ms) {
                self.srtt_ms = if (self.srtt_ms == 0) rtt else (self.srtt_ms * 7 + rtt) / 8;
            } else {
                // The link stopped delivering long enough that the queued
                // tail itself is the problem. Do not let the estimate follow
                // a multi-second idle gap upward.
                self.limit = @min(self.limit, min_limit);
                self.srtt_ms = 0;
                self.rate_bytes_per_second = 0;
                self.last_ack_ms = now_ms;
                self.last_acked_bytes += newly_acked;
                return;
            }
        }

        if (self.last_ack_ms) |last| {
            const elapsed = now_ms -| last;
            if (elapsed > 0 and newly_acked > 0) {
                const sample = std.math.mul(u64, newly_acked, 1000) catch std.math.maxInt(u64);
                const rate = sample / elapsed;
                self.rate_bytes_per_second = if (self.rate_bytes_per_second == 0)
                    rate
                else
                    (self.rate_bytes_per_second * 7 + rate) / 8;
            }
        }
        self.last_ack_ms = now_ms;
        self.last_acked_bytes += newly_acked;
        self.samples += 1;
        self.recompute();
    }

    fn recompute(self: *Adaptive) void {
        if (self.granted <= min_limit) {
            self.limit = self.granted;
            return;
        }
        if (self.srtt_ms == 0) return;
        if (self.srtt_ms <= local_rtt_ms) {
            self.limit = self.granted;
            return;
        }
        if (self.rate_bytes_per_second == 0) return;

        const bdp = std.math.mul(u64, self.rate_bytes_per_second, self.srtt_ms) catch std.math.maxInt(u64);
        const target: u64 = std.math.clamp(bdp / 1000, @as(u64, min_limit), @as(u64, self.granted));

        // Shrink immediately when the link is slower than the current window
        // predicts; grow by at most half so one lucky sample cannot restore a
        // megabyte tail.
        const current: u64 = self.limit;
        const next = if (target < current)
            target
        else
            @min(target, current + current / 2 + 1);
        self.limit = @intCast(std.math.clamp(next, @as(u64, min_limit), @as(u64, self.granted)));
    }
};

const testing = std.testing;

test "a local link grows from the minimum to the granted window" {
    var adaptive = Adaptive.init(max_limit);
    try testing.expectEqual(min_limit, adaptive.effective());

    var sent_at: u64 = 0;
    var now: u64 = 0;
    for (0..8) |_| {
        now += 1;
        adaptive.observeAck(now, sent_at, min_limit);
        sent_at = now;
    }
    try testing.expectEqual(max_limit, adaptive.effective());
}

test "an 80 ms 5 Mbit/s link settles near its bandwidth-delay product" {
    var adaptive = Adaptive.init(max_limit);
    const bytes_per_window: u64 = 64 * 1024;

    var sent_at: u64 = 0;
    var now: u64 = 80;
    for (0..40) |_| {
        adaptive.observeAck(now, sent_at, bytes_per_window);
        sent_at = now;
        now += @max(@as(u64, 80), bytes_per_window * 1000 / 625_000);
    }

    // 5 Mbit/s over 80 ms is 50 KB in flight. The controller may allow up to
    // a small multiple while converging but must stay far below the 4 MiB
    // grant that would bury an echo behind seconds of flood output.
    try testing.expect(adaptive.effective() >= min_limit);
    try testing.expect(adaptive.effective() <= 256 * 1024);
    try testing.expect(adaptive.effective() < max_limit);
}

test "a long stall shrinks the window back to the minimum" {
    var adaptive = Adaptive.init(max_limit);
    var sent_at: u64 = 0;
    var now: u64 = 0;
    for (0..8) |_| {
        now += 1;
        adaptive.observeAck(now, sent_at, min_limit);
        sent_at = now;
    }
    try testing.expectEqual(max_limit, adaptive.effective());

    adaptive.observeAck(now + 1000, sent_at, min_limit);
    try testing.expectEqual(min_limit, adaptive.effective());
}

test "the effective window never leaves the documented range" {
    for ([_]u32{ min_limit, 512 * 1024, max_limit }) |granted| {
        var adaptive = Adaptive.init(granted);
        try testing.expect(adaptive.effective() <= granted);
        try testing.expect(adaptive.effective() >= @min(granted, min_limit));
        adaptive.observeAck(1, 0, min_limit);
        adaptive.observeAck(2, 1, min_limit);
        try testing.expect(adaptive.effective() <= granted);
        try testing.expect(adaptive.effective() >= @min(granted, min_limit));
    }
}
