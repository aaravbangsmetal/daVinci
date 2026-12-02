const std = @import("std");

/// Owned by the model loop. The caller supplies monotonic milliseconds and
/// hands at most one immutable snapshot to the disk worker at a time.
pub const Debounce = struct {
    pub const interval_ms = 500;

    deadline: ?u64 = null,
    saving: bool = false,

    pub fn changed(self: *Debounce, now_ms: u64) void {
        self.deadline = now_ms +| interval_ms;
    }

    pub fn dueAt(self: Debounce) ?u64 {
        return if (self.saving) null else self.deadline;
    }

    /// Call before capture. Report a failed capture or enqueue via finish.
    pub fn begin(self: *Debounce, now_ms: u64) bool {
        const deadline = self.dueAt() orelse return false;
        if (now_ms < deadline) return false;
        self.deadline = null;
        self.saving = true;
        return true;
    }

    pub fn finish(self: *Debounce, now_ms: u64, success: bool) void {
        std.debug.assert(self.saving);
        self.saving = false;
        if (!success) self.changed(now_ms);
    }
};

test "changes slide the deadline and coalesce while a save is outstanding" {
    const testing = std.testing;
    var timer: Debounce = .{};
    try testing.expect(!timer.begin(0));
    timer.changed(10);
    try testing.expect(!timer.begin(509));
    timer.changed(100);
    try testing.expect(!timer.begin(599));
    try testing.expect(timer.begin(600));
    timer.changed(660);
    timer.changed(720);
    try testing.expectEqual(null, timer.dueAt());
    try testing.expect(!timer.begin(1300));
    timer.finish(1300, true);
    try testing.expect(timer.begin(1300));
    timer.finish(1400, true);
    try testing.expectEqual(null, timer.dueAt());
}

test "failed capture or write retains dirtiness and schedules a retry" {
    const testing = std.testing;
    var timer: Debounce = .{};
    timer.changed(0);
    try testing.expect(timer.begin(500));
    timer.changed(510);
    timer.finish(700, false);
    try testing.expectEqual(@as(?u64, 1200), timer.dueAt());
    try testing.expect(!timer.begin(1199));
    try testing.expect(timer.begin(1200));
}
