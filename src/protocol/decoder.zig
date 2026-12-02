//! Incremental frame decoder.
//!
//! Bytes may arrive split at any point, down to one at a time. The decoder
//! buffers at most one header and one payload. It validates the whole header
//! before allocating, and allocates exactly the payload length, so a peer can
//! make it hold at most `max_payload` bytes. It does no I/O.

const std = @import("std");
const Allocator = std.mem.Allocator;
const frame = @import("frame.zig");
const limits = @import("limits.zig");

const header_len = frame.header_len;

pub const Error = frame.HeaderError || Allocator.Error;

/// A complete frame. The caller owns `payload`; free it with `deinit` using
/// the allocator given to `Decoder.next`.
pub const Frame = struct {
    header: frame.Header,
    payload: []const u8,

    pub fn deinit(self: Frame, gpa: Allocator) void {
        gpa.free(self.payload);
    }
};

pub const Decoder = struct {
    max_payload: u32,
    header_bytes: [header_len]u8 = undefined,
    header_filled: u8 = 0,
    /// Set once a header has been accepted and until its payload completes.
    pending: ?Pending = null,
    /// A protocol error is final: the connection must close, so every later
    /// call reports it again instead of resynchronizing on garbage.
    failure: ?frame.HeaderError = null,

    const Pending = struct {
        header: frame.Header,
        /// Null until allocated; allocation failure leaves it null so the
        /// next call can retry without losing stream position.
        payload: ?[]u8 = null,
        filled: u32 = 0,
    };

    /// `max_payload` can lower the fixed protocol maximum after negotiation.
    pub fn init(max_payload: u32) Decoder {
        return .{ .max_payload = max_payload };
    }

    /// Frees a partial payload. Frames already returned are the caller's.
    pub fn deinit(self: *Decoder, gpa: Allocator) void {
        if (self.pending) |pending| {
            if (pending.payload) |payload| gpa.free(payload);
        }
        self.* = undefined;
    }

    /// True while part of a frame has been received. The owner arms the
    /// partial-frame deadline from this.
    pub fn inFrame(self: *const Decoder) bool {
        return self.header_filled != 0 or self.pending != null;
    }

    /// Consumes bytes from the front of `input` and returns the next
    /// complete frame, or null once `input` is empty with no frame complete.
    /// Call repeatedly until null; bytes after a returned frame stay in
    /// `input`. On `error.OutOfMemory` nothing past the header is consumed
    /// and the call can be retried. Any other error is permanent. Use the
    /// same allocator for the lifetime of the decoder.
    pub fn next(self: *Decoder, gpa: Allocator, input: *[]const u8) Error!?Frame {
        if (self.failure) |failure| return failure;

        if (self.pending == null) {
            const take = @min(header_len - self.header_filled, input.len);
            @memcpy(self.header_bytes[self.header_filled..][0..take], input.*[0..take]);
            self.header_filled += @intCast(take);
            input.* = input.*[take..];
            if (self.header_filled < header_len) return null;

            const header = frame.decodeHeader(&self.header_bytes, self.max_payload) catch |err| {
                self.failure = err;
                return err;
            };
            self.header_filled = 0;
            self.pending = .{ .header = header };
        }

        const pending = &self.pending.?;
        const len = pending.header.payload_len;
        const payload: []u8 = pending.payload orelse blk: {
            if (len == 0) break :blk &.{};
            const allocated = try gpa.alloc(u8, len);
            pending.payload = allocated;
            break :blk allocated;
        };

        const take: u32 = @intCast(@min(len - pending.filled, input.len));
        @memcpy(payload[pending.filled..][0..take], input.*[0..take]);
        pending.filled += take;
        input.* = input.*[take..];
        if (pending.filled < len) return null;

        const complete: Frame = .{ .header = pending.header, .payload = payload };
        self.pending = null;
        return complete;
    }
};

const testing = std.testing;
const encoder = @import("encoder.zig");

fn encodeAll(buffer: []u8, frames: []const encoder.Outgoing) ![]u8 {
    var len: usize = 0;
    for (frames) |outgoing| len += (try encoder.encode(buffer[len..], outgoing)).len;
    return buffer[0..len];
}

fn expectFrame(expected: encoder.Outgoing, actual: Frame) !void {
    try testing.expectEqual(expected.message_type, actual.header.message_type);
    try testing.expectEqual(expected.stream_id, actual.header.stream_id);
    try testing.expectEqual(expected.sequence, actual.header.sequence);
    try testing.expectEqual(expected.payload.len, actual.header.payload_len);
    try testing.expectEqualSlices(u8, expected.payload, actual.payload);
}

const sample = [_]encoder.Outgoing{
    .{ .message_type = .hello, .payload = "{\"a\":1}" },
    .{ .message_type = .snapshot_end, .stream_id = 5, .sequence = 6 },
    .{ .message_type = .output, .stream_id = 5, .sequence = 7, .payload = "x" },
    .{ .message_type = .output_ack, .stream_id = 5, .sequence = 7, .payload = &@as([16]u8, @splat(0xFF)) },
};

test "decodes back-to-back frames from one buffer" {
    var buffer: [256]u8 = undefined;
    var rest: []const u8 = try encodeAll(&buffer, &sample);
    var decoder: Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(testing.allocator);

    for (sample) |expected| {
        const got = (try decoder.next(testing.allocator, &rest)).?;
        defer got.deinit(testing.allocator);
        try expectFrame(expected, got);
    }
    try testing.expectEqual(@as(usize, 0), rest.len);
    try testing.expectEqual(null, try decoder.next(testing.allocator, &rest));
    try testing.expect(!decoder.inFrame());
}

test "decodes one byte at a time" {
    var buffer: [256]u8 = undefined;
    const bytes = try encodeAll(&buffer, &sample);
    var decoder: Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(testing.allocator);

    var index: usize = 0;
    for (bytes, 0..) |_, i| {
        var one: []const u8 = bytes[i..][0..1];
        while (try decoder.next(testing.allocator, &one)) |got| {
            defer got.deinit(testing.allocator);
            try expectFrame(sample[index], got);
            index += 1;
        }
        try testing.expectEqual(@as(usize, 0), one.len);
    }
    try testing.expectEqual(sample.len, index);
    try testing.expect(!decoder.inFrame());
}

test "decodes every two-way split" {
    var buffer: [256]u8 = undefined;
    const bytes = try encodeAll(&buffer, &sample);
    for (0..bytes.len + 1) |split| {
        var decoder: Decoder = .init(limits.frame_payload_max);
        defer decoder.deinit(testing.allocator);
        var index: usize = 0;
        for ([_][]const u8{ bytes[0..split], bytes[split..] }) |part| {
            var rest = part;
            while (try decoder.next(testing.allocator, &rest)) |got| {
                defer got.deinit(testing.allocator);
                try expectFrame(sample[index], got);
                index += 1;
            }
        }
        try testing.expectEqual(sample.len, index);
    }
}

test "empty input yields nothing" {
    var decoder: Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(testing.allocator);
    var rest: []const u8 = &.{};
    try testing.expectEqual(null, try decoder.next(testing.allocator, &rest));
    try testing.expect(!decoder.inFrame());
}

test "rejects an oversized length before allocating" {
    var wire: [header_len]u8 = undefined;
    frame.encodeHeader(.{ .message_type = .output, .payload_len = 4097 }, &wire);
    // Any allocation would fail this test.
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var decoder: Decoder = .init(4096);
    defer decoder.deinit(failing.allocator());
    var rest: []const u8 = &wire;
    try testing.expectError(error.PayloadTooLarge, decoder.next(failing.allocator(), &rest));
    try testing.expectEqual(@as(usize, 0), failing.allocations);
}

test "rejects bad header fields and stays failed" {
    const Case = struct { index: usize, value: u8, err: Error };
    const cases = [_]Case{
        .{ .index = 4, .value = 0, .err = error.UnknownType },
        .{ .index = 4, .value = 39, .err = error.UnknownType },
        .{ .index = 5, .value = 1, .err = error.NonzeroFlags },
        .{ .index = 6, .value = 1, .err = error.NonzeroReserved },
        .{ .index = 7, .value = 1, .err = error.NonzeroReserved },
    };
    for (cases) |case| {
        var buffer: [64]u8 = undefined;
        const bytes = try encodeAll(&buffer, &.{
            .{ .message_type = .output, .payload = "ab" },
            .{ .message_type = .output, .payload = "cd" },
        });
        bytes[case.index] = case.value;
        var decoder: Decoder = .init(limits.frame_payload_max);
        defer decoder.deinit(testing.allocator);
        var rest: []const u8 = bytes;
        try testing.expectError(case.err, decoder.next(testing.allocator, &rest));
        // A valid frame after the bad one is not decoded.
        var later: []const u8 = bytes[header_len + 2 ..];
        try testing.expectError(case.err, decoder.next(testing.allocator, &later));
    }
}

test "reports a partial frame" {
    var buffer: [64]u8 = undefined;
    const bytes = try encodeAll(&buffer, &.{.{ .message_type = .output, .payload = "abcd" }});
    var decoder: Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(testing.allocator);

    var head: []const u8 = bytes[0..1];
    try testing.expectEqual(null, try decoder.next(testing.allocator, &head));
    try testing.expect(decoder.inFrame());
    // Header done, payload partly received: the allocation is held and freed
    // by deinit.
    var middle: []const u8 = bytes[1 .. header_len + 2];
    try testing.expectEqual(null, try decoder.next(testing.allocator, &middle));
    try testing.expect(decoder.inFrame());
}

test "retries after allocation failure without losing position" {
    var buffer: [64]u8 = undefined;
    const bytes = try encodeAll(&buffer, &.{.{ .message_type = .paste, .sequence = 3, .payload = "hello" }});
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    const gpa = failing.allocator();
    var decoder: Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(gpa);

    var rest: []const u8 = bytes;
    try testing.expectError(error.OutOfMemory, decoder.next(gpa, &rest));
    try testing.expectEqual(@as(usize, 5), rest.len);
    try testing.expect(decoder.inFrame());

    failing.fail_index = std.math.maxInt(usize);
    const got = (try decoder.next(gpa, &rest)).?;
    defer got.deinit(gpa);
    try expectFrame(.{ .message_type = .paste, .sequence = 3, .payload = "hello" }, got);
}

test "every allocation failure is clean" {
    const Run = struct {
        fn run(gpa: Allocator) !void {
            var buffer: [256]u8 = undefined;
            var rest: []const u8 = try encodeAll(&buffer, &sample);
            var decoder: Decoder = .init(limits.frame_payload_max);
            defer decoder.deinit(gpa);
            while (try decoder.next(gpa, &rest)) |got| got.deinit(gpa);
        }
    };
    try std.testing.checkAllAllocationFailures(testing.allocator, Run.run, .{});
}

test "payload at the limit is accepted, one more is not" {
    const max = limits.frame_payload_max;
    const payload = try testing.allocator.alloc(u8, max + 1);
    defer testing.allocator.free(payload);
    @memset(payload, 'z');
    const buffer = try testing.allocator.alloc(u8, try encoder.encodedLen(max));
    defer testing.allocator.free(buffer);

    var decoder: Decoder = .init(max);
    defer decoder.deinit(testing.allocator);
    var rest: []const u8 = try encoder.encode(buffer, .{ .message_type = .output, .payload = payload[0..max] });
    const got = (try decoder.next(testing.allocator, &rest)).?;
    got.deinit(testing.allocator);

    var too_large: [header_len]u8 = undefined;
    frame.encodeHeader(.{ .message_type = .output, .payload_len = max + 1 }, &too_large);
    rest = &too_large;
    try testing.expectError(error.PayloadTooLarge, decoder.next(testing.allocator, &rest));
}
