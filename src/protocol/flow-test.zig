//! P3.5 flow-control codecs: attach options, the prefix-only snapshot flag
//! and cumulative output acknowledgments, including a delayed split pipe.

const std = @import("std");
const protocol = @import("root.zig");
const frame = @import("frame.zig");
const binary = protocol.binary;
const control = protocol.control;
const control_schema = @import("control-schema.zig");
const encoder = protocol.encoder;
const decoder = @import("decoder.zig");
const limits = protocol.limits;

const testing = std.testing;
const gpa = testing.allocator;
const pane_id = "\"00000000000000000000000000000004\"";

const prefix = "the renderable prefix ends at the cursor decision";
const size: binary.Size = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };

fn appendFramed(wire: *std.ArrayList(u8), outgoing: encoder.Outgoing) !void {
    var buffer: [4096]u8 = undefined;
    const bytes = try encoder.encode(&buffer, outgoing);
    try wire.appendSlice(gpa, bytes);
}

test "the prefix-only flag is confined to snapshot_begin and carries its length" {
    var payload: [20]u8 = undefined;
    const begin: binary.SnapshotBegin = .{ .epoch = 7, .size = size, .length = prefix.len };
    const encoded = try binary.encode(&payload, .{ .snapshot_begin = begin });

    var buffer: [limits.frame_payload_max]u8 = undefined;
    const wire = try encoder.encode(&buffer, .{
        .message_type = .snapshot_begin,
        .flags = frame.snapshot_prefix_only,
        .stream_id = 1,
        .sequence = 41,
        .payload = encoded,
    });
    const header = try frame.decodeHeader(wire[0..frame.header_len], limits.frame_payload_max);
    try testing.expect(header.prefixOnly());
    try testing.expectEqual(frame.snapshot_prefix_only, header.flags);
    const decoded = (try binary.decode(.snapshot_begin, wire[frame.header_len..])).snapshot_begin;
    try testing.expectEqual(@as(u64, prefix.len), decoded.length);

    // Compression is a second snapshot-only bit and may be combined.
    const compressed = try encoder.encodeHeader(.{
        .message_type = .snapshot_begin,
        .flags = frame.snapshot_compressed,
        .stream_id = 1,
        .sequence = 41,
        .payload = encoded,
    });
    try testing.expect(!(try frame.decodeHeader(&compressed, limits.frame_payload_max)).prefixOnly());
    try testing.expect((try frame.decodeHeader(&compressed, limits.frame_payload_max)).compressed());

    // Unknown flag bits and flag bits on other frames are rejected.
    try testing.expectError(error.NonzeroFlags, encoder.encodeHeader(.{
        .message_type = .snapshot_begin,
        .flags = 0x04,
    }));
    try testing.expectError(error.NonzeroFlags, encoder.encodeHeader(.{
        .message_type = .snapshot_begin,
        .flags = 0x05,
    }));
    try testing.expectError(error.NonzeroFlags, encoder.encodeHeader(.{
        .message_type = .output,
        .flags = frame.snapshot_prefix_only,
        .stream_id = 1,
    }));

    var invalid = wire[0..frame.header_len].*;
    invalid[4] = @backingInt(frame.MessageType.output);
    try testing.expectError(error.NonzeroFlags, frame.decodeHeader(&invalid, limits.frame_payload_max));
    invalid = wire[0..frame.header_len].*;
    invalid[5] = 0x04;
    try testing.expectError(error.NonzeroFlags, frame.decodeHeader(&invalid, limits.frame_payload_max));

    // A full snapshot leaves the flag clear.
    const full = try encoder.encodeHeader(.{
        .message_type = .snapshot_begin,
        .flags = 0,
        .stream_id = 1,
        .sequence = 41,
        .payload = encoded,
    });
    try testing.expect(!(try frame.decodeHeader(&full, limits.frame_payload_max)).prefixOnly());
}

test "prefix-only snapshots bound the empty and maximum declared length" {
    for ([_]u64{ 0, std.math.maxInt(u64) }) |length| {
        var payload: [20]u8 = undefined;
        const encoded = try binary.encode(&payload, .{ .snapshot_begin = .{
            .epoch = 0,
            .size = size,
            .length = length,
        } });
        var buffer: [limits.frame_payload_max]u8 = undefined;
        const wire = try encoder.encode(&buffer, .{
            .message_type = .snapshot_begin,
            .flags = frame.snapshot_prefix_only,
            .stream_id = 1,
            .sequence = 0,
            .payload = encoded,
        });
        const header = try frame.decodeHeader(wire[0..frame.header_len], limits.frame_payload_max);
        try testing.expect(header.prefixOnly());
        const decoded = (try binary.decode(.snapshot_begin, wire[frame.header_len..])).snapshot_begin;
        try testing.expectEqual(length, decoded.length);
    }
}

test "output acknowledgments require a nonzero stream and zero sequence" {
    const ack: binary.OutputAck = .{ .highest_sequence_applied = 9, .total_output_bytes_consumed = 4096 };
    var payload: [16]u8 = undefined;
    const encoded = try binary.encode(&payload, .{ .output_ack = ack });

    const header = try encoder.encodeHeader(.{
        .message_type = .output_ack,
        .stream_id = 1,
        .sequence = 0,
        .payload = encoded,
    });
    const decoded = try frame.decodeHeader(&header, limits.frame_payload_max);
    try testing.expectEqual(@as(u64, 1), decoded.stream_id);
    try testing.expectEqual(@as(u64, 0), decoded.sequence);
    try testing.expectEqualDeep(ack, (try binary.decode(.output_ack, encoded)).output_ack);

    try testing.expectError(error.InvalidStreamId, encoder.encodeHeader(.{
        .message_type = .output_ack,
        .stream_id = 0,
        .payload = encoded,
    }));
    try testing.expectError(error.InvalidSequence, encoder.encodeHeader(.{
        .message_type = .output_ack,
        .stream_id = 1,
        .sequence = 1,
        .payload = encoded,
    }));

    var invalid = header;
    @memset(invalid[8..16], 0);
    try testing.expectError(error.InvalidStreamId, frame.decodeHeader(&invalid, limits.frame_payload_max));
    invalid = header;
    invalid[16] = 1;
    try testing.expectError(error.InvalidSequence, frame.decodeHeader(&invalid, limits.frame_payload_max));

    // The payload itself is exactly two little-endian u64 fields.
    try testing.expectError(error.InvalidLength, binary.decode(.output_ack, encoded[0..15]));
    var longer: [17]u8 = undefined;
    @memcpy(longer[0..16], encoded);
    try testing.expectError(error.InvalidLength, binary.decode(.output_ack, &longer));
}

const Transfer = struct {
    pending: ?control.PendingRequest = null,
    chunk_bytes: usize = 0,
    requests: usize = 0,
    responses: usize = 0,
    begins: usize = 0,
    ack_count: usize = 0,
    saw_end: bool = false,

    fn onFrame(self: *Transfer, received: decoder.Frame) !void {
        switch (received.header.message_type) {
            .request => {
                const request = try control.decodeRequest(gpa, control.v0, received);
                defer request.deinit();
                try testing.expect(request.outcome == .call);
                try testing.expectEqual(control.Method.@"pane.attach", request.outcome.call.method);
                const params = request.outcome.call.params;
                const options = control_schema.readSubscriptionOptions(params.get("subscription").?.object).?;
                try testing.expectEqual(@as(u32, 65536), options.initial_window_bytes);
                try testing.expect(options.screen_only);
                self.pending = request.pendingResponse().?;
                self.requests += 1;
            },
            .response => {
                const response = try control.decodeResponse(gpa, control.v0, received, self.pending.?);
                defer response.deinit();
                try testing.expect(response.outcome == .result);
                const echoed = control_schema.readInt(u32, response.outcome.result.get("output_window_bytes").?).?;
                try testing.expectEqual(@as(u32, 65536), echoed);
                self.responses += 1;
            },
            .snapshot_begin => {
                try testing.expect(received.header.prefixOnly());
                const begin = (try binary.decode(.snapshot_begin, received.payload)).snapshot_begin;
                try testing.expectEqual(@as(u64, prefix.len), begin.length);
                self.begins += 1;
            },
            .snapshot_chunk => self.chunk_bytes += received.payload.len,
            .snapshot_end => self.saw_end = true,
            .output_ack => {
                const ack = (try binary.decode(.output_ack, received.payload)).output_ack;
                try testing.expectEqual(@as(u64, 1), received.header.stream_id);
                try testing.expectEqual(@as(u64, 0), received.header.sequence);
                try testing.expectEqual(@as(u64, 41 + @as(u64, @intCast(self.ack_count))), ack.highest_sequence_applied);
                try testing.expectEqual(@as(u64, @intCast(self.ack_count)) * 1024, ack.total_output_bytes_consumed);
                self.ack_count += 1;
            },
            else => return error.UnexpectedFrame,
        }
    }
};

test "flow-control frames survive a delayed, arbitrarily split pipe" {
    const io = testing.io;
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(gpa);

    const request_payload = "{\"request_id\":16,\"method\":\"pane.attach\",\"params\":{\"pane_id\":" ++
        pane_id ++ ",\"view_size\":{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}," ++
        "\"subscription\":{\"initial_window_bytes\":65536,\"screen_only\":true}}}";
    try appendFramed(&wire, .{ .message_type = .request, .payload = request_payload });
    try appendFramed(&wire, .{
        .message_type = .response,
        .payload = "{\"request_id\":16,\"result\":{\"stream_id\":1,\"epoch\":7,\"output_window_bytes\":65536}}",
    });

    var begin_payload: [20]u8 = undefined;
    const begin = try binary.encode(&begin_payload, .{ .snapshot_begin = .{
        .epoch = 7,
        .size = size,
        .length = prefix.len,
    } });
    try appendFramed(&wire, .{
        .message_type = .snapshot_begin,
        .flags = frame.snapshot_prefix_only,
        .stream_id = 1,
        .sequence = 40,
        .payload = begin,
    });
    try appendFramed(&wire, .{
        .message_type = .snapshot_chunk,
        .stream_id = 1,
        .sequence = 41,
        .payload = prefix[0 .. prefix.len / 2],
    });
    try appendFramed(&wire, .{
        .message_type = .snapshot_chunk,
        .stream_id = 1,
        .sequence = 42,
        .payload = prefix[prefix.len / 2 ..],
    });
    try appendFramed(&wire, .{ .message_type = .snapshot_end, .stream_id = 1, .sequence = 43 });

    for (0..2) |index| {
        var ack_payload: [16]u8 = undefined;
        const encoded = try binary.encode(&ack_payload, .{ .output_ack = .{
            .highest_sequence_applied = 41 + index,
            .total_output_bytes_consumed = @as(u64, index) * 1024,
        } });
        try appendFramed(&wire, .{
            .message_type = .output_ack,
            .stream_id = 1,
            .sequence = 0,
            .payload = encoded,
        });
    }

    const handles = try std.Io.Threaded.pipe2(.{ .CLOEXEC = true });
    const reader: std.Io.File = .{ .handle = handles[0], .flags = .{ .nonblocking = false } };
    const writer: std.Io.File = .{ .handle = handles[1], .flags = .{ .nonblocking = false } };
    defer reader.close(io);
    defer writer.close(io);

    try writer.writeStreamingAll(io, wire.items);
    var delay: std.c.timespec = .{
        .sec = 0,
        .nsec = @intCast(200 * std.time.ns_per_ms),
    };
    _ = std.c.nanosleep(&delay, null);

    var reader_decoder: decoder.Decoder = .init(limits.frame_payload_max);
    defer reader_decoder.deinit(gpa);
    var transfer: Transfer = .{};
    var prng = std.Random.DefaultPrng.init(0x50332e35666c6f77);
    const random = prng.random();
    var scratch: [97]u8 = undefined;
    var consumed: usize = 0;
    while (consumed < wire.items.len) {
        const remaining = wire.items.len - consumed;
        const want = random.intRangeAtMost(usize, 1, @min(scratch.len, remaining));
        const got = try reader.readStreaming(io, &.{scratch[0..want]});
        if (got == 0) return error.EndOfStream;
        consumed += got;
        var input: []const u8 = scratch[0..got];
        while (try reader_decoder.next(gpa, &input)) |received| {
            defer received.deinit(gpa);
            try transfer.onFrame(received);
        }
        try testing.expectEqual(@as(usize, 0), input.len);
    }

    try testing.expect(!reader_decoder.inFrame());
    try testing.expectEqual(@as(usize, 1), transfer.requests);
    try testing.expectEqual(@as(usize, 1), transfer.responses);
    try testing.expectEqual(@as(usize, 1), transfer.begins);
    try testing.expectEqual(prefix.len, transfer.chunk_bytes);
    try testing.expect(transfer.saw_end);
    try testing.expectEqual(@as(usize, 2), transfer.ack_count);
}
