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

fn parseAndRelease(allocator: std.mem.Allocator, payload: []const u8) !void {
    const parsed = try parseObject(allocator, payload);
    defer parsed.deinit();
    try testing.expect(parsed.value == .object);
}

test "control JSON releases partial objects on allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, parseAndRelease, .{
        "{\"example\":[1,{\"escaped\":\"\\u0061\"},true],\"revision\":18446744073709551615}",
    });
}

test "control JSON seeded mutations round-trip accepted objects" {
    const seeds = [_][]const u8{
        "{}",
        "{\"label\":\"sample\",\"values\":[1,true,null]}",
        "{\"\\u0061\":{\"b\":\"\\uD83D\\uDE03\"},\"c\":18446744073709551615}",
    };
    const alphabet = "{[]},:\"\\ 0129abcdeftruefalse";
    var prng = std.Random.DefaultPrng.init(0x646156696e636933);
    const random = prng.random();
    for (0..2048) |_| {
        const seed = seeds[random.uintLessThan(usize, seeds.len)];
        var bytes: [96]u8 = undefined;
        @memcpy(bytes[0..seed.len], seed);
        const len = if (random.boolean()) seed.len else random.uintAtMost(usize, seed.len);
        for (0..random.uintAtMost(u8, 3)) |_| {
            if (len == 0) break;
            bytes[random.uintLessThan(usize, len)] = alphabet[random.uintLessThan(usize, alphabet.len)];
        }
        const parsed = parseObject(testing.allocator, bytes[0..len]) catch |err| switch (err) {
            error.InvalidJson, error.DuplicateKey, error.ExpectedObject => continue,
            else => return err,
        };
        defer parsed.deinit();
        const encoded = try std.json.Stringify.valueAlloc(testing.allocator, parsed.value, .{});
        defer testing.allocator.free(encoded);
        try parseAndRelease(testing.allocator, encoded);
    }
}
