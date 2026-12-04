const std = @import("std");
const control = @import("control.zig");
const decoder = @import("decoder.zig");
const encoder = @import("encoder.zig");
const frame = @import("frame.zig");
const handshake = @import("handshake.zig");
const limits = @import("limits.zig");

const testing = std.testing;
const gpa = testing.allocator;

const hello_json = "{\"min_version\":0,\"max_version\":3,\"client_kind\":\"app\",\"engine_build_id\":\"libghostty-vt-1.0.2\"}";

const limits_json = "{\"frame_payload_bytes\":1048576,\"clients\":64,\"windows\":64,\"tabs\":512,\"panes\":256,\"control_json_depth\":16,\"queued_bytes_per_stream\":4194304,\"queued_bytes_per_client\":16777216,\"input_bytes_per_pane\":16777216,\"snapshot_bytes\":536870912,\"snapshot_chunk_bytes\":65536,\"image_bytes_per_pane\":67108864}";

const welcome_json = "{\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"engine_build_id\":\"libghostty-vt-1.0.2\",\"limits\":" ++ limits_json ++ "}";

const daemon_id: [16]u8 = .{ 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10 };

// The beta ships the current wire generation and the release task owns the v1
// declaration. Pin both the selected version and the offered range so a change
// cannot land unnoticed in docs/beta.md.
test "beta pins the control protocol version" {
    try testing.expectEqual(@as(u32, 0), handshake.version);
    try testing.expectEqual(@as(u32, 0), handshake.version_min);
    try testing.expectEqual(@as(u32, 0), handshake.version_max);
}

fn payloadFrame(message_type: frame.MessageType, payload: []const u8) decoder.Frame {
    return .{
        .header = .{ .message_type = message_type, .payload_len = @intCast(payload.len) },
        .payload = payload,
    };
}

fn encodedFrame(buffer: []u8, message_type: frame.MessageType, payload: []const u8) ![]u8 {
    return encoder.encode(buffer, .{ .message_type = message_type, .payload = payload });
}

/// Splits the exact wire bytes at every boundary, one byte at a time, and
/// checks that the payload only becomes visible with its final byte.
fn expectEveryCut(message_type: frame.MessageType, expected_json: []const u8) !void {
    var storage: [1024]u8 = undefined;
    const bytes = try encodedFrame(&storage, message_type, expected_json);

    var header: [frame.header_len]u8 = undefined;
    frame.encodeHeader(.{
        .message_type = message_type,
        .payload_len = @intCast(expected_json.len),
    }, &header);
    try testing.expectEqualSlices(u8, &header, bytes[0..frame.header_len]);
    try testing.expectEqualSlices(u8, expected_json, bytes[frame.header_len..]);

    for (0..bytes.len + 1) |split| {
        var reader: decoder.Decoder = .init(limits.control_json_max);
        defer reader.deinit(gpa);
        var first: []const u8 = bytes[0..split];
        const maybe = try reader.next(gpa, &first);
        if (split == bytes.len) {
            const got = maybe orelse return error.MissingFrame;
            defer got.deinit(gpa);
            try testing.expectEqual(message_type, got.header.message_type);
            try testing.expectEqualSlices(u8, expected_json, got.payload);
            continue;
        }
        try testing.expectEqual(@as(?decoder.Frame, null), maybe);
        if (split != 0) try testing.expect(reader.inFrame());

        var rest: []const u8 = bytes[split..];
        const got = (try reader.next(gpa, &rest)) orelse return error.MissingFrame;
        defer got.deinit(gpa);
        try testing.expectEqual(@as(usize, 0), rest.len);
        try testing.expectEqual(message_type, got.header.message_type);
        try testing.expectEqualSlices(u8, expected_json, got.payload);
    }
}

test "hello encodes an exact wire vector and decodes at every byte boundary" {
    const offer: handshake.HelloOffer = .{
        .min_version = 0,
        .max_version = 3,
        .client_kind = .app,
        .engine_build_id = "libghostty-vt-1.0.2",
    };
    const payload = try handshake.encodeHello(gpa, &offer);
    defer gpa.free(payload);
    try testing.expectEqualStrings(hello_json, payload);
    try expectEveryCut(.hello, hello_json);

    const hello = try handshake.decodeHello(gpa, payloadFrame(.hello, payload));
    defer hello.deinit();
    try testing.expectEqual(@as(u32, 0), hello.min_version);
    try testing.expectEqual(@as(u32, 3), hello.max_version);
    try testing.expectEqual(handshake.ClientKind.app, hello.client_kind);
    try testing.expectEqualStrings("libghostty-vt-1.0.2", hello.engine_build_id);
}

test "welcome encodes an exact wire vector and decodes at every byte boundary" {
    const welcome: handshake.Welcome = .{
        .daemon_id = daemon_id,
        .engine_build_id = "libghostty-vt-1.0.2",
    };
    const payload = try handshake.encodeWelcome(gpa, &welcome);
    defer gpa.free(payload);
    try testing.expectEqualStrings(welcome_json, payload);
    try expectEveryCut(.welcome, welcome_json);

    const offer: handshake.HelloOffer = .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = .cli,
        .engine_build_id = "libghostty-vt-1.0.2",
    };
    const hello_payload = try handshake.encodeHello(gpa, &offer);
    defer gpa.free(hello_payload);
    const hello = try handshake.decodeHello(gpa, payloadFrame(.hello, hello_payload));
    defer hello.deinit();

    const decoded = try handshake.decodeWelcome(gpa, payloadFrame(.welcome, payload));
    defer decoded.deinit();
    try testing.expectEqual(@as(u32, 0), try handshake.validateWelcome(&hello, &decoded));
    try testing.expectEqual(daemon_id, decoded.daemon_id);
    try testing.expectEqualStrings("libghostty-vt-1.0.2", decoded.engine_build_id);
    try testing.expectEqual(handshake.Limits{}, decoded.limits);
}

test "both peers complete the handshake and agree on the engine" {
    const offer: handshake.HelloOffer = .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = .app,
        .engine_build_id = "engine-a",
    };
    const hello_payload = try handshake.encodeHello(gpa, &offer);
    defer gpa.free(hello_payload);
    const hello = try handshake.decodeHello(gpa, payloadFrame(.hello, hello_payload));
    defer hello.deinit();

    try testing.expectEqual(@as(u32, 0), try handshake.selectVersion(&hello));
    try testing.expect(handshake.engineMatches(&hello, "engine-a"));

    const welcome: handshake.Welcome = .{
        .daemon_id = daemon_id,
        .engine_build_id = "engine-a",
    };
    const welcome_payload = try handshake.encodeWelcome(gpa, &welcome);
    defer gpa.free(welcome_payload);
    const decoded = try handshake.decodeWelcome(gpa, payloadFrame(.welcome, welcome_payload));
    defer decoded.deinit();
    try testing.expectEqual(@as(u32, 0), try handshake.validateWelcome(&hello, &decoded));
    try testing.expect(handshake.enginesEqual(decoded.engine_build_id, "engine-a"));
}

test "older and newer version spans select only a common version" {
    const cases = [_]struct { min: u32, max: u32, selected: ?u32 }{
        .{ .min = 0, .max = 0, .selected = 0 },
        .{ .min = 0, .max = 7, .selected = 0 },
        .{ .min = 1, .max = 3, .selected = null },
        .{ .min = 1, .max = std.math.maxInt(u32), .selected = null },
    };
    for (cases) |example| {
        const payload = try std.fmt.allocPrint(gpa,
            \\{{"min_version":{d},"max_version":{d},"client_kind":"cli","engine_build_id":"engine-a"}}
        , .{ example.min, example.max });
        defer gpa.free(payload);
        const hello = try handshake.decodeHello(gpa, payloadFrame(.hello, payload));
        defer hello.deinit();
        if (example.selected) |selected| {
            try testing.expectEqual(selected, try handshake.selectVersion(&hello));
        } else {
            try testing.expectError(handshake.Error.MissingCommonVersion, handshake.selectVersion(&hello));
        }
    }

    const reversed = "{\"min_version\":4,\"max_version\":3,\"client_kind\":\"cli\",\"engine_build_id\":\"engine-a\"}";
    try testing.expectError(handshake.Error.InvalidHandshake, handshake.decodeHello(gpa, payloadFrame(.hello, reversed)));
}

fn makeWelcome(allocator: std.mem.Allocator, selected: u32) !handshake.DecodedWelcome {
    const payload = try std.fmt.allocPrint(allocator,
        \\{{"version":{d},"daemon_id":"0123456789abcdeffedcba9876543210","engine_build_id":"engine-a","limits":{s}}}
    , .{ selected, limits_json });
    defer allocator.free(payload);
    return handshake.decodeWelcome(allocator, payloadFrame(.welcome, payload));
}

test "a welcome must select the highest common version" {
    const offer: handshake.HelloOffer = .{
        .min_version = 0,
        .max_version = 2,
        .client_kind = .cli,
        .engine_build_id = "engine-a",
    };
    const hello_payload = try handshake.encodeHello(gpa, &offer);
    defer gpa.free(hello_payload);
    const hello = try handshake.decodeHello(gpa, payloadFrame(.hello, hello_payload));
    defer hello.deinit();

    const accepted = try makeWelcome(gpa, 0);
    defer accepted.deinit();
    try testing.expectEqual(@as(u32, 0), try handshake.validateWelcome(&hello, &accepted));

    const unsupported = try makeWelcome(gpa, 1);
    defer unsupported.deinit();
    try testing.expectError(handshake.Error.UnsupportedSelection, handshake.validateWelcome(&hello, &unsupported));
}

test "a mismatched engine keeps control but forbids the terminal stream" {
    const payload = try std.fmt.allocPrint(gpa,
        \\{{"min_version":0,"max_version":0,"client_kind":"app","engine_build_id":"engine-b"}}
    , .{});
    defer gpa.free(payload);
    const hello = try handshake.decodeHello(gpa, payloadFrame(.hello, payload));
    defer hello.deinit();
    try testing.expectEqual(@as(u32, 0), try handshake.selectVersion(&hello));
    try testing.expect(!handshake.engineMatches(&hello, "engine-a"));

    const request = "{\"request_id\":0,\"method\":\"pane.read\",\"params\":{\"pane_id\":\"00000000000000000000000000000004\",\"source\":\"screen\"}}";
    const decoded = try control.decodeRequest(gpa, control.v0, payloadFrame(.request, request));
    defer decoded.deinit();
    try testing.expectEqual(control.Method.@"pane.read", decoded.outcome.call.method);

    const welcome = try std.fmt.allocPrint(gpa,
        \\{{"version":0,"daemon_id":"0123456789abcdeffedcba9876543210","engine_build_id":"engine-a","limits":{s}}}
    , .{limits_json});
    defer gpa.free(welcome);
    const decoded_welcome = try handshake.decodeWelcome(gpa, payloadFrame(.welcome, welcome));
    defer decoded_welcome.deinit();
    try testing.expect(!handshake.enginesEqual(decoded_welcome.engine_build_id, hello.engine_build_id));
}

test "engine ids enforce the alphabet, length and UTF-8 rules" {
    try testing.expect(handshake.validEngineId("a"));
    try testing.expect(handshake.validEngineId("AZaz09._:+-"));
    try testing.expect(!handshake.validEngineId(""));
    try testing.expect(!handshake.validEngineId("space id"));
    try testing.expect(!handshake.validEngineId("slash/id"));
    try testing.expect(!handshake.validEngineId("engine\n"));
    try testing.expect(!handshake.validEngineId("caf\u{e9}"));
    try testing.expect(!handshake.validEngineId("emoji-\u{1f600}"));

    const at_limit: [128]u8 = @splat('a');
    try testing.expect(handshake.validEngineId(&at_limit));
    const too_long: [129]u8 = @splat('a');
    try testing.expect(!handshake.validEngineId(&too_long));

    const oversized = try std.fmt.allocPrint(gpa,
        \\{{"min_version":0,"max_version":0,"client_kind":"app","engine_build_id":"{s}"}}
    , .{too_long[0..]});
    defer gpa.free(oversized);
    try testing.expectError(handshake.Error.InvalidHandshake, handshake.decodeHello(gpa, payloadFrame(.hello, oversized)));

    // A raw invalid UTF-8 byte fails during JSON parsing, before EngineId validation.
    const invalid_utf8 = "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"\xff\"}";
    try testing.expectError(error.InvalidJson, handshake.decodeHello(gpa, payloadFrame(.hello, invalid_utf8)));
}

test "hello rejects missing, mistyped and duplicate required fields" {
    const cases = [_][]const u8{
        "{}",
        "{\"min_version\":0}",
        "{\"min_version\":1,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"wire\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":0,\"max_version\":0,\"client_kind\":null,\"engine_build_id\":\"x\"}",
        "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"\"}",
        "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":7}",
        "{\"min_version\":\"0\",\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":-1,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":0,\"max_version\":1.0,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":0,\"max_version\":4294967296,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
    };
    for (cases) |payload| {
        try testing.expectError(handshake.Error.InvalidHandshake, handshake.decodeHello(gpa, payloadFrame(.hello, payload)));
    }

    const duplicate = "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\",\"min_version\":1}";
    try testing.expectError(error.DuplicateKey, handshake.decodeHello(gpa, payloadFrame(.hello, duplicate)));

    const extra = "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\",\"future\":{\"a\":1}}";
    const accepted = try handshake.decodeHello(gpa, payloadFrame(.hello, extra));
    defer accepted.deinit();

    try testing.expectError(handshake.Error.NotHello, handshake.decodeHello(gpa, payloadFrame(.welcome, "{}")));

    var bad_header = payloadFrame(.hello, hello_json);
    bad_header.header.stream_id = 1;
    try testing.expectError(handshake.Error.InvalidHeader, handshake.decodeHello(gpa, bad_header));
    bad_header = payloadFrame(.hello, hello_json);
    bad_header.header.sequence = 1;
    try testing.expectError(handshake.Error.InvalidHeader, handshake.decodeHello(gpa, bad_header));
    bad_header = payloadFrame(.hello, hello_json);
    bad_header.header.payload_len -= 1;
    try testing.expectError(handshake.Error.NotHello, handshake.decodeHello(gpa, bad_header));
}

fn replaceOnce(allocator: std.mem.Allocator, source: []const u8, needle: []const u8, replacement: []const u8) ![]u8 {
    const index = std.mem.indexOf(u8, source, needle) orelse return error.NotFound;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, source[0..index]);
    try out.appendSlice(allocator, replacement);
    try out.appendSlice(allocator, source[index + needle.len ..]);
    return out.toOwnedSlice(allocator);
}

fn welcomeWithLimits(allocator: std.mem.Allocator, advertised: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator,
        \\{{"version":0,"daemon_id":"0123456789abcdeffedcba9876543210","engine_build_id":"libghostty-vt-1.0.2","limits":{s}}}
    , .{advertised});
}

test "welcome rejects missing fields, bad daemon ids and invalid limits" {
    const cases = [_][]const u8{
        "{}",
        "{\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":0,\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"engine_build_id\":\"x\"}",
        "{\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"engine_build_id\":\"x\",\"limits\":[]}",
        "{\"version\":0,\"daemon_id\":\"00000000000000000000000000000000\",\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":0,\"daemon_id\":\"0123456789ABCDEFFEDCBA9876543210\",\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba987654321\",\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba987654321z\",\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"engine_build_id\":\"bad id\",\"limits\":" ++ limits_json ++ "}",
        "{\"version\":\"0\",\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}",
    };
    for (cases) |payload| {
        try testing.expectError(handshake.Error.InvalidHandshake, handshake.decodeWelcome(gpa, payloadFrame(.welcome, payload)));
    }

    try testing.expectError(handshake.Error.NotWelcome, handshake.decodeWelcome(gpa, payloadFrame(.hello, "{}")));

    const invalid_limits = [_]struct { needle: []const u8, replacement: []const u8 }{
        .{ .needle = ",\"clients\":64", .replacement = "" },
        .{ .needle = "\"clients\":64", .replacement = "\"clients\":0" },
        .{ .needle = "\"control_json_depth\":16", .replacement = "\"control_json_depth\":17" },
        .{ .needle = "\"frame_payload_bytes\":1048576", .replacement = "\"frame_payload_bytes\":1048577" },
        .{ .needle = "\"queued_bytes_per_stream\":4194304", .replacement = "\"queued_bytes_per_stream\":16777217" },
        .{ .needle = "\"snapshot_chunk_bytes\":65536", .replacement = "\"snapshot_chunk_bytes\":1048577" },
        .{ .needle = "\"snapshot_bytes\":536870912", .replacement = "\"snapshot_bytes\":1024" },
    };
    for (invalid_limits) |example| {
        const advertised = try replaceOnce(gpa, limits_json, example.needle, example.replacement);
        defer gpa.free(advertised);
        const payload = try welcomeWithLimits(gpa, advertised);
        defer gpa.free(payload);
        try testing.expectError(handshake.Error.InvalidHandshake, handshake.decodeWelcome(gpa, payloadFrame(.welcome, payload)));
    }

    const duplicate = "{\"version\":0,\"version\":0,\"daemon_id\":\"0123456789abcdeffedcba9876543210\",\"engine_build_id\":\"x\",\"limits\":" ++ limits_json ++ "}";
    try testing.expectError(error.DuplicateKey, handshake.decodeWelcome(gpa, payloadFrame(.welcome, duplicate)));

    var bad_header = payloadFrame(.welcome, welcome_json);
    bad_header.header.stream_id = 1;
    try testing.expectError(handshake.Error.InvalidHeader, handshake.decodeWelcome(gpa, bad_header));
    bad_header = payloadFrame(.welcome, welcome_json);
    bad_header.header.sequence = 1;
    try testing.expectError(handshake.Error.InvalidHeader, handshake.decodeWelcome(gpa, bad_header));
    bad_header = payloadFrame(.welcome, welcome_json);
    bad_header.header.payload_len -= 1;
    try testing.expectError(handshake.Error.NotWelcome, handshake.decodeWelcome(gpa, bad_header));
}

test "encoding rejects an invalid engine, interval, id and limits without allocating a payload" {
    const bad_engine: handshake.HelloOffer = .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = .app,
        .engine_build_id = "bad id",
    };
    try testing.expectError(handshake.Error.InvalidHandshake, handshake.encodeHello(gpa, &bad_engine));

    const reversed: handshake.HelloOffer = .{
        .min_version = 1,
        .max_version = 0,
        .client_kind = .app,
        .engine_build_id = "engine-a",
    };
    try testing.expectError(handshake.Error.InvalidHandshake, handshake.encodeHello(gpa, &reversed));

    try testing.expectError(handshake.Error.InvalidHandshake, handshake.encodeWelcome(gpa, &.{
        .daemon_id = @splat(0),
        .engine_build_id = "engine-a",
    }));
    try testing.expectError(handshake.Error.InvalidHandshake, handshake.encodeWelcome(gpa, &.{
        .daemon_id = daemon_id,
        .engine_build_id = "bad id",
    }));
    try testing.expectError(handshake.Error.InvalidHandshake, handshake.encodeWelcome(gpa, &.{
        .daemon_id = daemon_id,
        .engine_build_id = "engine-a",
        .limits = .{ .control_json_depth = 17 },
    }));
    try testing.expectError(handshake.Error.UnsupportedSelection, handshake.encodeWelcome(gpa, &.{
        .version = 1,
        .daemon_id = daemon_id,
        .engine_build_id = "engine-a",
    }));
}

fn roundTripHello(allocator: std.mem.Allocator) !void {
    const offer: handshake.HelloOffer = .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = .app,
        .engine_build_id = "engine-a",
    };
    const payload = try handshake.encodeHello(allocator, &offer);
    defer allocator.free(payload);
    const hello = try handshake.decodeHello(allocator, payloadFrame(.hello, payload));
    hello.deinit();
}

fn roundTripWelcome(allocator: std.mem.Allocator) !void {
    const welcome: handshake.Welcome = .{
        .daemon_id = daemon_id,
        .engine_build_id = "engine-a",
    };
    const payload = try handshake.encodeWelcome(allocator, &welcome);
    defer allocator.free(payload);
    const decoded = try handshake.decodeWelcome(allocator, payloadFrame(.welcome, payload));
    decoded.deinit();
}

test "handshake encode and decode release every partial allocation" {
    try testing.checkAllAllocationFailures(gpa, roundTripHello, .{});
    try testing.checkAllAllocationFailures(gpa, roundTripWelcome, .{});
}
