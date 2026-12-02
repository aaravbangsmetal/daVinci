//! Bounded JSON parsing shared by control message schemas.

const std = @import("std");
const limits = @import("limits.zig");

pub const Error = error{
    PayloadTooLarge,
    NestingTooDeep,
    InvalidJson,
    DuplicateKey,
    ExpectedObject,
    OutOfMemory,
};

/// The result owns its strings and numbers, so the frame can be released.
pub fn parseObject(allocator: std.mem.Allocator, payload: []const u8) Error!std.json.Parsed(std.json.Value) {
    if (payload.len > limits.control_json_max) return error.PayloadTooLarge;
    try checkObjectDepth(payload);

    // Dynamic parsing checks decoded keys even inside fields a schema ignores.
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, payload, .{
        .duplicate_field_behavior = .@"error",
        .parse_numbers = false,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.DuplicateField => return error.DuplicateKey,
        else => return error.InvalidJson,
    };
    return parsed;
}

fn checkObjectDepth(payload: []const u8) Error!void {
    // A scanner only needs a bit per container. Reserve room to see one
    // beyond the limit plus the standard library's allocation rounding.
    var scratch: [std.atomic.cache_line + limits.control_json_depth_max]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&scratch);
    var scanner = std.json.Scanner.initCompleteInput(fixed.allocator(), payload);
    defer scanner.deinit();
    try scanner.ensureTotalStackCapacity(limits.control_json_depth_max + 1);

    if (try nextToken(&scanner) != .object_begin) return error.ExpectedObject;
    while (try nextToken(&scanner) != .end_of_document) {
        if (scanner.stackHeight() > limits.control_json_depth_max) return error.NestingTooDeep;
    }
}

fn nextToken(scanner: *std.json.Scanner) Error!std.json.Token {
    return scanner.next() catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidJson,
    };
}

const testing = std.testing;

test "control JSON owns decoded values and preserves full-width number tokens" {
    var payload = "{\"name\":\"hello\",\"revision\":18446744073709551615}".*;
    const parsed = try parseObject(testing.allocator, &payload);
    defer parsed.deinit();
    @memset(&payload, 0);
    try testing.expectEqualStrings("hello", parsed.value.object.get("name").?.string);
    try testing.expectEqualStrings("18446744073709551615", parsed.value.object.get("revision").?.number_string);
}

test "duplicate control keys fail in the envelope and in nested extensions" {
    for ([_][]const u8{
        "{\"a\":1,\"a\":2}",
        "{\"extra\":[{\"a\":1,\"\\u0061\":2}]}",
    }) |payload| {
        try testing.expectError(error.DuplicateKey, parseObject(testing.allocator, payload));
    }
    const distinct = try parseObject(testing.allocator, "{\"a\":1,\"extra\":[{\"a\":2},{\"a\":3}]}");
    defer distinct.deinit();
}

test "control JSON rejects malformed, partial and non-object input" {
    for ([_][]const u8{
        "",
        "{\"example\":",
        "{}{}",
        "{\"example\":\"\xff\"}",
        "{\"example\":\"\\uD800\"}",
    }) |payload| {
        try testing.expectError(error.InvalidJson, parseObject(testing.allocator, payload));
    }
    try testing.expectError(error.ExpectedObject, parseObject(testing.allocator, "[]"));
}

test "control JSON checks size and container depth before heap allocation" {
    const payload = try testing.allocator.alloc(u8, limits.control_json_max + 1);
    defer testing.allocator.free(payload);
    @memset(payload, ' ');
    @memcpy(payload[0..2], "{}");
    const at_limit = try parseObject(testing.allocator, payload[0..limits.control_json_max]);
    defer at_limit.deinit();

    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    try testing.expectError(error.PayloadTooLarge, parseObject(fixed.allocator(), payload));
    const open = "{\"extra\":";
    const nesting: [limits.control_json_depth_max - 1]u8 = @splat('[');
    const closing: [limits.control_json_depth_max - 1]u8 = @splat(']');
    const deepest = try parseObject(testing.allocator, open ++ nesting ++ closing ++ "}");
    defer deepest.deinit();
    try testing.expectError(error.NestingTooDeep, parseObject(fixed.allocator(), open ++ nesting ++ "[ 0 ]" ++ closing ++ "}"));
}
