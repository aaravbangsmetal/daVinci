const std = @import("std");
const model = @import("model");
const decode = @import("decode.zig");
const snapshot = @import("snapshot.zig");
const testing = std.testing;
const Allocator = std.mem.Allocator;

fn allowAll(_: ?*const anyopaque, _: model.Id) bool {
    return true;
}

fn denyAll(_: ?*const anyopaque, _: model.Id) bool {
    return false;
}

fn allowNoneWithContext(context: ?*const anyopaque, _: model.Id) bool {
    const allow = @as(*const bool, @ptrCast(@alignCast(context orelse return false)));
    return allow.*;
}

fn findFirstSplitId(node: *model.Node) ?model.Id {
    return switch (node.body) {
        .split => node.id,
        .pane => null,
    };
}

fn buildState(gpa: Allocator, random: std.Random) !model.State {
    var state = model.State.init(gpa, random);
    errdefer state.deinit();

    _ = try state.apply(.{ .create_window = .{
        .title = "Work",
        .tab_title = "shell",
        .pane = .{ .cwd = "/tmp" },
    } });
    const window = state.windows.items[0];
    const tab = window.tabs.items[0];
    const root_pane = tab.root.id;
    _ = try state.apply(.{ .split_pane = .{
        .pane = root_pane,
        .direction = .right,
        .new_pane = .{ .cwd = "/var", .content = .{ .browser = "https://example.com/a" } },
    } });
    const split_id = findFirstSplitId(tab.root).?;
    _ = try state.apply(.{ .set_ratio = .{ .split = split_id, .ratio = 0.37 } });
    _ = try state.apply(.{ .rename_window = .{ .window = window.id, .title = "Work 2" } });
    _ = try state.apply(.{ .rename_tab = .{ .tab = tab.id, .title = "main" } });
    _ = try state.apply(.{ .set_pane_title = .{ .pane = root_pane, .title = "editor" } });
    _ = try state.apply(.{ .set_pane_cwd = .{ .pane = root_pane, .cwd = "/Users/example/project" } });
    _ = try state.apply(.{ .set_pane_url = .{
        .pane = tab.root.body.split.second.id,
        .url = "https://example.com/b?x=1",
    } });

    _ = try state.apply(.{ .create_window = .{
        .title = "Other",
        .tab_title = "one",
        .pane = .{ .cwd = "/", .content = .{ .browser = "https://example.org/" } },
    } });
    const second = state.windows.items[1];
    _ = try state.apply(.{ .new_tab = .{
        .window = second.id,
        .title = "two",
        .pane = .{ .cwd = "/etc" },
    } });
    _ = try state.apply(.{ .set_zoom = .{ .tab = second.tabs.items[1].id, .zoomed = true } });
    return state;
}

fn capture(gpa: Allocator, state: *const model.State, allow: bool) !snapshot.Snapshot {
    return snapshot.Snapshot.capture(gpa, state, .{
        .context = @ptrCast(&allow),
        .allows = allowNoneWithContext,
    });
}

fn roundTrip(gpa: Allocator, bytes: []const u8) ![]u8 {
    var prng = std.Random.DefaultPrng.init(99);
    var restored = try decode.decode(gpa, prng.random(), bytes);
    defer restored.state.deinit();
    try testing.expect(!restored.migrated);
    try testing.expectEqual(@as(u64, 0), restored.state.revision);
    var again = try snapshot.Snapshot.capture(gpa, &restored.state, .{ .allows = allowAll });
    defer again.deinit();
    return again.encode(gpa);
}

fn replaceAll(gpa: Allocator, input: []const u8, needle: []const u8, replacement: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var rest = input;
    while (std.mem.indexOf(u8, rest, needle)) |at| {
        try out.appendSlice(gpa, rest[0..at]);
        try out.appendSlice(gpa, replacement);
        rest = rest[at + needle.len ..];
    }
    try out.appendSlice(gpa, rest);
    return out.toOwnedSlice(gpa);
}

fn freeOwned(gpa: Allocator, bytes: []u8) void {
    gpa.free(bytes);
}

test "snapshot round trip preserves the live layout" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(7);
    var state = try buildState(gpa, prng.random());
    defer state.deinit();

    var saved = try capture(gpa, &state, true);
    defer saved.deinit();
    const bytes = try saved.encode(gpa);
    defer gpa.free(bytes);

    const second = try roundTrip(gpa, bytes);
    defer freeOwned(gpa, second);
    try testing.expectEqualStrings(bytes, second);
}

test "version 0 migration drops zoomed and sets it false" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(11);
    var state = try buildState(gpa, prng.random());
    defer state.deinit();
    var saved = try capture(gpa, &state, true);
    defer saved.deinit();
    const v1 = try saved.encode(gpa);
    defer gpa.free(v1);

    const without_false = try replaceAll(gpa, v1, "\"zoomed\":false,", "");
    defer gpa.free(without_false);
    const ommitted = try replaceAll(gpa, without_false, "\"zoomed\":true,", "");
    defer gpa.free(ommitted);
    const v0 = try replaceAll(gpa, ommitted, "\"version\":1", "\"version\":0");
    defer gpa.free(v0);
    try testing.expect(!std.mem.eql(u8, v1, v0));

    var restored = try decode.decode(gpa, prng.random(), v0);
    defer restored.state.deinit();
    try testing.expect(restored.migrated);

    const first_tab = restored.state.windows.items[0].tabs.items[0];
    try testing.expect(!first_tab.zoomed);
    const second_tab = restored.state.windows.items[1].tabs.items[1];
    try testing.expect(!second_tab.zoomed);
}

test "reads the committed version 0 fixture" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(23);
    var restored = try decode.decode(gpa, prng.random(), @embedFile("fixtures/v0-layout.json"));
    defer restored.state.deinit();
    try testing.expect(restored.migrated);
    try testing.expectEqual(@as(usize, 1), restored.state.windows.items.len);
    const tab = restored.state.windows.items[0].tabs.items[0];
    try testing.expect(!tab.zoomed);
    try testing.expectEqual(@as(usize, 2), model.countPanes(tab.root));
    try testing.expectEqual(model.Id.fromInt(4), tab.focus);
}

test "unknown version is unsupported, not corrupt" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(1);
    var state = try buildState(gpa, prng.random());
    defer state.deinit();
    var saved = try capture(gpa, &state, true);
    defer saved.deinit();
    const v1 = try saved.encode(gpa);
    defer gpa.free(v1);
    const v2 = try replaceAll(gpa, v1, "\"version\":1", "\"version\":2");
    defer gpa.free(v2);
    try testing.expectError(error.UnsupportedVersion, decode.decode(gpa, prng.random(), v2));
}

test "private browser URLs are redacted to null and restore empty" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(3);
    var state = try buildState(gpa, prng.random());
    defer state.deinit();
    var saved = try capture(gpa, &state, false);
    defer saved.deinit();
    const bytes = try saved.encode(gpa);
    defer gpa.free(bytes);
    try testing.expect(std.mem.indexOf(u8, bytes, "https://example.com/b") == null);
    try testing.expect(std.mem.indexOf(u8, bytes, "\"url\":null") != null);

    var restored = try decode.decode(gpa, prng.random(), bytes);
    defer restored.state.deinit();
    var again = try capture(gpa, &restored.state, true);
    defer again.deinit();
    const second = try again.encode(gpa);
    defer gpa.free(second);
    try testing.expect(std.mem.indexOf(u8, second, "\"url\":null") != null);
}

test "rejects malformed envelopes and bad fields" {
    const valid =
        \\{"version":1,"windows":[{"id":"00000000000000000000000000000001","title":"w","active":"00000000000000000000000000000002","tabs":[{"id":"00000000000000000000000000000002","title":"t","focus":"00000000000000000000000000000003","zoomed":false,"nodes":[{"id":"00000000000000000000000000000003","pane":{"kind":"terminal","title":"p","cwd":"/","url":null}}]}]}]}
    ;
    var prng = std.Random.DefaultPrng.init(5);
    var restored = try decode.decode(testing.allocator, prng.random(), valid);
    restored.state.deinit();

    const cases = [_][]const u8{
        "",
        "{",
        "{}",
        "[]",
        \\{"version":1}
        ,
        \\{"version":1,"windows":[],"extra":0}
        ,
        \\{"version":1,"windows":[{"id":"00000000000000000000000000000001","title":"w","active":"00000000000000000000000000000002","tabs":[]}]}
        ,
        // duplicate key
        \\{"version":1,"version":1,"windows":[]}
        ,
        // trailing value
        \\{"version":1,"windows":[]}{}
        ,
        // zero ID
        \\{"version":1,"windows":[{"id":"00000000000000000000000000000000","title":"w","active":"00000000000000000000000000000002","tabs":[{"id":"00000000000000000000000000000002","title":"t","focus":"00000000000000000000000000000003","zoomed":false,"nodes":[{"id":"00000000000000000000000000000003","pane":{"kind":"terminal","title":"p","cwd":"/","url":null}}]}]}]}
        ,
        // focus is not a pane
        \\{"version":1,"windows":[{"id":"00000000000000000000000000000001","title":"w","active":"00000000000000000000000000000002","tabs":[{"id":"00000000000000000000000000000002","title":"t","focus":"ffffffffffffffffffffffffffffffff","zoomed":false,"nodes":[{"id":"00000000000000000000000000000003","pane":{"kind":"terminal","title":"p","cwd":"/","url":null}}]}]}]}
        ,
        // terminal URL must be null
        \\{"version":1,"windows":[{"id":"00000000000000000000000000000001","title":"w","active":"00000000000000000000000000000002","tabs":[{"id":"00000000000000000000000000000002","title":"t","focus":"00000000000000000000000000000003","zoomed":false,"nodes":[{"id":"00000000000000000000000000000003","pane":{"kind":"terminal","title":"p","cwd":"/","url":"https://x"}}]}]}]}
        ,
        // ratio out of range
        \\{"version":1,"windows":[{"id":"00000000000000000000000000000001","title":"w","active":"00000000000000000000000000000002","tabs":[{"id":"00000000000000000000000000000002","title":"t","focus":"00000000000000000000000000000003","zoomed":false,"nodes":[{"id":"00000000000000000000000000000004","split":{"axis":"horizontal","ratio":1.5}},{"id":"00000000000000000000000000000003","pane":{"kind":"terminal","title":"p","cwd":"/","url":null}},{"id":"00000000000000000000000000000005","pane":{"kind":"terminal","title":"q","cwd":"/","url":null}}]}]}]}
        ,
        // zoom on a pane
        \\{"version":1,"windows":[{"id":"00000000000000000000000000000001","title":"w","active":"00000000000000000000000000000002","tabs":[{"id":"00000000000000000000000000000002","title":"t","focus":"00000000000000000000000000000003","zoomed":true,"nodes":[{"id":"00000000000000000000000000000003","pane":{"kind":"terminal","title":"p","cwd":"/","url":null}}]}]}]}
        ,
        // depth over ten
        \\{"version":1,"windows":[[[[[[[[[[0]]]]]]]]]]}
        ,
        // invalid UTF-8 in a required string
        "{\"version\":1,\"windows\":[{\"id\":\"00000000000000000000000000000001\",\"title\":\"\xff\",\"active\":\"00000000000000000000000000000002\",\"tabs\":[]}]}",
    };
    for (cases) |case| {
        try testing.expectError(error.Corrupt, decode.decode(testing.allocator, prng.random(), case));
    }
}

test "rejects an oversized input before reading it" {
    const gpa = testing.allocator;
    const huge = try gpa.alloc(u8, snapshot.max_file_bytes + 1);
    defer gpa.free(huge);
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.Corrupt, decode.decode(gpa, prng.random(), huge));
}

test "rejects an excessive token count before materializing" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"version\":1,\"windows\":[0");
    for (0..16_400) |_| try out.appendSlice(gpa, ",0");
    try out.appendSlice(gpa, "]}");
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.Corrupt, decode.decode(gpa, prng.random(), out.items));
}

fn decodeOnce(gpa: Allocator, bytes: []const u8) !void {
    var prng = std.Random.DefaultPrng.init(13);
    var restored = try decode.decode(gpa, prng.random(), bytes);
    defer restored.state.deinit();
}

test "decode frees every partial allocation" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(17);
    var state = try buildState(gpa, prng.random());
    defer state.deinit();
    var saved = try capture(gpa, &state, true);
    defer saved.deinit();
    const bytes = try saved.encode(gpa);
    defer gpa.free(bytes);
    try testing.checkAllAllocationFailures(gpa, decodeOnce, .{bytes});
}

test "snapshot capture frees every partial allocation" {
    try testing.checkAllAllocationFailures(testing.allocator, captureOnce, .{});
}

fn captureOnce(gpa: Allocator) !void {
    var prng = std.Random.DefaultPrng.init(19);
    var state = try buildState(gpa, prng.random());
    defer state.deinit();
    var saved = try capture(gpa, &state, true);
    saved.deinit();
}
