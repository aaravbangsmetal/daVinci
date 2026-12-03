//! Scripting command payloads: `pane.send`, `pane.read` and `pane.wait`.
//!
//! These helpers keep the wire shape in one place so `send`, `read` and
//! `wait` build exactly the control objects docs/protocol.md defines. The
//! daemon owns pane lookups, text formatting and wait timing.

const std = @import("std");
const protocol = @import("protocol");
const key = @import("key.zig");

pub const Source = enum { screen, history };
pub const WaitKind = enum { exit, text, prompt };

pub const Send = union(enum) {
    text: []const u8,
    key: key.Event,
};

pub const Read = struct {
    source: Source = .screen,
    limit_bytes: ?u32 = null,
};

pub const Wait = struct {
    kind: WaitKind,
    text: ?[]const u8 = null,
    timeout_ms: u32,
};

pub const ExitKind = enum { exit, signal };

pub const ExitStatus = struct {
    kind: ExitKind,
    code: i32,
};

pub const WaitOutcome = struct {
    matched: bool,
    exit: ?ExitStatus = null,
};

pub const ReadResult = struct {
    text: []const u8,
    truncated: bool,
};

pub const default_wait_timeout_ms: u32 = 30 * std.time.ms_per_s;

pub fn parseSource(text: []const u8) ?Source {
    return std.meta.stringToEnum(Source, text);
}

pub fn parseWaitKind(text: []const u8) ?WaitKind {
    return std.meta.stringToEnum(WaitKind, text);
}

/// `pane.send` takes exactly one of `text` and `key`.
pub fn sendParams(
    allocator: std.mem.Allocator,
    pane_id: []const u8,
    value: Send,
) std.mem.Allocator.Error![]u8 {
    const Params = struct {
        pane_id: []const u8,
        text: ?[]const u8 = null,
        key: ?Key = null,

        const Key = struct {
            action: u8,
            flags: u8,
            mods: u16,
            consumed_mods: u16,
            key: u32,
            unshifted: u32,
            text: ?[]const u8 = null,
        };
    };

    return switch (value) {
        .text => |text| std.json.Stringify.valueAlloc(allocator, Params{
            .pane_id = pane_id,
            .text = text,
        }, .{ .emit_null_optional_fields = false }),
        .key => |event| std.json.Stringify.valueAlloc(allocator, Params{
            .pane_id = pane_id,
            .key = .{
                .action = event.action,
                .flags = event.flags,
                .mods = event.mods,
                .consumed_mods = event.consumed_mods,
                .key = event.key,
                .unshifted = event.unshifted,
                .text = if (event.text_len == 0) null else event.text(),
            },
        }, .{ .emit_null_optional_fields = false }),
    };
}

pub fn readParams(
    allocator: std.mem.Allocator,
    pane_id: []const u8,
    value: Read,
) std.mem.Allocator.Error![]u8 {
    const Params = struct {
        pane_id: []const u8,
        source: []const u8,
        limit_bytes: ?u32 = null,
    };
    return std.json.Stringify.valueAlloc(allocator, Params{
        .pane_id = pane_id,
        .source = @tagName(value.source),
        .limit_bytes = value.limit_bytes,
    }, .{ .emit_null_optional_fields = false });
}

pub fn waitParams(
    allocator: std.mem.Allocator,
    pane_id: []const u8,
    value: Wait,
) std.mem.Allocator.Error![]u8 {
    const Params = struct {
        pane_id: []const u8,
        kind: []const u8,
        text: ?[]const u8 = null,
        timeout_ms: u32,
    };
    return std.json.Stringify.valueAlloc(allocator, Params{
        .pane_id = pane_id,
        .kind = @tagName(value.kind),
        .text = value.text,
        .timeout_ms = value.timeout_ms,
    }, .{ .emit_null_optional_fields = false });
}

/// Validate the decoded success object for `pane.read`.
pub fn readResult(result: protocol.control.Object) ?ReadResult {
    const text = result.get("text") orelse return null;
    const truncated = result.get("truncated") orelse return null;
    if (text != .string or truncated != .bool) return null;
    return .{ .text = text.string, .truncated = truncated.bool };
}

/// Validate the decoded success object for `pane.wait`.
pub fn waitResult(result: protocol.control.Object, kind: WaitKind) ?WaitOutcome {
    const matched = result.get("matched") orelse return null;
    if (matched != .bool) return null;

    const exit_value = result.get("exit");
    if (exit_value == null) return .{ .matched = matched.bool };
    if (kind != .exit) return null;
    if (exit_value.? != .object) return null;

    const status = exit_value.?.object;
    const exit_kind = status.get("kind") orelse return null;
    const code = status.get("code") orelse return null;
    if (exit_kind != .string) return null;
    const parsed_kind = std.meta.stringToEnum(ExitKind, exit_kind.string) orelse return null;
    return .{
        .matched = matched.bool,
        .exit = .{ .kind = parsed_kind, .code = readInt(i32, code) orelse return null },
    };
}

pub fn readInt(comptime T: type, value: std.json.Value) ?T {
    if (value != .number_string) return null;
    const token = value.number_string;
    if (token.len == 0) return null;
    if (@typeInfo(T).int.signedness == .unsigned) {
        if (!std.ascii.isDigit(token[0])) return null;
    } else {
        if (token[0] == '-') {
            if (token.len == 1) return null;
        } else if (!std.ascii.isDigit(token[0])) return null;
    }
    return std.fmt.parseInt(T, token, 10) catch null;
}

const testing = std.testing;

fn parseObject(allocator: std.mem.Allocator, json: []const u8) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, allocator, json, .{ .parse_numbers = false });
}

test "send text and key produce exactly one payload field" {
    const text = try sendParams(testing.allocator, "00000000000000000000000000000001", .{ .text = "hi\n" });
    defer testing.allocator.free(text);
    {
        const parsed = try parseObject(testing.allocator, text);
        defer parsed.deinit();
        const object = parsed.value.object;
        try testing.expectEqualStrings("00000000000000000000000000000001", object.get("pane_id").?.string);
        try testing.expectEqualStrings("hi\n", object.get("text").?.string);
        try testing.expect(object.get("key") == null);
    }

    const event = try key.parse("C-c");
    const encoded = try sendParams(testing.allocator, "00000000000000000000000000000001", .{ .key = event });
    defer testing.allocator.free(encoded);
    {
        const parsed = try parseObject(testing.allocator, encoded);
        defer parsed.deinit();
        const object = parsed.value.object;
        try testing.expect(object.get("text") == null);
        const value = object.get("key").?.object;
        try testing.expectEqual(@as(u8, key.action_press), @as(u8, @intCast(readInt(u8, value.get("action").?).?)));
        try testing.expectEqual(key.mod_ctrl, readInt(u16, value.get("mods").?).?);
        try testing.expectEqual(@as(u32, 22), readInt(u32, value.get("key").?).?);
        try testing.expectEqualStrings("c", value.get("text").?.string);
    }
}

test "send uses protocol validation for both variants" {
    const text = try sendParams(testing.allocator, "00000000000000000000000000000001", .{ .text = "x" });
    defer testing.allocator.free(text);
    const event = try key.parse("Enter");
    const encoded = try sendParams(testing.allocator, "00000000000000000000000000000001", .{ .key = event });
    defer testing.allocator.free(encoded);

    for ([_][]const u8{ text, encoded }) |params| {
        const request = try std.fmt.allocPrint(
            testing.allocator,
            "{{\"request_id\":0,\"method\":\"pane.send\",\"params\":{s}}}",
            .{params},
        );
        defer testing.allocator.free(request);
        var storage: [2048]u8 = undefined;
        const bytes = try protocol.encode(&storage, .{ .message_type = .request, .payload = request });
        var decoder = protocol.Decoder.init(protocol.limits.control_json_max);
        defer decoder.deinit(testing.allocator);
        var rest: []const u8 = bytes;
        const frame = (try decoder.next(testing.allocator, &rest)).?;
        defer frame.deinit(testing.allocator);
        const decoded = try protocol.control.decodeRequest(testing.allocator, 0, frame);
        defer decoded.deinit();
        try testing.expect(decoded.outcome == .call);
    }
}

test "read and wait params match the documented shape" {
    const read = try readParams(testing.allocator, "00000000000000000000000000000002", .{ .source = .history, .limit_bytes = 8 });
    defer testing.allocator.free(read);
    {
        const parsed = try parseObject(testing.allocator, read);
        defer parsed.deinit();
        const object = parsed.value.object;
        try testing.expectEqualStrings("history", object.get("source").?.string);
        try testing.expectEqual(@as(u32, 8), readInt(u32, object.get("limit_bytes").?).?);
    }

    const wait = try waitParams(testing.allocator, "00000000000000000000000000000003", .{
        .kind = .text,
        .text = "ready",
        .timeout_ms = 250,
    });
    defer testing.allocator.free(wait);
    {
        const parsed = try parseObject(testing.allocator, wait);
        defer parsed.deinit();
        const object = parsed.value.object;
        try testing.expectEqualStrings("text", object.get("kind").?.string);
        try testing.expectEqualStrings("ready", object.get("text").?.string);
        try testing.expectEqual(@as(u32, 250), readInt(u32, object.get("timeout_ms").?).?);
    }
}

test "wait and read results are checked against the requested kind" {
    const read_json = try parseObject(testing.allocator, "{\"text\":\"sample\",\"truncated\":true}");
    defer read_json.deinit();
    const read = readResult(read_json.value.object).?;
    try testing.expectEqualStrings("sample", read.text);
    try testing.expect(read.truncated);

    const exit_json = try parseObject(testing.allocator, "{\"matched\":true,\"exit\":{\"kind\":\"signal\",\"code\":15}}");
    defer exit_json.deinit();
    const exit = waitResult(exit_json.value.object, .exit).?;
    try testing.expect(exit.matched);
    try testing.expectEqual(ExitKind.signal, exit.exit.?.kind);
    try testing.expectEqual(@as(i32, 15), exit.exit.?.code);

    const text_json = try parseObject(testing.allocator, "{\"matched\":false}");
    defer text_json.deinit();
    const text = waitResult(text_json.value.object, .text).?;
    try testing.expect(!text.matched);
    try testing.expect(text.exit == null);

    // An exit object is only valid for an exit wait.
    try testing.expect(waitResult(exit_json.value.object, .prompt) == null);
    try testing.expect(waitResult(text_json.value.object, .exit) != null);
}
