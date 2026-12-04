//! Per-connection subscription IDs and output credit (docs/protocol.md,
//! "Flow control"). Nothing here reads a pane; owners feed it sequences and
//! live output byte counts, then send only within the granted window.

const std = @import("std");
const protocol = @import("protocol");
const limits = protocol.limits;
const link_window = @import("link-window.zig");
const Allocator = std.mem.Allocator;

pub const min_window: u32 = 64 * 1024;
pub const max_window: u32 = 4 * 1024 * 1024;
pub const default_window: u32 = max_window;

/// Active subscriptions on one connection. Every attach consumes an ID even
/// when it targets the same pane.
pub const max_streams = limits.panes_max;

/// Pending acknowledgment records per stream. The window already bounds
/// output bytes; this bounds zero-byte events until the owner resynchronizes.
pub const max_records = 512;

pub const Error = error{
    InvalidWindow,
    StreamLimit,
    LegacyStream,
    InvalidStream,
    WindowExceeded,
    BookkeepingLimit,
    CounterOverflow,
    Regression,
    UnsentSequence,
    InconsistentBytes,
};

pub const AckResult = enum { advanced, duplicate, ignored };

const Record = struct {
    sequence: u64,
    cumulative_bytes: u64,
    sent_at_ms: u64 = 0,
};

pub const Stream = struct {
    id: u64,
    opted_in: bool,
    window: u32,
    sent_sequence: u64,
    acked_sequence: u64,
    sent_bytes: u64 = 0,
    acked_bytes: u64 = 0,
    records: std.ArrayList(Record) = .empty,
    ended: bool = false,
    adaptive: link_window.Adaptive,

    pub fn init(id: u64, opted_in: bool, window: u32, snapshot_sequence: u64) Error!Stream {
        if (opted_in and (window < min_window or window > max_window)) return error.InvalidWindow;
        return .{
            .id = id,
            .opted_in = opted_in,
            .window = if (opted_in) window else 0,
            .sent_sequence = snapshot_sequence,
            .acked_sequence = snapshot_sequence,
            .adaptive = .init(if (opted_in) window else 0),
        };
    }

    pub fn deinit(self: *Stream, gpa: Allocator) void {
        self.records.deinit(gpa);
        self.* = undefined;
    }

    pub fn outstandingBytes(self: *const Stream) u64 {
        return self.sent_bytes - self.acked_bytes;
    }

    /// Whether one live event fits in the credit and bookkeeping the owner
    /// may still use. The owner checks this before queueing so a full window
    /// pauses output instead of sending past it.
    pub fn canSend(self: *const Stream, output_bytes: u64) bool {
        if (!self.opted_in) return true;
        if (self.records.items.len >= max_records) return false;
        const effective: u64 = self.adaptive.effective();
        const outstanding = self.outstandingBytes();
        const available = if (effective > outstanding) effective - outstanding else 0;
        return output_bytes <= available;
    }

    /// Records one sequenced event. Only live OUTPUT payload bytes consume
    /// credit; other events pass `output_bytes = 0`.
    pub fn recordSend(self: *Stream, gpa: Allocator, sequence: u64, output_bytes: u64) (Error || Allocator.Error)!void {
        return self.recordSendAt(gpa, sequence, output_bytes, 0);
    }

    /// Time-stamped form used by the daemon loop. The timestamp lets a later
    /// acknowledgment sample the round trip and adapt the window.
    pub fn recordSendAt(
        self: *Stream,
        gpa: Allocator,
        sequence: u64,
        output_bytes: u64,
        now_ms: u64,
    ) (Error || Allocator.Error)!void {
        if (sequence <= self.sent_sequence) return error.UnsentSequence;
        if (self.records.items.len == max_records) return error.BookkeepingLimit;
        if (self.opted_in) {
            const effective: u64 = self.adaptive.effective();
            const outstanding = self.outstandingBytes();
            const available = if (effective > outstanding) effective - outstanding else 0;
            if (output_bytes > available) return error.WindowExceeded;
        }
        const next_bytes = std.math.add(u64, self.sent_bytes, output_bytes) catch return error.CounterOverflow;
        try self.records.append(gpa, .{
            .sequence = sequence,
            .cumulative_bytes = next_bytes,
            .sent_at_ms = now_ms,
        });
        self.sent_bytes = next_bytes;
        self.sent_sequence = sequence;
    }

    /// Applies a cumulative acknowledgment. Duplicates of the latest
    /// acknowledgment are no-ops; a regression or an inconsistent byte total
    /// is a protocol violation.
    pub fn ack(self: *Stream, highest_sequence: u64, total_bytes: u64) Error!AckResult {
        return self.ackAt(0, highest_sequence, total_bytes);
    }

    /// Time-stamped acknowledgment. `now_ms == 0` leaves the adaptive window
    /// unchanged, which keeps unit tests that do not model a link deterministic.
    pub fn ackAt(self: *Stream, now_ms: u64, highest_sequence: u64, total_bytes: u64) Error!AckResult {
        if (!self.opted_in) return error.LegacyStream;
        if (self.ended) return .ignored;
        if (highest_sequence == self.acked_sequence) {
            if (total_bytes != self.acked_bytes) return error.InconsistentBytes;
            return .duplicate;
        }
        if (highest_sequence < self.acked_sequence) return error.Regression;
        if (highest_sequence > self.sent_sequence) return error.UnsentSequence;

        var found: ?usize = null;
        for (self.records.items, 0..) |record, index| {
            if (record.sequence == highest_sequence) {
                found = index;
                break;
            }
        }
        const index = found orelse return error.UnsentSequence;
        const record = self.records.items[index];
        if (record.cumulative_bytes != total_bytes) return error.InconsistentBytes;

        if (now_ms != 0) {
            self.adaptive.observeAck(now_ms, record.sent_at_ms, total_bytes - self.acked_bytes);
        }

        self.acked_sequence = highest_sequence;
        self.acked_bytes = total_bytes;
        const keep = self.records.items.len - index - 1;
        std.mem.copyForwards(Record, self.records.items[0..keep], self.records.items[index + 1 ..]);
        self.records.shrinkRetainingCapacity(keep);
        return .advanced;
    }

    pub fn end(self: *Stream, gpa: Allocator) void {
        self.records.clearRetainingCapacity();
        self.records.deinit(gpa);
        self.records = .empty;
        self.ended = true;
    }
};

pub const Table = struct {
    next_opted_in: u64 = 1,
    next_legacy: u64 = 2,
    streams: [max_streams]?Stream = @splat(null),
    count: usize = 0,

    /// Assigns the next odd (opt-in) or even (legacy) ID without skipping or
    /// wrapping. The ID is consumed only when the attach is published.
    pub fn allocate(self: *Table, opted_in: bool, window: u32, snapshot_sequence: u64) (Error || Allocator.Error)!u64 {
        const id = if (opted_in) self.next_opted_in else self.next_legacy;
        const next = std.math.add(u64, id, 2) catch return error.StreamLimit;
        const slot = self.freeSlot() orelse return error.StreamLimit;
        if (opted_in and window > max_window) return error.InvalidWindow;

        self.streams[slot] = try Stream.init(id, opted_in, window, snapshot_sequence);
        if (opted_in) self.next_opted_in = next else self.next_legacy = next;
        self.count += 1;
        return id;
    }

    pub fn get(self: *Table, id: u64) ?*Stream {
        for (&self.streams) |*slot| {
            if (slot.*) |*stream| if (stream.id == id and !stream.ended) return stream;
        }
        return null;
    }

    pub fn ack(self: *Table, id: u64, highest_sequence: u64, total_bytes: u64) Error!AckResult {
        if (id == 0 or id & 1 == 0) return error.LegacyStream;
        if (self.get(id)) |stream| return stream.ack(highest_sequence, total_bytes);
        // An ended opted-in stream can still have an acknowledgment crossing
        // RESYNC in flight; a never-assigned odd ID is invalid.
        if (id < self.next_opted_in) return .ignored;
        return error.InvalidStream;
    }

    /// Applies the typed wire payload so the daemon never re-implements the
    /// field order or widths of `OUTPUT_ACK`.
    pub fn ackPayload(self: *Table, id: u64, value: protocol.binary.OutputAck) Error!AckResult {
        return self.ackPayloadAt(id, value, 0);
    }

    pub fn ackPayloadAt(self: *Table, id: u64, value: protocol.binary.OutputAck, now_ms: u64) Error!AckResult {
        if (id == 0 or id & 1 == 0) return error.LegacyStream;
        if (self.get(id)) |stream| return stream.ackAt(now_ms, value.highest_sequence_applied, value.total_output_bytes_consumed);
        if (id < self.next_opted_in) return .ignored;
        return error.InvalidStream;
    }

    /// Ends a subscription. Its odd ID stays classified as ended so late
    /// acknowledgments are ignored rather than treated as protocol errors.
    pub fn end(self: *Table, gpa: Allocator, id: u64) void {
        for (&self.streams) |*slot| {
            if (slot.*) |*stream| {
                if (stream.id != id) continue;
                stream.end(gpa);
                slot.* = null;
                self.count -= 1;
                return;
            }
        }
    }

    pub fn deinit(self: *Table, gpa: Allocator) void {
        for (&self.streams) |*slot| {
            if (slot.*) |*stream| stream.deinit(gpa);
            slot.* = null;
        }
        self.count = 0;
    }

    fn freeSlot(self: *Table) ?usize {
        for (&self.streams, 0..) |*slot, index| {
            if (slot.* == null) return index;
        }
        return null;
    }
};

const testing = std.testing;

test "ids advance per parity without skipping or reuse" {
    var table: Table = .{};
    defer table.deinit(testing.allocator);
    try testing.expectEqual(@as(u64, 1), try table.allocate(true, default_window, 10));
    try testing.expectEqual(@as(u64, 3), try table.allocate(true, min_window, 10));
    try testing.expectEqual(@as(u64, 2), try table.allocate(false, 0, 10));
    try testing.expectEqual(@as(u64, 4), try table.allocate(false, 0, 10));
    try testing.expectEqual(@as(u64, 5), try table.allocate(true, default_window, 10));
    try testing.expectEqual(@as(usize, 5), table.count);
}

test "credit advances only within the granted window" {
    var stream = try Stream.init(1, true, min_window, 20);
    defer stream.deinit(testing.allocator);
    try testing.expectEqual(@as(u64, 0), stream.outstandingBytes());
    try stream.recordSend(testing.allocator, 21, 40 * 1024);
    try testing.expectEqual(@as(u64, 40 * 1024), stream.outstandingBytes());
    try testing.expectError(error.WindowExceeded, stream.recordSend(testing.allocator, 22, 25 * 1024));

    try testing.expectEqual(AckResult.advanced, try stream.ack(21, 40 * 1024));
    try testing.expectEqual(@as(u64, 0), stream.outstandingBytes());
    try testing.expectEqual(AckResult.duplicate, try stream.ack(21, 40 * 1024));
    try testing.expectError(error.InconsistentBytes, stream.ack(21, 0));
    try testing.expectError(error.Regression, stream.ack(20, 0));
    try testing.expectError(error.UnsentSequence, stream.ack(22, 0));
}

test "canSend refuses output past the window or the record bound" {
    var stream = try Stream.init(1, true, min_window, 0);
    defer stream.deinit(testing.allocator);

    try testing.expect(stream.canSend(0));
    try testing.expect(stream.canSend(min_window));
    try testing.expect(!stream.canSend(min_window + 1));

    try stream.recordSend(testing.allocator, 1, min_window);
    try testing.expect(!stream.canSend(1));
    try testing.expectEqual(AckResult.advanced, try stream.ack(1, min_window));
    try testing.expect(stream.canSend(1));

    var sequence: u64 = 2;
    while (sequence <= max_records + 1) : (sequence += 1) {
        try stream.recordSend(testing.allocator, sequence, 0);
    }
    try testing.expect(!stream.canSend(0));
    try testing.expect(!stream.canSend(1));
}

test "ack byte totals must match the sent prefix" {
    var stream = try Stream.init(3, true, default_window, 0);
    defer stream.deinit(testing.allocator);
    try stream.recordSend(testing.allocator, 1, 0);
    try stream.recordSend(testing.allocator, 2, 100);
    try stream.recordSend(testing.allocator, 3, 50);
    try testing.expectError(error.InconsistentBytes, stream.ack(2, 50));
    try testing.expectEqual(AckResult.advanced, try stream.ack(2, 100));
    try testing.expectEqual(@as(u64, 50), stream.outstandingBytes());
    try testing.expectEqual(AckResult.advanced, try stream.ack(3, 150));
}

test "zero-credit events are bounded until resynchronization" {
    var stream = try Stream.init(1, true, default_window, 0);
    defer stream.deinit(testing.allocator);
    var sequence: u64 = 1;
    while (sequence <= max_records) : (sequence += 1) try stream.recordSend(testing.allocator, sequence, 0);
    try testing.expectError(error.BookkeepingLimit, stream.recordSend(testing.allocator, sequence, 0));
    try testing.expectEqual(AckResult.advanced, try stream.ack(sequence - 1, 0));
    try stream.recordSend(testing.allocator, sequence, 0);
}

test "ended streams ignore late acks and never-assigned ids are invalid" {
    var table: Table = .{};
    defer table.deinit(testing.allocator);
    const id = try table.allocate(true, default_window, 0);
    table.end(testing.allocator, id);
    try testing.expectEqual(AckResult.ignored, try table.ack(id, 0, 0));
    try testing.expectError(error.InvalidStream, table.ack(id + 2, 0, 0));
    try testing.expectError(error.LegacyStream, table.ack(2, 0, 0));
    try testing.expectError(error.LegacyStream, table.ack(0, 0, 0));
}

test "a windowed stream sends within its adapted limit, not the grant" {
    var table: Table = .{};
    defer table.deinit(testing.allocator);
    const id = try table.allocate(true, max_window, 0);
    const stream = table.get(id).?;

    try stream.recordSendAt(testing.allocator, 1, 64 * 1024, 1000);
    try testing.expectEqual(AckResult.advanced, try stream.ackAt(1080, 1, 64 * 1024));

    // The 80 ms sample at 5 Mbit/s keeps the effective window near the
    // bandwidth-delay product, far below the 4 MiB grant.
    try testing.expect(stream.adaptive.effective() < max_window);
    try testing.expect(stream.adaptive.effective() >= min_window);
    try testing.expectError(error.WindowExceeded, stream.recordSendAt(testing.allocator, 2, max_window, 1080));
}

test "windows outside the documented range are rejected" {
    try testing.expectError(error.InvalidWindow, Stream.init(1, true, min_window - 1, 0));
    try testing.expectError(error.InvalidWindow, Stream.init(1, true, max_window + 1, 0));
    var table: Table = .{};
    defer table.deinit(testing.allocator);
    _ = try table.allocate(true, default_window, 0);
    try testing.expectError(error.InvalidWindow, table.allocate(true, max_window + 1, 0));
}

test "a full stream table is a limit, not a leak" {
    var table: Table = .{};
    defer table.deinit(testing.allocator);
    for (0..max_streams) |_| _ = try table.allocate(false, 0, 0);
    try testing.expectError(error.StreamLimit, table.allocate(false, 0, 0));
    try testing.expectEqual(max_streams, table.count);
}

test "decoded acknowledgments restore credit one byte at a time" {
    var table: Table = .{};
    defer table.deinit(testing.allocator);
    const id = try table.allocate(true, min_window, 20);
    const stream = table.get(id).?;
    try stream.recordSend(testing.allocator, 21, 40 * 1024);
    try stream.recordSend(testing.allocator, 22, 10 * 1024);
    try testing.expectEqual(@as(u64, 50 * 1024), stream.outstandingBytes());

    const acks = [_]protocol.binary.OutputAck{
        .{ .highest_sequence_applied = 21, .total_output_bytes_consumed = 40 * 1024 },
        .{ .highest_sequence_applied = 22, .total_output_bytes_consumed = 50 * 1024 },
    };
    var wire: [acks.len * (protocol.header_len + 16)]u8 = undefined;
    var length: usize = 0;
    for (acks) |ack| {
        var payload: [16]u8 = undefined;
        const encoded = try protocol.binary.encode(&payload, .{ .output_ack = ack });
        const bytes = try protocol.encode(wire[length..], .{
            .message_type = .output_ack,
            .stream_id = id,
            .payload = encoded,
        });
        length += bytes.len;
    }

    var reader: protocol.Decoder = .init(limits.frame_payload_max);
    defer reader.deinit(testing.allocator);
    var applied: usize = 0;
    for (wire[0..length], 0..) |_, index| {
        var input: []const u8 = wire[index..][0..1];
        while (try reader.next(testing.allocator, &input)) |frame| {
            defer frame.deinit(testing.allocator);
            try testing.expectEqual(protocol.MessageType.output_ack, frame.header.message_type);
            try testing.expectEqual(id, frame.header.stream_id);
            const ack = (try protocol.binary.decode(.output_ack, frame.payload)).output_ack;
            try testing.expectEqual(AckResult.advanced, try table.ackPayload(frame.header.stream_id, ack));
            applied += 1;
        }
        try testing.expectEqual(@as(usize, 0), input.len);
    }
    try testing.expectEqual(acks.len, applied);
    try testing.expectEqual(@as(u64, 0), stream.outstandingBytes());
    try testing.expectEqual(AckResult.duplicate, try table.ackPayload(id, acks[1]));
    try testing.expectError(error.Regression, table.ackPayload(id, acks[0]));
}
