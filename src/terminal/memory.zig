//! Process-wide scrollback memory policy for a set of terminals.
//!
//! The engine already bounds each pane. A daemon also needs a ceiling for all
//! panes together. The policy compresses idle history first and only gives up
//! the oldest history when compression cannot reach the budget. Lowering a
//! pane's scrollback limit removes complete historical pages; the live screen
//! and the cursor are never part of that eviction.

const std = @import("std");
const engine_result = @import("engine-result.zig");

pub const Error = engine_result.Error;

pub const Mode = enum { incremental, full };

pub const Result = enum { unsupported, pending, complete };

/// Physical memory a terminal holds, converted from the engine's sized struct.
/// Image bytes are separate from resident page bytes there, so include both
/// when budgeting.
pub const Usage = struct {
    compression_supported: bool = false,
    primary_resident_bytes: u64 = 0,
    alternate_resident_bytes: u64 = 0,
    primary_compressed_pages: u64 = 0,
    alternate_compressed_pages: u64 = 0,
    primary_compressed_bytes: u64 = 0,
    alternate_compressed_bytes: u64 = 0,
    primary_image_bytes: u64 = 0,
    alternate_image_bytes: u64 = 0,

    pub fn budgetBytes(self: Usage) u64 {
        return self.primary_resident_bytes + self.alternate_resident_bytes +
            self.primary_image_bytes + self.alternate_image_bytes;
    }

    pub fn compressedPages(self: Usage) u64 {
        return self.primary_compressed_pages + self.alternate_compressed_pages;
    }
};

pub fn Pane(comptime Handle: type) type {
    return struct {
        handle: Handle,
        /// Hidden panes are compressed before visible ones.
        hidden: bool = false,
        /// Caller-maintained activity order. Smaller is older.
        last_active: u64 = 0,
    };
}

pub fn Policy(comptime Handle: type) type {
    return struct {
        const Self = @This();

        pub const PaneType = Pane(Handle);

        pub const Phase = enum { done, compress_hidden, compress_visible, evict };

        pub const Outcome = struct {
            bytes_before: u64,
            bytes_after: u64,
            compressed_hidden: usize = 0,
            compressed_visible: usize = 0,
            evicted: usize = 0,
            within_budget: bool = false,
            needs_more: bool = false,
            phase: Phase = .done,
        };

        panes: []const PaneType,
        budget_bytes: u64,

        pub fn init(panes: []const PaneType, budget_bytes: u64) Self {
            return .{ .panes = panes, .budget_bytes = budget_bytes };
        }

        /// One bounded pass. A pass performs at most one compression scan per
        /// pane and starts eviction only after every pane's scan has completed.
        /// Call again only while `needs_more` is set.
        pub fn enforce(self: *Self) Error!Outcome {
            var outcome: Outcome = .{ .bytes_before = 0, .bytes_after = 0 };
            var total = try self.measure();
            outcome.bytes_before = total;
            if (total <= self.budget_bytes) {
                outcome.bytes_after = total;
                outcome.within_budget = true;
                return outcome;
            }

            outcome.phase = .compress_hidden;
            var pending = try self.compressGroup(true, &outcome.compressed_hidden);
            total = try self.measure();
            if (total <= self.budget_bytes) return self.finish(outcome, total);
            if (pending) {
                outcome.bytes_after = total;
                outcome.needs_more = true;
                return outcome;
            }

            outcome.phase = .compress_visible;
            pending = try self.compressGroup(false, &outcome.compressed_visible);
            total = try self.measure();
            if (total <= self.budget_bytes) return self.finish(outcome, total);
            if (pending) {
                outcome.bytes_after = total;
                outcome.needs_more = true;
                return outcome;
            }

            outcome.phase = .evict;
            while (total > self.budget_bytes) {
                const index = try self.oldestHistoryPane() orelse break;
                if (!try evictOldest(self.panes[index].handle)) break;
                outcome.evicted += 1;
                total = try self.measure();
            }
            outcome.bytes_after = total;
            outcome.within_budget = total <= self.budget_bytes;
            if (outcome.within_budget) outcome.phase = .done;
            return outcome;
        }

        fn finish(self: *const Self, outcome: Outcome, total: u64) Outcome {
            _ = self;
            var done = outcome;
            done.bytes_after = total;
            done.within_budget = true;
            done.needs_more = false;
            done.phase = .done;
            return done;
        }

        fn measure(self: *const Self) Error!u64 {
            var total: u64 = 0;
            for (self.panes) |pane| total += (try pane.handle.memoryUsage()).budgetBytes();
            return total;
        }

        fn compressGroup(self: *const Self, hidden: bool, count: *usize) Error!bool {
            var pending = false;
            for (self.panes) |pane| {
                if (pane.hidden != hidden) continue;
                // Full mode keeps a pass bounded: incremental mode reports
                // pending again when restarted on an already idle pane, so a
                // stateless policy could not tell progress from a new pass.
                // The caller runs this only while the budget is exceeded.
                switch (try pane.handle.compress(.full)) {
                    .pending => pending = true,
                    .complete => count.* += 1,
                    .unsupported => {},
                }
            }
            return pending;
        }

        /// The least recently active pane that still retains history.
        fn oldestHistoryPane(self: *const Self) Error!?usize {
            var best: ?usize = null;
            for (self.panes, 0..) |pane, index| {
                if (try pane.handle.scrollbackBytes() == 0) continue;
                if (best == null or pane.last_active < self.panes[best.?].last_active) {
                    best = index;
                }
            }
            return best;
        }
    };
}

/// Halve the configured limit so the engine prunes the oldest complete pages.
/// Repeating reaches zero, which retains the live screen but no history.
fn evictOldest(handle: anytype) Error!bool {
    const current = try handle.scrollbackBytes();
    if (current == 0) return false;
    try handle.setScrollbackBytes(current / 2);
    return true;
}

const testing = std.testing;

/// A fake terminal exercises the policy's ordering and error paths without
/// the engine. `usage` and `scrollback` change as the policy compresses and
/// evicts.
const Fake = struct {
    usage: Usage,
    scrollback: usize,
    compress_result: Result = .complete,
    fail_measure: bool = false,
    compress_calls: usize = 0,
    evict_calls: usize = 0,

    fn memoryUsage(self: *Fake) Error!Usage {
        if (self.fail_measure) return error.TerminalFailed;
        return self.usage;
    }

    fn compress(self: *Fake, _: Mode) Error!Result {
        self.compress_calls += 1;
        if (self.compress_result == .complete) {
            self.usage.primary_resident_bytes /= 2;
            self.usage.primary_compressed_pages += 1;
        }
        return self.compress_result;
    }

    fn scrollbackBytes(self: *Fake) Error!usize {
        return self.scrollback;
    }

    fn setScrollbackBytes(self: *Fake, bytes: usize) Error!void {
        self.evict_calls += 1;
        self.scrollback = bytes;
        // Model a live screen that history eviction can never remove.
        if (bytes == 0) self.usage.primary_resident_bytes = @min(self.usage.primary_resident_bytes, 20);
    }
};

test "policy compresses before it evicts and leaves the live screen alone" {
    var hidden: Fake = .{ .usage = .{ .primary_resident_bytes = 100 }, .scrollback = 1024 };
    var visible: Fake = .{ .usage = .{ .primary_resident_bytes = 100 }, .scrollback = 2048 };
    const panes = [_]Pane(*Fake){
        .{ .handle = &hidden, .hidden = true, .last_active = 1 },
        .{ .handle = &visible, .hidden = false, .last_active = 2 },
    };
    var policy = Policy(*Fake).init(&panes, 120);

    const outcome = try policy.enforce();
    try testing.expect(outcome.within_budget);
    try testing.expectEqual(@as(usize, 0), outcome.evicted);
    try testing.expectEqual(@as(usize, 2), hidden.compress_calls + visible.compress_calls);
    try testing.expectEqual(@as(usize, 0), hidden.evict_calls);
    try testing.expectEqual(@as(usize, 0), visible.evict_calls);
}

test "policy refuses to evict the live screen when compression cannot fit" {
    var pane: Fake = .{ .usage = .{ .primary_resident_bytes = 100 }, .scrollback = 1024 };
    const panes = [_]Pane(*Fake){.{ .handle = &pane }};
    var policy = Policy(*Fake).init(&panes, 10);

    const outcome = try policy.enforce();
    try testing.expect(!outcome.within_budget);
    try testing.expect(outcome.evicted > 0);
    try testing.expectEqual(@as(usize, 0), pane.scrollback);
    // The fake keeps its resident live screen after history is gone.
    try testing.expect(pane.usage.primary_resident_bytes != 0);
}

test "policy reports pending work without evicting" {
    var pane: Fake = .{ .usage = .{ .primary_resident_bytes = 100 }, .scrollback = 1024, .compress_result = .pending };
    const panes = [_]Pane(*Fake){.{ .handle = &pane, .hidden = true }};
    var policy = Policy(*Fake).init(&panes, 1);

    const outcome = try policy.enforce();
    try testing.expect(outcome.needs_more);
    try testing.expectEqual(Policy(*Fake).Phase.compress_hidden, outcome.phase);
    try testing.expectEqual(@as(usize, 0), pane.evict_calls);
}

test "policy propagates terminal errors" {
    var pane: Fake = .{ .usage = .{}, .scrollback = 0, .fail_measure = true };
    const panes = [_]Pane(*Fake){.{ .handle = &pane }};
    var policy = Policy(*Fake).init(&panes, 0);
    try testing.expectError(error.TerminalFailed, policy.enforce());
}

test "policy treats unsupported compression as complete then evicts oldest" {
    var newest: Fake = .{ .usage = .{ .primary_resident_bytes = 10 }, .scrollback = 1024, .compress_result = .unsupported };
    var oldest: Fake = .{ .usage = .{ .primary_resident_bytes = 100 }, .scrollback = 1024, .compress_result = .unsupported };
    const panes = [_]Pane(*Fake){
        .{ .handle = &newest, .last_active = 9 },
        .{ .handle = &oldest, .last_active = 1 },
    };
    var policy = Policy(*Fake).init(&panes, 100);

    const outcome = try policy.enforce();
    try testing.expect(outcome.within_budget);
    try testing.expect(oldest.evict_calls > 0);
    try testing.expectEqual(@as(usize, 0), newest.evict_calls);
}
