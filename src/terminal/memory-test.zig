const std = @import("std");
const terminal = @import("root.zig");

const testing = std.testing;
const Memory = terminal.Memory;
const AuthorityPolicy = Memory.Policy(*terminal.Authority);

const size: terminal.Size = .{ .grid = .{ .columns = 120, .rows = 24 } };

const scrollback_bytes = 10 * 1024 * 1024;
const total_bytes = 512 * 1024 * 1024;

const limits: terminal.Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = scrollback_bytes,
    .image_bytes = 64 * 1024 * 1024,
};

fn discardReply(_: *anyopaque, _: []const u8) void {}
fn discardEffect(_: *anyopaque, _: terminal.Effect) void {}

fn newTerminal(allocator: std.mem.Allocator) !*terminal.Authority {
    return terminal.Authority.init(allocator, size, limits, .{
        .context = undefined,
        .reply = discardReply,
        .effect = discardEffect,
    });
}

/// Write synthetic rows until the pane has accepted `target` bytes of input.
/// The engine caps retained history at its configured page boundary.
fn fill(authority: *terminal.Authority, target_bytes: usize, seed: usize) !void {
    var buffer: [16 * 1024]u8 = undefined;
    var line = seed;
    var written: usize = 0;
    while (written < target_bytes) {
        var used: usize = 0;
        while (used < buffer.len - 128) {
            const row = try std.fmt.bufPrint(
                buffer[used..],
                "\x1b[3{}m[{d}] synthetic history line {d}\x1b[0m\r\n",
                .{ line % 8, line, seed },
            );
            used += row.len;
            written += row.len;
            line += 1;
        }
        try authority.write(buffer[0..used]);
    }
}

fn drainPolicy(policy: *AuthorityPolicy) !AuthorityPolicy.Outcome {
    var attempts: usize = 0;
    while (true) {
        const outcome = try policy.enforce();
        if (!outcome.needs_more) return outcome;
        attempts += 1;
        if (attempts > 100_000) return error.PolicyDidNotConverge;
    }
}

test "full compression reclaims idle scrollback" {
    const authority = try newTerminal(testing.allocator);
    defer authority.deinit();
    try fill(authority, scrollback_bytes + 1024 * 1024, 1);

    const before = try authority.memoryUsage();
    try testing.expect(before.primary_resident_bytes > 0);
    try testing.expectEqual(@as(u64, 0), before.primary_compressed_pages);

    try testing.expectEqual(terminal.CompressionResult.complete, try authority.compress(.full));

    const after = try authority.memoryUsage();
    try testing.expect(after.compression_supported);
    try testing.expect(after.primary_compressed_pages > 0);
    try testing.expect(after.primary_resident_bytes < before.primary_resident_bytes);
}

test "hidden panes compress before visible history is touched" {
    const hidden = try newTerminal(testing.allocator);
    defer hidden.deinit();
    const visible = try newTerminal(testing.allocator);
    defer visible.deinit();
    try fill(hidden, scrollback_bytes + 1024 * 1024, 1);
    try fill(visible, scrollback_bytes + 1024 * 1024, 2);

    const hidden_before = try hidden.memoryUsage();
    const visible_before = try visible.memoryUsage();
    const panes = [_]Memory.Pane(*terminal.Authority){
        .{ .handle = hidden, .hidden = true, .last_active = 1 },
        .{ .handle = visible, .hidden = false, .last_active = 2 },
    };
    // One byte below the starting total: reclaiming any hidden page is
    // enough, so the visible pane must not be compressed or evicted.
    const budget = hidden_before.budgetBytes() + visible_before.budgetBytes() - 1;
    var policy = AuthorityPolicy.init(&panes, budget);
    const outcome = try drainPolicy(&policy);

    try testing.expect(outcome.within_budget);
    try testing.expectEqual(@as(usize, 0), outcome.evicted);
    const hidden_after = try hidden.memoryUsage();
    const visible_after = try visible.memoryUsage();
    try testing.expect(hidden_after.primary_compressed_pages > 0);
    try testing.expectEqual(@as(u64, 0), visible_after.primary_compressed_pages);
    try testing.expectEqual(visible_before.primary_resident_bytes, visible_after.primary_resident_bytes);
}

test "eviction drops oldest history but keeps the oldest live screen" {
    const oldest = try newTerminal(testing.allocator);
    defer oldest.deinit();
    const newest = try newTerminal(testing.allocator);
    defer newest.deinit();
    try fill(oldest, scrollback_bytes + 1024 * 1024, 7);
    const history_rows = try oldest.scrollbackRows();
    try oldest.write("\x1b[0mLIVE-SCREEN-MARKER\r\n");
    try newest.write("newest live screen\r\n");

    const panes = [_]Memory.Pane(*terminal.Authority){
        .{ .handle = oldest, .hidden = false, .last_active = 1 },
        .{ .handle = newest, .hidden = false, .last_active = 2 },
    };
    // Compressed history from both panes cannot fit; history must go, but the
    // two live screens alone are inside the budget and stay untouched.
    var policy = AuthorityPolicy.init(&panes, 900 * 1024);
    const outcome = try drainPolicy(&policy);

    try testing.expect(outcome.within_budget);
    try testing.expect(outcome.evicted > 0);
    try testing.expect(try oldest.scrollbackRows() < history_rows);
    try testing.expectEqual(@as(usize, scrollback_bytes), try newest.scrollbackBytes());

    const top = try oldest.scrollbackRows();
    const text = try oldest.formatText(testing.allocator, .{
        .format = .plain,
        .max_bytes = 64 * 1024,
        .range = .{
            .start = .{ .column = 0, .row = @intCast(top) },
            .end = .{ .column = size.grid.columns - 1, .row = @intCast(top + size.grid.rows - 1) },
        },
    });
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "LIVE-SCREEN-MARKER") != null);
}

test "one hundred full panes stay inside the global budget" {
    var handles: [100]*terminal.Authority = undefined;
    var initialized: usize = 0;
    defer for (handles[0..initialized]) |handle| handle.deinit();

    var panes: [100]Memory.Pane(*terminal.Authority) = undefined;
    for (&handles, &panes, 0..) |*handle, *pane, index| {
        handle.* = try newTerminal(testing.allocator);
        initialized += 1;
        try fill(handle.*, scrollback_bytes + 1024 * 1024, index + 1);
        pane.* = .{ .handle = handle.*, .hidden = index % 2 == 0, .last_active = index };
    }

    var policy = AuthorityPolicy.init(&panes, total_bytes);
    const outcome = try drainPolicy(&policy);

    try testing.expect(outcome.within_budget);
    try testing.expect(outcome.bytes_after <= total_bytes);
    for (handles) |handle| {
        // Every live screen is still present and readable after the budget.
        try testing.expect((try handle.memoryUsage()).primary_resident_bytes > 0);
        _ = try handle.cursor();
    }
}
