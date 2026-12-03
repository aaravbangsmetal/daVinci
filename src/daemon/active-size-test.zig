const std = @import("std");
const active_size = @import("active-size.zig");

const Policy = active_size.Policy;
const Size = active_size.Size;
const Activation = active_size.Activation;
const ViewId = active_size.ViewId;

const window_a: ViewId = .{ .connection = 1, .stream = 1 };
// Same stream ID on another connection must not collide with window_a.
const window_b: ViewId = .{ .connection = 2, .stream = 1 };

fn expectSize(expected: Size, actual: Size) !void {
    try std.testing.expectEqual(expected.cols, actual.cols);
    try std.testing.expectEqual(expected.rows, actual.rows);
}

test "attach claims the size immediately and becomes the active view" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    const applied = policy.attach(window_a, .{ .cols = 120, .rows = 40 }, 0);

    try expectSize(.{ .cols = 120, .rows = 40 }, applied);
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.current());
    try std.testing.expectEqual(@as(?ViewId, window_a), policy.activeView());
    try std.testing.expectEqual(@as(?u64, null), policy.nextDeadline());
}

test "focus alone never changes the active view or the size" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 100, .rows = 30 }, 0);

    policy.focus(window_b);
    try std.testing.expectEqual(@as(?ViewId, window_a), policy.activeView());
    try expectSize(.{ .cols = 100, .rows = 30 }, policy.current());

    policy.resize(window_b, .{ .cols = 140, .rows = 50 }, 1);
    try expectSize(.{ .cols = 100, .rows = 30 }, policy.current());
    try std.testing.expectEqual(@as(?u64, null), policy.nextDeadline());
}

test "key, click and paste all claim size ownership" {
    for ([_]Activation{ .key, .click, .paste }) |activation| {
        var policy = Policy.init(.{ .cols = 80, .rows = 24 });
        _ = policy.attach(window_a, .{ .cols = 80, .rows = 24 }, 0);

        policy.input(window_b, activation, .{ .cols = 120, .rows = 40 }, 1);
        try std.testing.expectEqual(@as(?ViewId, window_b), policy.activeView());
        try expectSize(.{ .cols = 120, .rows = 40 }, policy.flush(16).?);
    }
}

test "the last view to send input sets the size" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 100, .rows = 30 }, 0);

    policy.input(window_b, .key, .{ .cols = 120, .rows = 40 }, 1);
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.flush(16).?);
    try std.testing.expectEqual(@as(?ViewId, window_b), policy.activeView());

    policy.input(window_a, .click, .{ .cols = 100, .rows = 30 }, 20);
    try std.testing.expectEqual(@as(?u64, 32), policy.nextDeadline().?);
    try std.testing.expectEqual(@as(?Size, null), policy.flush(31));
    try expectSize(.{ .cols = 100, .rows = 30 }, policy.flush(32).?);
    try std.testing.expectEqual(@as(?ViewId, window_a), policy.activeView());
}

test "a resize from an inactive view is ignored" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 100, .rows = 30 }, 0);
    policy.input(window_b, .click, .{ .cols = 120, .rows = 40 }, 1);

    policy.resize(window_a, .{ .cols = 160, .rows = 60 }, 2);
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.flush(17).?);
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.current());

    policy.resize(window_b, .{ .cols = 130, .rows = 40 }, 18);
    try expectSize(.{ .cols = 130, .rows = 40 }, policy.flush(33).?);
    try std.testing.expectEqual(@as(?ViewId, window_b), policy.activeView());
}

test "live resizes coalesce to one per 16 ms and the last one applies" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 80, .rows = 24 }, 0);

    policy.resize(window_a, .{ .cols = 81, .rows = 24 }, 1);
    policy.resize(window_a, .{ .cols = 82, .rows = 24 }, 2);
    policy.resize(window_a, .{ .cols = 83, .rows = 24 }, 3);

    try std.testing.expectEqual(@as(?u64, 16), policy.nextDeadline().?);
    try std.testing.expectEqual(@as(?Size, null), policy.flush(15));
    try expectSize(.{ .cols = 83, .rows = 24 }, policy.flush(16).?);
    try std.testing.expectEqual(@as(?u64, null), policy.nextDeadline());
}

test "a continuous resize stream is rate limited and still ends on the last size" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 80, .rows = 24 }, 0);

    var last_applied: u64 = 0;
    var applied_count: usize = 0;
    var now: u64 = 1;
    while (now <= 100) : (now += 1) {
        const cols: u16 = @intCast(80 + (now % 100));
        policy.resize(window_a, .{ .cols = cols, .rows = 24 }, now);
        if (policy.flush(now)) |_| {
            try std.testing.expect(now - last_applied >= active_size.coalesce_ms);
            last_applied = now;
            applied_count += 1;
        }
    }

    while (policy.nextDeadline()) |deadline| {
        try std.testing.expect(deadline >= last_applied);
        last_applied = deadline;
        _ = policy.flush(deadline);
        applied_count += 1;
    }

    try std.testing.expect(applied_count > 1);
    const final_cols: u16 = @intCast(80 + (100 % 100));
    try expectSize(.{ .cols = final_cols, .rows = 24 }, policy.current());
}

test "the final resize is applied even when no later event arrives" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 80, .rows = 24 }, 0);

    policy.resize(window_a, .{ .cols = 81, .rows = 24 }, 1);
    policy.resize(window_a, .{ .cols = 90, .rows = 30 }, 2);
    policy.resize(window_a, .{ .cols = 120, .rows = 40 }, 3);

    try std.testing.expectEqual(@as(?u64, 16), policy.nextDeadline().?);
    try std.testing.expectEqual(@as(?Size, null), policy.flush(15));
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.flush(16).?);
    try std.testing.expectEqual(@as(?u64, null), policy.nextDeadline());
}

test "a resize back to the committed size cancels the pending change" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 80, .rows = 24 }, 0);

    policy.resize(window_a, .{ .cols = 90, .rows = 30 }, 1);
    try std.testing.expectEqual(@as(?u64, 16), policy.nextDeadline().?);

    policy.resize(window_a, .{ .cols = 80, .rows = 24 }, 2);
    try std.testing.expectEqual(@as(?u64, null), policy.nextDeadline());
    try std.testing.expectEqual(@as(?Size, null), policy.flush(100));
    try expectSize(.{ .cols = 80, .rows = 24 }, policy.current());
}

test "detaching the active view keeps the size until another view sends input" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 100, .rows = 30 }, 0);
    policy.resize(window_a, .{ .cols = 110, .rows = 30 }, 1);

    policy.detach(window_a);
    try std.testing.expectEqual(@as(?ViewId, null), policy.activeView());
    try std.testing.expectEqual(@as(?u64, null), policy.nextDeadline());
    try expectSize(.{ .cols = 100, .rows = 30 }, policy.current());

    policy.resize(window_b, .{ .cols = 120, .rows = 40 }, 2);
    try expectSize(.{ .cols = 100, .rows = 30 }, policy.current());

    policy.input(window_b, .key, .{ .cols = 120, .rows = 40 }, 3);
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.flush(16).?);
}

test "two windows of different sizes never oscillate and the last resize wins" {
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 100, .rows = 30 }, 0);
    _ = policy.attach(window_b, .{ .cols = 120, .rows = 40 }, 1);
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.current());

    var last_applied: u64 = 1;
    var now: u64 = 2;
    while (now <= 400) : (now += 1) {
        // The inactive window keeps changing size; none of these may reach
        // the PTY.
        policy.resize(window_a, if (now % 2 == 0)
            Size{ .cols = 100, .rows = 30 }
        else
            Size{ .cols = 140, .rows = 30 }, now);

        if (now % 5 == 0) {
            const cols: u16 = @intCast(120 + (now % 10));
            policy.resize(window_b, .{ .cols = cols, .rows = 40 }, now);
        }

        if (policy.flush(now)) |applied| {
            try std.testing.expect(now - last_applied >= active_size.coalesce_ms);
            last_applied = now;
            try std.testing.expect(applied.cols != 100 and applied.cols != 140);
        }
    }

    while (policy.nextDeadline()) |deadline| {
        const applied = policy.flush(deadline).?;
        try std.testing.expect(applied.cols != 100 and applied.cols != 140);
    }

    try std.testing.expectEqual(@as(?ViewId, window_b), policy.activeView());
    try expectSize(.{ .cols = 120, .rows = 40 }, policy.current());
}

test "deadline arithmetic saturates instead of wrapping" {
    const ceiling = std.math.maxInt(u64);
    var policy = Policy.init(.{ .cols = 80, .rows = 24 });
    _ = policy.attach(window_a, .{ .cols = 80, .rows = 24 }, ceiling);

    policy.resize(window_a, .{ .cols = 90, .rows = 30 }, ceiling);
    try std.testing.expectEqual(@as(?u64, ceiling), policy.nextDeadline().?);
    try expectSize(.{ .cols = 90, .rows = 30 }, policy.flush(ceiling).?);
}
