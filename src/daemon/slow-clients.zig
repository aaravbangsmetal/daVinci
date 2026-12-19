//! Bounded live-output queues for slow client subscriptions (P5.5).
//!
//! A client that stops reading must cost at most its queue limit and must not
//! take budget from another pane. Every subscription therefore owns an
//! independent byte-bounded queue, and the client as a whole has an aggregate
//! bound. On overflow the owner drops only that subscription's queue, sends
//! `RESYNC`, and takes a fresh snapshot after a 250 ms to 2 s backoff.
//!
//! Nothing here waits or drains a PTY. `append` copies or drops the bytes and
//! returns immediately, so an owner can keep reading the pane while a client
//! is resynchronizing.

const std = @import("std");
const protocol = @import("protocol");
const limits = protocol.limits;
const Allocator = std.mem.Allocator;

/// One subscription per pane, matching the pane ceiling.
pub const max_streams = limits.panes_max;

/// Zero-byte events still need a bound. This matches the acknowledgment
/// bookkeeping bound in `subscriptions.zig`; reaching it resynchronizes
/// instead of growing the queue.
pub const max_records = 512;

/// RESYNC reasons are daemon-defined u32 values in v0.
pub const resync_reason_output_overflow: u32 = 1;

pub const Config = struct {
    per_subscription_bytes: usize = limits.live_queue_per_subscription_max,
    per_client_bytes: usize = limits.live_queue_per_client_max,
    backoff_initial_ms: u64 = limits.resync_backoff_initial_ms,
    backoff_max_ms: u64 = limits.resync_backoff_max_ms,
};

pub const Error = error{
    StreamLimit,
    DuplicateStream,
    InvalidStream,
    NotResyncing,
} || Allocator.Error;

/// The frame kind carried by one queued live event.
pub const Kind = enum {
    output,
    resize,
};

/// One sequenced live event waiting for its subscription's socket turn.
pub const Chunk = struct {
    sequence: u64,
    kind: Kind = .output,
    bytes: []u8,
};

pub const State = enum {
    /// Accepting live output.
    live,
    /// Queue dropped; live output is discarded until `retry_at_ms`.
    backoff,
    /// The owner was told to snapshot again; output still discarded.
    snapshot,
};

pub const Overflow = struct {
    stream_id: u64,
    reason: u32,
    backoff_ms: u64,
    retry_at_ms: u64,
    dropped_bytes: usize,
};

pub const Append = union(enum) {
    queued: usize,
    /// The subscription is resynchronizing, so this event must be discarded.
    dropped,
    /// The owner must send RESYNC and schedule a snapshot at `retry_at_ms`.
    overflow: Overflow,
};

pub const Due = struct {
    stream_id: u64,
    backoff_ms: u64,
};

const Stream = struct {
    id: u64,
    state: State = .live,
    records: std.ArrayList(Chunk) = .empty,
    queued_bytes: usize = 0,
    backoff_ms: u64 = 0,
    retry_at_ms: u64 = 0,

    fn deinit(self: *Stream, gpa: Allocator) void {
        self.dropQueue(gpa);
        self.records.deinit(gpa);
        self.* = undefined;
    }

    fn dropQueue(self: *Stream, gpa: Allocator) void {
        for (self.records.items) |chunk| gpa.free(chunk.bytes);
        self.records.clearRetainingCapacity();
        self.queued_bytes = 0;
    }
};

pub const Table = struct {
    config: Config = .{},
    streams: [max_streams]?Stream = @splat(null),
    count: usize = 0,
    queued_bytes: usize = 0,

    pub fn init(config: Config) Table {
        return .{ .config = config };
    }

    pub fn deinit(self: *Table, gpa: Allocator) void {
        for (&self.streams) |*slot| {
            if (slot.*) |*stream| stream.deinit(gpa);
            slot.* = null;
        }
        self.count = 0;
        self.queued_bytes = 0;
    }

    pub fn get(self: *Table, id: u64) ?*Stream {
        for (&self.streams) |*slot| {
            if (slot.*) |*stream| if (stream.id == id) return stream;
        }
        return null;
    }

    /// Adds a subscription with an empty queue. The ID comes from
    /// `subscriptions.Table`, so it is unique on the connection.
    pub fn add(self: *Table, id: u64) Error!void {
        if (self.get(id) != null) return error.DuplicateStream;
        for (&self.streams) |*slot| {
            if (slot.* != null) continue;
            slot.* = .{ .id = id };
            self.count += 1;
            return;
        }
        return error.StreamLimit;
    }

    pub fn remove(self: *Table, gpa: Allocator, id: u64) void {
        for (&self.streams) |*slot| {
            const stream = &(slot.* orelse continue);
            if (stream.id != id) continue;
            self.queued_bytes -= stream.queued_bytes;
            stream.deinit(gpa);
            slot.* = null;
            self.count -= 1;
            return;
        }
    }

    /// Copies one sequenced live event into the subscription's queue. Bytes
    /// are rejected, not buffered, once the subscription or the client is at
    /// its limit; the returned overflow carries the RESYNC reason and the
    /// snapshot deadline. A resynchronizing stream drops input immediately.
    pub fn append(
        self: *Table,
        gpa: Allocator,
        id: u64,
        sequence: u64,
        bytes: []const u8,
        now_ms: u64,
    ) Error!Append {
        return self.appendKind(gpa, id, sequence, .output, bytes, now_ms);
    }

    /// Copies one sequenced live event of `kind` into the subscription's queue.
    /// Resize events share the same byte and record bounds as output so a
    /// client resize flood cannot bypass slow-client resynchronization.
    pub fn appendKind(
        self: *Table,
        gpa: Allocator,
        id: u64,
        sequence: u64,
        kind: Kind,
        bytes: []const u8,
        now_ms: u64,
    ) Error!Append {
        const stream = self.get(id) orelse return error.InvalidStream;
        if (stream.state != .live) return .dropped;

        const stream_over = addOverflows(stream.queued_bytes, bytes.len, self.config.per_subscription_bytes);
        const client_over = addOverflows(self.queued_bytes, bytes.len, self.config.per_client_bytes);
        if (stream_over or client_over or stream.records.items.len >= max_records)
            return self.overflow(gpa, stream, now_ms);

        // Copy before mutating so an allocation failure leaves both counters
        // and the existing queue exactly as they were.
        const copy = try gpa.dupe(u8, bytes);
        errdefer gpa.free(copy);
        try stream.records.append(gpa, .{ .sequence = sequence, .kind = kind, .bytes = copy });

        stream.queued_bytes += bytes.len;
        self.queued_bytes += bytes.len;
        return .{ .queued = bytes.len };
    }

    /// Drops only this subscription's queue. Other panes keep their own bytes
    /// and their own limit; `queued_bytes` never exceeds the client bound.
    fn overflow(self: *Table, gpa: Allocator, stream: *Stream, now_ms: u64) Append {
        const dropped = stream.queued_bytes;
        self.queued_bytes -= dropped;
        stream.dropQueue(gpa);

        stream.backoff_ms = if (stream.backoff_ms == 0)
            @min(self.config.backoff_initial_ms, self.config.backoff_max_ms)
        else
            @min(saturatingMul(stream.backoff_ms, 2), self.config.backoff_max_ms);
        stream.retry_at_ms = saturatingAdd(now_ms, stream.backoff_ms);
        stream.state = .backoff;

        return .{ .overflow = .{
            .stream_id = stream.id,
            .reason = resync_reason_output_overflow,
            .backoff_ms = stream.backoff_ms,
            .retry_at_ms = stream.retry_at_ms,
            .dropped_bytes = dropped,
        } };
    }

    /// The next subscription whose backoff has elapsed. Marks it as taking a
    /// snapshot so a caller that loops does not receive it twice. Returns null
    /// until the deadline, keeping the caller free to drain other work.
    pub fn takeDue(self: *Table, now_ms: u64) ?Due {
        for (&self.streams) |*slot| {
            const stream = &(slot.* orelse continue);
            if (stream.state != .backoff) continue;
            if (now_ms < stream.retry_at_ms) continue;
            stream.state = .snapshot;
            return .{ .stream_id = stream.id, .backoff_ms = stream.backoff_ms };
        }
        return null;
    }

    /// Reuses a due subscription's slot for the fresh snapshot's stream ID.
    /// The backoff carries over so repeated overflow doubles toward 2 s; a
    /// successful snapshot and drained client resets it through `resetBackoff`.
    pub fn reattach(self: *Table, old_id: u64, new_id: u64) Error!void {
        const stream = self.get(old_id) orelse return error.InvalidStream;
        if (stream.state != .snapshot) return error.NotResyncing;
        if (new_id != old_id) {
            if (self.get(new_id) != null) return error.DuplicateStream;
        }
        stream.id = new_id;
        stream.state = .live;
        stream.retry_at_ms = 0;
    }

    /// A healthy client consumed its output, so the next overflow starts
    /// again at the initial backoff.
    pub fn resetBackoff(self: *Table, id: u64) void {
        const stream = self.get(id) orelse return;
        stream.backoff_ms = 0;
    }

    pub fn pendingBytes(self: *const Table, id: u64) usize {
        for (&self.streams) |*slot| {
            if (slot.*) |*stream| if (stream.id == id) return stream.queued_bytes;
        }
        return 0;
    }

    pub fn peek(self: *const Table, id: u64) ?Chunk {
        for (&self.streams) |*slot| {
            if (slot.*) |*stream| {
                if (stream.id != id or stream.records.items.len == 0) continue;
                return stream.records.items[0];
            }
        }
        return null;
    }

    /// Frees the chunk after the owner has queued it on the socket.
    pub fn pop(self: *Table, gpa: Allocator, id: u64) void {
        const stream = self.get(id) orelse return;
        if (stream.records.items.len == 0) return;
        const chunk = stream.records.orderedRemove(0);
        self.queued_bytes -= chunk.bytes.len;
        stream.queued_bytes -= chunk.bytes.len;
        gpa.free(chunk.bytes);
    }
};

/// Encodes the RESYNC payload the owner sends after an overflow.
pub fn encodeResync(buffer: *[4]u8, reason: u32) protocol.binary.EncodeError![]const u8 {
    return protocol.binary.encode(buffer, .{ .resync = reason });
}

fn addOverflows(current: usize, addition: usize, limit: usize) bool {
    const sum = std.math.add(usize, current, addition) catch return true;
    return sum > limit;
}

fn saturatingAdd(a: u64, b: u64) u64 {
    return std.math.add(u64, a, b) catch std.math.maxInt(u64);
}

fn saturatingMul(a: u64, b: u64) u64 {
    return std.math.mul(u64, a, b) catch std.math.maxInt(u64);
}

test {
    _ = @import("slow-clients-test.zig");
}
