const std = @import("std");
const app_mod = @import("app.zig");
const attach = @import("attach.zig");
const id = @import("id.zig");
const test_support = @import("test-support.zig");

const testing = std.testing;
const view: attach.ViewSize = .{ .cols = 40, .rows = 12, .cell_w = 8, .cell_h = 16 };
const pane: u128 = 0xaaaabbbbccccddddeeeeffff00001111;
const stream: u64 = 3;
const epoch: u32 = 7;

fn sleepMs(ms: u64) void {
    const request: std.c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = std.c.nanosleep(&request, null);
}

fn makeScript(allocator: std.mem.Allocator, content: []const u8) ![]u8 {
    const snapshot = try test_support.makeSnapshot(allocator, view, content);
    defer allocator.free(snapshot);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try test_support.appendWelcome(&list, allocator);
    try test_support.appendAttachResponse(&list, allocator, 0, stream, epoch);
    try test_support.appendSnapshot(&list, allocator, view, stream, 0, epoch, snapshot);
    return list.toOwnedSlice(allocator);
}

fn readText(conn: *@import("connection.zig").Connection, allocator: std.mem.Allocator) ![]u8 {
    const mirror = conn.mirror() orelse return error.NoMirror;
    return mirror.formatText(allocator, .{ .format = .plain_unwrapped, .max_bytes = 1 << 20 });
}

test "two machines can use the same daemon-local stream ID" {
    const first_script = try makeScript(testing.allocator, "first\r\n");
    defer testing.allocator.free(first_script);
    const second_script = try makeScript(testing.allocator, "second\r\n");
    defer testing.allocator.free(second_script);

    const first_peer = try test_support.Memory.init(testing.allocator);
    defer first_peer.deinit();
    try first_peer.push(first_script);
    first_peer.setEof(false);
    const second_peer = try test_support.Memory.init(testing.allocator);
    defer second_peer.deinit();
    try second_peer.push(second_script);
    second_peer.setEof(false);

    var app: app_mod.App = .init(testing.allocator, .{});
    defer app.deinit();

    const first_machine: id.MachineId = 1;
    const second_machine: id.MachineId = 2;
    _ = try app.add(.{
        .machine = first_machine,
        .transport = first_peer.transport(),
        .attach = .{ .pane_id = pane, .view_size = view },
    });
    _ = try app.add(.{
        .machine = second_machine,
        .transport = second_peer.transport(),
        .attach = .{ .pane_id = pane, .view_size = view },
    });

    for (0..3) |_| try app.step(0);

    try testing.expect(app.findStream(.{ .machine = first_machine, .id = stream }) != null);
    try testing.expect(app.findStream(.{ .machine = second_machine, .id = stream }) != null);
    try testing.expect(app.findStream(.{ .machine = first_machine, .id = 99 }) == null);

    const first_text = try readText(app.find(first_machine).?, testing.allocator);
    defer testing.allocator.free(first_text);
    const second_text = try readText(app.find(second_machine).?, testing.allocator);
    defer testing.allocator.free(second_text);
    try testing.expect(std.mem.indexOf(u8, first_text, "first") != null);
    try testing.expect(std.mem.indexOf(u8, second_text, "second") != null);
    try testing.expect(std.mem.indexOf(u8, first_text, "second") == null);
}

test "a machine cannot be added twice" {
    const script = try makeScript(testing.allocator, "x\r\n");
    defer testing.allocator.free(script);
    const first = try test_support.Memory.init(testing.allocator);
    defer first.deinit();
    try first.push(script);
    first.setEof(false);
    const second = try test_support.Memory.init(testing.allocator);
    defer second.deinit();
    try second.push(script);
    second.setEof(false);

    var app: app_mod.App = .init(testing.allocator, .{});
    defer app.deinit();
    _ = try app.add(.{ .machine = 7, .transport = first.transport() });
    try testing.expectError(error.DuplicateMachine, app.add(.{ .machine = 7, .transport = second.transport() }));
}

test "the app's one thread drives a connection to a ready mirror" {
    const script = try makeScript(testing.allocator, "thread\r\n");
    defer testing.allocator.free(script);
    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script);
    peer.setEof(false);

    var app: app_mod.App = .init(testing.allocator, .{});
    defer app.deinit();
    const conn = try app.add(.{
        .machine = 11,
        .transport = peer.transport(),
        .attach = .{ .pane_id = pane, .view_size = view },
    });
    try app.start();
    sleepMs(200);
    app.stop();
    try testing.expect(!app.thread_failed);

    var ready: usize = 0;
    while (conn.takeEvent()) |event| switch (event) {
        .mirror_ready => ready += 1,
        else => {},
    };
    try testing.expect(ready >= 1);
    const actual = try readText(conn, testing.allocator);
    defer testing.allocator.free(actual);
    try testing.expect(std.mem.indexOf(u8, actual, "thread") != null);
}
