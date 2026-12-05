//! End-to-end CLI tests: real argument parsing, real control frames and a
//! scripted in-memory daemon. Each command has a success and a failure case.

const std = @import("std");
const protocol = @import("protocol");
const run_mod = @import("run.zig");
const commands = @import("commands.zig");
const connection = @import("connection.zig");
const Fake = @import("test-server.zig");
const run_many = @import("run-many.zig");

const testing = std.testing;

var attached_pane: ?u128 = null;
var attach_exit: u8 = 0;

fn fakeAttach(_: ?*anyopaque, _: std.mem.Allocator, pane_id: u128) u8 {
    attached_pane = pane_id;
    return attach_exit;
}

const status_ok =
    \\{"daemon_id":"00000000000000000000000000000001","revision":7}
;

const create_ok =
    \\{"window_id":"11111111111111111111111111111111","tab_id":"22222222222222222222222222222222","pane_id":"33333333333333333333333333333333","revision":8}
;

const list_one =
    \\{"revision":7,"windows":[{"window_id":"11111111111111111111111111111111","title":"work","tabs":[{"tab_id":"22222222222222222222222222222222","panes":[{"pane_id":"33333333333333333333333333333333","kind":"terminal"}]}]}]}
;

const list_empty =
    \\{"revision":1,"windows":[]}
;

const list_two_panes =
    \\{"revision":7,"windows":[{"window_id":"11111111111111111111111111111111","title":"work","tabs":[{"tab_id":"22222222222222222222222222222222","panes":[{"pane_id":"33333333333333333333333333333333","kind":"terminal"},{"pane_id":"3aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","kind":"terminal"}]}]}]}
;

const list_page_one =
    \\{"revision":7,"windows":[{"window_id":"11111111111111111111111111111111","title":"work","tabs":[{"tab_id":"22222222222222222222222222222222","panes":[{"pane_id":"33333333333333333333333333333333","kind":"terminal"}]}]}],"next_offset":1}
;

const list_page_two =
    \\{"revision":7,"windows":[{"window_id":"55555555555555555555555555555555","title":"more","tabs":[{"tab_id":"66666666666666666666666666666666","panes":[{"pane_id":"77777777777777777777777777777777","kind":"terminal"}]}]}]}
;

const split_ok =
    \\{"pane_id":"44444444444444444444444444444444","revision":9}
;

const undo_ok =
    \\{"restored_id":"33333333333333333333333333333333","kind":"pane","revision":9}
;

const close_ok =
    \\{"revision":9}
;

const stop_ok = "{}";

const Outcome = struct {
    code: u8,
    out: []u8,
    err: []u8,

    fn deinit(self: Outcome, allocator: std.mem.Allocator) void {
        allocator.free(self.out);
        allocator.free(self.err);
    }
};

fn runWith(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    script: *Fake.Script,
    welcome: ?[]const u8,
) !Outcome {
    return runWithOpenPane(allocator, argv, script, welcome, null);
}

fn runWithOpenPane(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    script: *Fake.Script,
    welcome: ?[]const u8,
    open_pane: ?[]const u8,
) !Outcome {
    var fake = Fake.Fake.init(allocator, script);
    defer fake.deinit();
    if (welcome) |value| fake.welcome = value;
    attached_pane = null;
    attach_exit = script.attach_exit;

    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(allocator);
    defer err.deinit();

    const code = run_mod.run(allocator, argv, .{
        .connector = fake.connector(),
        .io = std.testing.io,
        .attach_runner = .{ .run = fakeAttach },
        .open_pane = open_pane,
    }, &out.writer, &err.writer);
    return .{
        .code = code,
        .out = try allocator.dupe(u8, out.written()),
        .err = try allocator.dupe(u8, err.written()),
    };
}

fn timeoutConnect(context: *anyopaque, allocator: std.mem.Allocator, timeout_ms: u64) connection.Error!connection.Stream {
    _ = context;
    _ = allocator;
    _ = timeout_ms;
    return error.Timeout;
}

test "help is one screen and does not connect" {
    var script: Fake.Script = .{ .steps = &.{} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{"davinci"}, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "Usage: davinci") != null);
    try testing.expectEqual(@as(usize, 0), script.calls.items.len);
}

test "version prints the compiled identity without connecting" {
    var script: Fake.Script = .{ .steps = &.{} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "version", "--json" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "\"version\"") != null);
    try testing.expect(std.mem.indexOf(u8, result.out, "\"build\"") != null);
    try testing.expectEqual(@as(usize, 0), script.calls.items.len);
}

test "doctor does not connect to the daemon" {
    var script: Fake.Script = .{ .steps = &.{} };
    defer script.deinit(testing.allocator);
    const result = try runWith(
        testing.allocator,
        &.{ "davinci", "doctor", "--app", "/nonexistent/davinci.app" },
        &script,
        null,
    );
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_error, result.code);
    try testing.expect(std.mem.indexOf(u8, result.err, "doctor") != null);
    try testing.expectEqual(@as(usize, 0), script.calls.items.len);
}

test "new creates a window" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.create", .reply = .{ .result = create_ok } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "new", "--title", "work" }, &script, null);
    defer result.deinit(testing.allocator);

    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "11111111111111111111111111111111") != null);
    try testing.expectEqual(@as(usize, 1), script.calls.items.len);
    try testing.expectEqual(protocol.control.Method.@"window.create", script.calls.items[0]);
}

test "new --json prints the result object" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.create", .reply = .{ .result = create_ok } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "new", "--json" }, &script, null);
    defer result.deinit(testing.allocator);

    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "\"pane_id\":\"33333333333333333333333333333333\"") != null);
}

test "new failure maps invalid_params to usage" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.create", .reply = .{ .failure = .{ .code = "invalid_params", .message = "bad title" } } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "new", "--title", "x" }, &script, null);
    defer result.deinit(testing.allocator);

    try testing.expectEqual(commands.exit_usage, result.code);
    try testing.expect(std.mem.indexOf(u8, result.err, "invalid_params") != null);
}

test "ls prints a tree and json" {
    var tree: Fake.Script = .{ .steps = &.{.{ .method = .@"window.list", .reply = .{ .result = list_one } }} };
    defer tree.deinit(testing.allocator);
    const human = try runWith(testing.allocator, &.{ "davinci", "ls" }, &tree, null);
    defer human.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, human.code);
    try testing.expect(std.mem.indexOf(u8, human.out, "work") != null);
    try testing.expect(std.mem.indexOf(u8, human.out, "terminal") != null);
    try testing.expect(std.mem.indexOf(u8, human.out, "11111111") != null);

    var json: Fake.Script = .{ .steps = &.{.{ .method = .@"window.list", .reply = .{ .result = list_one } }} };
    defer json.deinit(testing.allocator);
    const machine = try runWith(testing.allocator, &.{ "davinci", "ls", "--json" }, &json, null);
    defer machine.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, machine.code);
    try testing.expect(std.mem.indexOf(u8, machine.out, "\"revision\":7") != null);
    try testing.expect(std.mem.indexOf(u8, machine.out, "\"windows\":[") != null);
}

test "ls paginates and an empty list is valid" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_page_one } },
        .{ .method = .@"window.list", .reply = .{ .result = list_page_two } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "ls" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqual(@as(usize, 2), script.calls.items.len);
    try testing.expect(std.mem.indexOf(u8, result.out, "work") != null);
    try testing.expect(std.mem.indexOf(u8, result.out, "more") != null);

    var empty: Fake.Script = .{ .steps = &.{.{ .method = .@"window.list", .reply = .{ .result = list_empty } }} };
    defer empty.deinit(testing.allocator);
    const none = try runWith(testing.allocator, &.{ "davinci", "ls", "--json" }, &empty, null);
    defer none.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, none.code);
    try testing.expectEqualStrings("{\"revision\":1,\"windows\":[]}\n", none.out);
}

test "ls failure is an error" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.list", .reply = .{ .failure = .{ .code = "internal", .message = "boom" } } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "ls" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_error, result.code);
    try testing.expect(std.mem.indexOf(u8, result.err, "internal") != null);
}

test "attach resolves a short prefix and hands it to the stream" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "attach", "3333" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqual(
        @as(?u128, 0x33333333333333333333333333333333),
        attached_pane,
    );
    try testing.expectEqual(@as(usize, 1), script.calls.items.len);
}

test "attach reports an unknown prefix as not found" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.list", .reply = .{ .result = list_one } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "attach", "ffff" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_not_found, result.code);
    try testing.expectEqual(@as(usize, 1), script.calls.items.len);
}

test "attach returns the stream's exit code" {
    var script: Fake.Script = .{
        .steps = &.{.{ .method = .@"window.list", .reply = .{ .result = list_one } }},
        .attach_exit = commands.exit_not_found,
    };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "attach", "3333" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_not_found, result.code);
}

test "split resolves a pane and prints the new one" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.split", .reply = .{ .result = split_ok } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "split", "3333", "down" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "new pane 44444444444444444444444444444444") != null);
    try testing.expectEqual(protocol.control.Method.@"pane.split", script.calls.items[1]);
}

test "split rejects an ambiguous prefix as usage" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.list", .reply = .{ .result = list_two_panes } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "split", "3" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_usage, result.code);
    try testing.expect(std.mem.indexOf(u8, result.err, "more than one") != null);
}

test "split failure maps a daemon error" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.split", .reply = .{ .failure = .{ .code = "limit_exceeded", .message = "too deep" } } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "split", "3333" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_error, result.code);
}

test "close uses the observed revision" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.close", .reply = .{ .result = close_ok } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "close", "3333" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "closed pane 33333333333333333333333333333333") != null);
    try testing.expectEqual(protocol.control.Method.@"pane.close", script.calls.items[1]);
}

test "close a window and a revision conflict" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"window.close", .reply = .{ .result = close_ok } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "close", "--window", "1111" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);

    var conflict: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.close", .reply = .{ .failure = .{ .code = "revision_conflict", .message = "stale" } } },
    } };
    defer conflict.deinit(testing.allocator);
    const stale = try runWith(testing.allocator, &.{ "davinci", "close", "3333" }, &conflict, null);
    defer stale.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_error, stale.code);
}

test "undo emits the restored kind" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"pane.undo", .reply = .{ .result = undo_ok } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "undo" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "restored pane 33333333333333333333333333333333") != null);
}

test "undo failure maps not_found" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"pane.undo", .reply = .{ .failure = .{ .code = "not_found", .message = "nothing" } } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "undo" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_not_found, result.code);
}

test "open creates a browser window" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.create", .reply = .{ .result = create_ok } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "open", "http://localhost:3000" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqual(protocol.control.Method.@"window.create", script.calls.items[0]);
}

test "open splits beside the pane named by DAVINCI_PANE" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"pane.split", .reply = .{ .result = split_ok } }} };
    defer script.deinit(testing.allocator);
    const pane = "33333333333333333333333333333333";
    const result = try runWithOpenPane(
        testing.allocator,
        &.{ "davinci", "open", "http://localhost:3000" },
        &script,
        null,
        pane,
    );
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqual(@as(usize, 1), script.calls.items.len);
    try testing.expectEqual(protocol.control.Method.@"pane.split", script.calls.items[0]);
    try testing.expect(std.mem.indexOf(
        u8,
        result.out,
        "new pane 44444444444444444444444444444444",
    ) != null);
}

test "open beside --json prints the split result" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"pane.split", .reply = .{ .result = split_ok } }} };
    defer script.deinit(testing.allocator);
    const pane = "33333333333333333333333333333333";
    const result = try runWithOpenPane(
        testing.allocator,
        &.{ "davinci", "open", "http://localhost:3000", "--json" },
        &script,
        null,
        pane,
    );
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(
        u8,
        result.out,
        "\"pane_id\":\"44444444444444444444444444444444\"",
    ) != null);
    try testing.expect(std.mem.indexOf(u8, result.out, "new pane") == null);
}

test "open falls back to a window when DAVINCI_PANE is not a full ID" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.create", .reply = .{ .result = create_ok } }} };
    defer script.deinit(testing.allocator);
    const result = try runWithOpenPane(
        testing.allocator,
        &.{ "davinci", "open", "http://localhost:3000" },
        &script,
        null,
        "not-a-pane-id",
    );
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqual(protocol.control.Method.@"window.create", script.calls.items[0]);
}

test "open with an explicit title still creates a window" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.create", .reply = .{ .result = create_ok } }} };
    defer script.deinit(testing.allocator);
    const pane = "33333333333333333333333333333333";
    const result = try runWithOpenPane(
        testing.allocator,
        &.{ "davinci", "open", "http://localhost:3000", "--title", "docs" },
        &script,
        null,
        pane,
    );
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqual(protocol.control.Method.@"window.create", script.calls.items[0]);
}

test "open beside maps a stale pane to not_found" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"pane.split", .reply = .{
        .failure = .{ .code = "not_found", .message = "gone" },
    } }} };
    defer script.deinit(testing.allocator);
    const pane = "33333333333333333333333333333333";
    const result = try runWithOpenPane(
        testing.allocator,
        &.{ "davinci", "open", "http://localhost:3000" },
        &script,
        null,
        pane,
    );
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_not_found, result.code);
}

test "open failure maps invalid_params" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"window.create", .reply = .{ .failure = .{ .code = "invalid_params", .message = "bad url" } } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "open", "http://localhost" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_usage, result.code);
}

test "status prints the daemon and revision" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"server.status", .reply = .{ .result = status_ok } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "status" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "00000000000000000000000000000001") != null);
    try testing.expect(std.mem.indexOf(u8, result.out, "revision 7") != null);
}

test "status failure maps a daemon error" {
    var script: Fake.Script = .{ .steps = &.{.{ .method = .@"server.status", .reply = .{ .failure = .{ .code = "internal", .message = "boom" } } }} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "status" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_error, result.code);
}

test "stop reads status then stops that daemon" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"server.status", .reply = .{ .result = status_ok } },
        .{ .method = .@"server.stop", .reply = .{ .result = stop_ok } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "stop" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expect(std.mem.indexOf(u8, result.out, "stopped daemon 00000000000000000000000000000001") != null);
    try testing.expectEqual(protocol.control.Method.@"server.stop", script.calls.items[1]);
}

test "stop failure maps a daemon error" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"server.status", .reply = .{ .result = status_ok } },
        .{ .method = .@"server.stop", .reply = .{ .failure = .{ .code = "unsupported", .message = "no" } } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "stop" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_error, result.code);
}

test "a connection timeout is exit 4" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();

    const code = run_mod.run(testing.allocator, &.{ "davinci", "status" }, .{
        .connector = .{ .ctx = undefined, .connectFn = timeoutConnect },
        .io = testing.io,
        .timeout_ms = 10,
    }, &out.writer, &err.writer);
    try testing.expectEqual(commands.exit_timeout, code);
    try testing.expect(std.mem.indexOf(u8, err.written(), "timed out") != null);
}

test "a rejected handshake is exit 1" {
    var script: Fake.Script = .{ .steps = &.{} };
    defer script.deinit(testing.allocator);
    const result = try runWith(
        testing.allocator,
        &.{ "davinci", "status" },
        &script,
        "{\"version\":0,\"daemon_id\":\"00000000000000000000000000000000\",\"engine_build_id\":\"x\",\"limits\":{}}",
    );
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_error, result.code);
    try testing.expect(std.mem.indexOf(u8, result.err, "handshake") != null);
}

test "usage errors do not connect" {
    var script: Fake.Script = .{ .steps = &.{} };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "wat" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_usage, result.code);
    try testing.expectEqual(@as(usize, 0), script.calls.items.len);
}

const send_ok = "{}";

const read_ok =
    \\{"text":"hello\nworld","truncated":false}
;

const read_truncated =
    \\{"text":"sample","truncated":true}
;

const wait_exit_ok =
    \\{"matched":true,"exit":{"kind":"exit","code":3}}
;

const wait_prompt_ok =
    \\{"matched":true}
;

const wait_timeout = "{\"matched\":false}";

test "send writes literal text and a key through pane.send" {
    var literal: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.send", .reply = .{ .result = send_ok } },
    } };
    defer literal.deinit(testing.allocator);
    const text = try runWith(testing.allocator, &.{ "davinci", "send", "3333", "echo hi\n" }, &literal, null);
    defer text.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, text.code);
    try testing.expectEqual(@as(usize, 2), literal.calls.items.len);
    try testing.expectEqual(protocol.control.Method.@"pane.send", literal.calls.items[1]);

    var chord: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.send", .reply = .{ .result = send_ok } },
    } };
    defer chord.deinit(testing.allocator);
    const key = try runWith(testing.allocator, &.{ "davinci", "send", "--key", "C-c", "3333" }, &chord, null);
    defer key.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, key.code);
}

test "send failure maps not_found to exit 3" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.send", .reply = .{ .failure = .{ .code = "not_found", .message = "Pane not found." } } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "send", "3333", "x" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_not_found, result.code);
}

test "read writes the returned text and json" {
    var plain: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.read", .reply = .{ .result = read_ok } },
    } };
    defer plain.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "read", "3333", "--screen" }, &plain, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqualStrings("hello\nworld", result.out);

    var machine: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.read", .reply = .{ .result = read_truncated } },
    } };
    defer machine.deinit(testing.allocator);
    const json = try runWith(testing.allocator, &.{ "davinci", "read", "3333", "--history", "--limit", "8", "--json" }, &machine, null);
    defer json.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, json.code);
    try testing.expect(std.mem.indexOf(u8, json.out, "\"truncated\":true") != null);
    try testing.expect(std.mem.indexOf(u8, json.out, "\"text\":\"sample\"") != null);
}

test "read reports truncation without changing exit code" {
    var script: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.read", .reply = .{ .result = read_truncated } },
    } };
    defer script.deinit(testing.allocator);
    const result = try runWith(testing.allocator, &.{ "davinci", "read", "3333" }, &script, null);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, result.code);
    try testing.expectEqualStrings("sample", result.out);
    try testing.expect(std.mem.indexOf(u8, result.err, "truncated") != null);
}

test "wait matches exit, text and prompt, and times out with exit 4" {
    var exit: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.wait", .reply = .{ .result = wait_exit_ok } },
    } };
    defer exit.deinit(testing.allocator);
    const exited = try runWith(testing.allocator, &.{ "davinci", "wait", "3333", "--exit", "--timeout", "5" }, &exit, null);
    defer exited.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, exited.code);
    try testing.expectEqualStrings("exit 3\n", exited.out);

    var prompt: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.wait", .reply = .{ .result = wait_prompt_ok } },
    } };
    defer prompt.deinit(testing.allocator);
    const ready = try runWith(testing.allocator, &.{ "davinci", "wait", "3333", "--prompt", "--json" }, &prompt, null);
    defer ready.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_ok, ready.code);
    try testing.expect(std.mem.indexOf(u8, ready.out, "\"matched\":true") != null);

    var timeout: Fake.Script = .{ .steps = &.{
        .{ .method = .@"window.list", .reply = .{ .result = list_one } },
        .{ .method = .@"pane.wait", .reply = .{ .result = wait_timeout } },
    } };
    defer timeout.deinit(testing.allocator);
    const late = try runWith(testing.allocator, &.{ "davinci", "wait", "3333", "--text", "never", "--timeout", "0" }, &timeout, null);
    defer late.deinit(testing.allocator);
    try testing.expectEqual(commands.exit_timeout, late.code);
    try testing.expect(std.mem.indexOf(u8, late.err, "timed out") != null);
}

test "scripting usage failures never connect" {
    var script: Fake.Script = .{ .steps = &.{} };
    defer script.deinit(testing.allocator);
    for ([_][]const []const u8{
        &.{ "davinci", "send", "3333" },
        &.{ "davinci", "send", "3333", "--key", "NotAKey" },
        &.{ "davinci", "wait", "3333" },
        &.{ "davinci", "read", "3333", "--limit", "x" },
    }) |argv| {
        const result = try runWith(testing.allocator, argv, &script, null);
        defer result.deinit(testing.allocator);
        try testing.expectEqual(commands.exit_usage, result.code);
    }
    try testing.expectEqual(@as(usize, 0), script.calls.items.len);
}

test "run dispatches every target and reflects a partial failure" {
    const FakeRunner = struct {
        fn run(
            context: *anyopaque,
            allocator: std.mem.Allocator,
            host: []const u8,
            _: []const []const u8,
            _: u32,
            _: *std.atomic.Value(bool),
        ) run_many.HostOutcome {
            const seen: *std.ArrayList([]const u8) = @ptrCast(@alignCast(context));
            seen.append(allocator, host) catch {};
            const output = std.fmt.allocPrint(allocator, "{s} ran\n", .{host}) catch &.{};
            return .{
                .output = output,
                .exit_code = if (std.mem.eql(u8, host, "b")) 9 else 0,
            };
        }
    };
    var seen: std.ArrayList([]const u8) = .empty;
    defer seen.deinit(testing.allocator);
    var script: Fake.Script = .{ .steps = &.{} };
    defer script.deinit(testing.allocator);
    var fake = Fake.Fake.init(testing.allocator, &script);
    defer fake.deinit();

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();

    const code = run_mod.run(testing.allocator, &.{ "davinci", "run", "--on", "a,b", "--jobs", "1", "--", "true" }, .{
        .connector = fake.connector(),
        .io = testing.io,
        .host_runner = .{ .context = &seen, .runFn = FakeRunner.run },
    }, &out.writer, &err.writer);
    try testing.expectEqual(commands.exit_error, code);
    try testing.expectEqual(@as(usize, 2), seen.items.len);
    try testing.expect(std.mem.indexOf(u8, out.written(), "a: exit 0") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "b: exit 9") != null);
    try testing.expect(std.mem.indexOf(u8, err.written(), "1 of 2 targets failed") != null);
    try testing.expectEqual(@as(usize, 0), script.calls.items.len);
}
