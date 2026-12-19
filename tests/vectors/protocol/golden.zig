const std = @import("std");
const protocol = @import("protocol");

pub fn outgoing(message_type: protocol.MessageType, payload: *[4]u8) protocol.Outgoing {
    // Distinct synthetic bytes exercise framing independently of payload schemas.
    payload.* = .{ 0x00, @backingInt(message_type), 0x80, 0xff };
    const control = @backingInt(message_type) < @backingInt(protocol.MessageType.snapshot_begin);
    const zero_sequence = (control and message_type != .event) or message_type == .output_ack or message_type == .clipboard;
    return .{
        .message_type = message_type,
        .stream_id = if (control) 0 else 0x0102030405060708,
        .sequence = if (zero_sequence) 0 else 0x1122334455667788,
        .payload = if (message_type == .snapshot_end) &.{} else payload,
    };
}

test "every v0 frame type matches its committed golden bytes" {
    inline for (comptime protocol.MessageType.all) |message_type| {
        const golden = @embedFile(@tagName(message_type) ++ ".bin");
        var payload: [4]u8 = undefined;
        const expected = outgoing(message_type, &payload);

        var buffer: [protocol.header_len + payload.len]u8 = undefined;
        try std.testing.expectEqualSlices(u8, golden, try protocol.encode(&buffer, expected));

        const gpa = std.testing.allocator;
        var decoder: protocol.Decoder = .init(protocol.limits.frame_payload_max);
        defer decoder.deinit(gpa);
        var bytes: []const u8 = golden;
        const decoded = (try decoder.next(gpa, &bytes)) orelse return error.MissingFrame;
        defer decoded.deinit(gpa);
        try std.testing.expectEqual(protocol.Header{
            .message_type = message_type,
            .payload_len = @intCast(expected.payload.len),
            .stream_id = expected.stream_id,
            .sequence = expected.sequence,
        }, decoded.header);
        try std.testing.expectEqualSlices(u8, expected.payload, decoded.payload);
        try std.testing.expectEqual(@as(usize, 0), bytes.len);
        try std.testing.expect(!decoder.inFrame());
    }
}
