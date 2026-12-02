//! Bounded outstanding-request bookkeeping for one connection.
//!
//! The daemon records each request ID before dispatch, rejects duplicates,
//! expires asynchronous waits and forgets everything when the peer leaves.
//! Responses may complete out of request order.

const std = @import("std");

/// The advertised request depth ceiling. Requests beyond it fail with
/// `limit_exceeded` rather than growing connection memory.
pub const max_outstanding = 64;

pub const Error = error{ DuplicateRequest, RequestLimit };

pub const Entry = struct {
    request_id: u64,
    /// Absolute monotonic milliseconds, or null for no deadline.
    deadline_ms: ?u64 = null,
    /// Set by the owner; the table never inspects it.
    tag: u32 = 0,
};

pub const Table = struct {
    entries: [max_outstanding]?Entry = @splat(null),
    count: usize = 0,

    pub fn add(self: *Table, entry: Entry) Error!void {
        var free: ?usize = null;
        for (&self.entries, 0..) |*slot, index| {
            if (slot.*) |existing| {
                if (existing.request_id == entry.request_id) return error.DuplicateRequest;
            } else if (free == null) {
                free = index;
            }
        }
        const index = free orelse return error.RequestLimit;
        self.entries[index] = entry;
        self.count += 1;
    }

    /// Removes and returns the entry for an ID. A reply may arrive in any
    /// order, so removal is by ID, not insertion order.
    pub fn remove(self: *Table, request_id: u64) ?Entry {
        for (&self.entries) |*slot| {
            if (slot.*) |entry| {
                if (entry.request_id != request_id) continue;
                slot.* = null;
                self.count -= 1;
                return entry;
            }
        }
        return null;
    }

    pub fn get(self: *const Table, request_id: u64) ?Entry {
        for (self.entries) |slot| {
            if (slot) |entry| if (entry.request_id == request_id) return entry;
        }
        return null;
    }

    /// Drops entries whose deadline is at or before `now_ms` and returns how
    /// many expired. Deadline-free entries stay.
    pub fn expire(self: *Table, now_ms: u64) usize {
        var expired: usize = 0;
        for (&self.entries) |*slot| {
            if (slot.*) |entry| {
                const deadline = entry.deadline_ms orelse continue;
                if (now_ms < deadline) continue;
                slot.* = null;
                self.count -= 1;
                expired += 1;
            }
        }
        return expired;
    }

    /// The earliest deadline in the table, if any.
    pub fn nextDeadline(self: *const Table) ?u64 {
        var earliest: ?u64 = null;
        for (self.entries) |slot| {
            if (slot) |entry| {
                const deadline = entry.deadline_ms orelse continue;
                earliest = if (earliest) |current| @min(current, deadline) else deadline;
            }
        }
        return earliest;
    }

    pub fn clear(self: *Table) void {
        self.* = .{};
    }
};

const testing = std.testing;

test "ids are unique while outstanding and reusable after completion" {
    var table: Table = .{};
    try table.add(.{ .request_id = 0 });
    try table.add(.{ .request_id = 7 });
    try testing.expectError(error.DuplicateRequest, table.add(.{ .request_id = 0 }));
    try testing.expectEqual(@as(usize, 2), table.count);

    const removed = table.remove(0).?;
    try testing.expectEqual(@as(u64, 0), removed.request_id);
    try table.add(.{ .request_id = 0 });
    try testing.expectEqual(@as(usize, 2), table.count);
    try testing.expect(table.remove(99) == null);
    try testing.expect(table.get(7) != null);
}

test "the table is bounded and refuses more outstanding requests" {
    var table: Table = .{};
    for (0..max_outstanding) |index| try table.add(.{ .request_id = @intCast(index) });
    try testing.expectError(error.RequestLimit, table.add(.{ .request_id = 999 }));
    try testing.expectEqual(max_outstanding, table.count);
    _ = table.remove(0);
    try table.add(.{ .request_id = 999 });
}

test "deadlines expire without touching deadline-free requests" {
    var table: Table = .{};
    try table.add(.{ .request_id = 1, .deadline_ms = 100 });
    try table.add(.{ .request_id = 2, .deadline_ms = 250 });
    try table.add(.{ .request_id = 3 });
    try testing.expectEqual(@as(?u64, 100), table.nextDeadline());

    try testing.expectEqual(@as(usize, 0), table.expire(99));
    try testing.expectEqual(@as(usize, 1), table.expire(100));
    try testing.expectEqual(@as(?u64, 250), table.nextDeadline());
    try testing.expectEqual(@as(usize, 1), table.expire(1_000));
    try testing.expectEqual(@as(usize, 1), table.count);
    try testing.expect(table.get(3) != null);
}

test "clear removes every outstanding id" {
    var table: Table = .{};
    for (0..8) |index| try table.add(.{ .request_id = @intCast(index) });
    table.clear();
    try testing.expectEqual(@as(usize, 0), table.count);
    try testing.expect(table.get(0) == null);
    try table.add(.{ .request_id = 0 });
}
