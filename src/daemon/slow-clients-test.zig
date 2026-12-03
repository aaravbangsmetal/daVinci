const std = @import("std");
const protocol = @import("protocol");
const slow = @import("slow-clients.zig");

const testing = std.testing;

const small: slow.Config = .{
    .per_subscription_bytes = 1024,
    .per_client_bytes = 2048,
    .backoff_initial_ms = 250,
    .backoff_max_ms = 2000,
};

fn overflowOf(result: slow.Append) slow.Overflow {
    return switch (result) {
        .overflow => |value| value,
        else => @panic("expected overflow"),
    };
}

test "queued chunks keep their sequence and release their bytes on pop" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    try table.add(1);

    try testing.expectEqual(slow.Append{ .queued = 4 }, try table.append(testing.allocator, 1, 7, "abcd", 100));
    try testing.expectEqual(@as(usize, 4), table.pendingBytes(1));
    const chunk = table.peek(1).?;
    try testing.expectEqual(@as(u64, 7), chunk.sequence);
    try testing.expectEqualStrings("abcd", chunk.bytes);

    table.pop(testing.allocator, 1);
    try testing.expectEqual(@as(usize, 0), table.pendingBytes(1));
    try testing.expect(table.peek(1) == null);
}

test "overflow drops only that subscription and other panes keep their budget" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    try table.add(1);
    try table.add(3);

    var block: [1024]u8 = @splat('a');
    try testing.expectEqual(slow.Append{ .queued = 1024 }, try table.append(testing.allocator, 1, 1, &block, 1_000));
    try testing.expectEqual(@as(usize, 1024), table.pendingBytes(1));

    const overflow = overflowOf(try table.append(testing.allocator, 1, 2, "x", 1_000));
    try testing.expectEqual(@as(u64, 1), overflow.stream_id);
    try testing.expectEqual(slow.resync_reason_output_overflow, overflow.reason);
    try testing.expectEqual(@as(usize, 1024), overflow.dropped_bytes);
    try testing.expectEqual(@as(u64, 250), overflow.backoff_ms);
    try testing.expectEqual(@as(u64, 1_250), overflow.retry_at_ms);
    try testing.expectEqual(@as(usize, 0), table.pendingBytes(1));

    // The other pane keeps every byte it queued.
    try testing.expectEqual(slow.Append{ .queued = 1024 }, try table.append(testing.allocator, 3, 1, &block, 1_000));
    try testing.expectEqual(@as(usize, 1024), table.pendingBytes(3));

    // Once resynchronizing, live output is discarded immediately and costs
    // nothing while the owner keeps draining the PTY.
    try testing.expectEqual(slow.Append.dropped, try table.append(testing.allocator, 1, 3, &block, 1_001));
    try testing.expectEqual(@as(usize, 0), table.pendingBytes(1));
}

test "the client aggregate drops only the overflowing subscription" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    try table.add(1);
    try table.add(3);
    try table.add(5);

    var block: [1024]u8 = @splat('a');
    try testing.expectEqual(slow.Append{ .queued = 1024 }, try table.append(testing.allocator, 1, 1, &block, 0));
    try testing.expectEqual(slow.Append{ .queued = 1024 }, try table.append(testing.allocator, 3, 1, &block, 0));

    // The client total would pass 2048, so the newcomer overflows instead of
    // stealing from the two panes already queued.
    const overflow = overflowOf(try table.append(testing.allocator, 5, 1, &block, 0));
    try testing.expectEqual(@as(u64, 5), overflow.stream_id);
    try testing.expectEqual(@as(usize, 0), table.pendingBytes(5));
    try testing.expectEqual(@as(usize, 1024), table.pendingBytes(1));
    try testing.expectEqual(@as(usize, 1024), table.pendingBytes(3));

    table.remove(testing.allocator, 1);
    _ = table.takeDue(250);
    try table.reattach(5, 7);
    try testing.expectEqual(slow.Append{ .queued = 1024 }, try table.append(testing.allocator, 7, 2, &block, 0));
}

test "zero-byte events are bounded by the record limit" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    try table.add(1);

    var sequence: u64 = 1;
    while (sequence <= slow.max_records) : (sequence += 1) {
        try testing.expectEqual(slow.Append{ .queued = 0 }, try table.append(testing.allocator, 1, sequence, "", 0));
    }
    const overflow = overflowOf(try table.append(testing.allocator, 1, sequence, "", 0));
    try testing.expectEqual(@as(u64, 1), overflow.stream_id);
    try testing.expectEqual(@as(usize, 0), overflow.dropped_bytes);
}

test "backoff doubles from 250 ms to 2 s and resets after a healthy drain" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    try table.add(1);

    const expected = [_]u64{ 250, 500, 1000, 2000, 2000 };
    var id: u64 = 1;
    var sequence: u64 = 1;
    var now: u64 = 1_000;
    var block: [1024]u8 = @splat('a');

    for (expected) |backoff| {
        try testing.expectEqual(slow.Append{ .queued = 1024 }, try table.append(testing.allocator, id, sequence, &block, now));
        sequence += 1;
        const overflow = overflowOf(try table.append(testing.allocator, id, sequence, "x", now));
        sequence += 1;
        try testing.expectEqual(backoff, overflow.backoff_ms);
        try testing.expectEqual(now + backoff, overflow.retry_at_ms);

        try testing.expect(table.takeDue(overflow.retry_at_ms - 1) == null);
        const due = table.takeDue(overflow.retry_at_ms).?;
        try testing.expectEqual(id, due.stream_id);
        try testing.expectEqual(backoff, due.backoff_ms);
        try testing.expect(table.takeDue(overflow.retry_at_ms) == null);

        const next_id = id + 2;
        try table.reattach(id, next_id);
        id = next_id;
        now = overflow.retry_at_ms;
    }

    table.resetBackoff(id);
    try testing.expectEqual(slow.Append{ .queued = 1024 }, try table.append(testing.allocator, id, sequence, &block, now));
    const reset = overflowOf(try table.append(testing.allocator, id, sequence + 1, "x", now));
    try testing.expectEqual(@as(u64, 250), reset.backoff_ms);
}

test "a due stream waits for its deadline and reattaches to the new snapshot id" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    try table.add(1);

    var block: [1024]u8 = @splat('a');
    _ = try table.append(testing.allocator, 1, 1, &block, 100);
    _ = overflowOf(try table.append(testing.allocator, 1, 2, "x", 100));

    try testing.expect(table.takeDue(349) == null);
    const due = table.takeDue(350).?;
    try testing.expectEqual(@as(u64, 1), due.stream_id);
    // Taking it once marks the snapshot in progress.
    try testing.expect(table.takeDue(350) == null);

    // Live output stays discarded until the new snapshot boundary is ready.
    try testing.expectEqual(slow.Append.dropped, try table.append(testing.allocator, 1, 3, "y", 350));

    try table.reattach(1, 3);
    try testing.expect(table.get(1) == null);
    try testing.expectEqual(@as(usize, 0), table.pendingBytes(3));
    try testing.expectEqual(slow.Append{ .queued = 3 }, try table.append(testing.allocator, 3, 4, "new", 350));
}

test "reattach rejects unknown or duplicate ids and wrong state" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    try table.add(1);
    try table.add(2);

    try testing.expectError(error.InvalidStream, table.reattach(9, 11));
    try testing.expectError(error.NotResyncing, table.reattach(1, 3));

    var block: [1024]u8 = @splat('a');
    _ = try table.append(testing.allocator, 1, 1, &block, 0);
    _ = overflowOf(try table.append(testing.allocator, 1, 2, "x", 0));
    _ = table.takeDue(250);
    try testing.expectError(error.DuplicateStream, table.reattach(1, 2));
}

test "an allocation failure leaves the queue and counters unchanged" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 2 });
    var table = slow.Table.init(small);
    defer table.deinit(failing.allocator());
    try table.add(1);

    try testing.expectEqual(slow.Append{ .queued = 4 }, try table.append(failing.allocator(), 1, 1, "abcd", 0));
    try testing.expectEqual(@as(usize, 4), table.pendingBytes(1));
    try testing.expectError(error.OutOfMemory, table.append(failing.allocator(), 1, 2, "efgh", 0));
    try testing.expectEqual(@as(usize, 4), table.pendingBytes(1));
    try testing.expectEqual(@as(usize, 4), table.peek(1).?.bytes.len);

    table.remove(failing.allocator(), 1);
    try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
}

test "every allocation site cleans up" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: std.mem.Allocator) !void {
            var table = slow.Table.init(small);
            defer table.deinit(gpa);
            try table.add(1);
            try table.add(3);
            _ = try table.append(gpa, 1, 1, "first", 0);
            _ = try table.append(gpa, 3, 1, "third", 0);
            table.pop(gpa, 1);
            table.remove(gpa, 3);
        }
    }.run, .{});
}

test "a removed or full table does not leak or reuse ids" {
    var table = slow.Table.init(small);
    defer table.deinit(testing.allocator);
    for (0..slow.max_streams) |index| try table.add(@intCast(index + 1));
    try testing.expectError(error.StreamLimit, table.add(slow.max_streams + 1));
    try testing.expectError(error.DuplicateStream, table.add(1));
    try testing.expectEqual(slow.max_streams, table.count);

    table.remove(testing.allocator, 1);
    try testing.expectEqual(slow.max_streams - 1, table.count);
    try table.add(1000);
    try testing.expect(table.get(1000) != null);
}

test "RESYNC encodes the overflow reason" {
    var buffer: [4]u8 = undefined;
    const payload = try slow.encodeResync(&buffer, slow.resync_reason_output_overflow);
    try testing.expectEqual(@as(usize, 4), payload.len);
    const decoded = try protocol.binary.decode(.resync, payload);
    try testing.expectEqual(slow.resync_reason_output_overflow, decoded.resync);
}
