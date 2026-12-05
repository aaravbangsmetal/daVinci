const std = @import("std");
const core = @import("client.zig");
const abi = @import("abi.zig");
const attach = @import("attach.zig");
const test_support = @import("test-support.zig");

const testing = std.testing;
const view: attach.ViewSize = .{ .cols = 16, .rows = 2, .cell_w = 8, .cell_h = 16 };
const stream_id: u64 = 3;
const epoch: u32 = 7;

fn buildScript(allocator: std.mem.Allocator) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try test_support.appendWelcome(&list, allocator);
    try test_support.appendAttachResponse(&list, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(allocator, view, "hello");
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&list, allocator, view, stream_id, 0, epoch, snapshot);
    try test_support.appendOutput(&list, allocator, stream_id, 1, " world");
    return list.toOwnedSlice(allocator);
}

fn buildHyperlinkScript(allocator: std.mem.Allocator) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try test_support.appendWelcome(&list, allocator);
    try test_support.appendAttachResponse(&list, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(allocator, view, "hello");
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&list, allocator, view, stream_id, 0, epoch, snapshot);
    try test_support.appendOutput(
        &list,
        allocator,
        stream_id,
        1,
        "\r\x1b[2K\x1b]8;;https://true.example/path\x1b\\spoof\x1b]8;;\x1b\\",
    );
    return list.toOwnedSlice(allocator);
}

fn buildRestoredHyperlinkScript(allocator: std.mem.Allocator) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try test_support.appendWelcome(&list, allocator);
    try test_support.appendAttachResponse(&list, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(
        allocator,
        view,
        "\x1b]8;;https://restored.example/\x1b\\spoof\x1b]8;;\x1b\\",
    );
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&list, allocator, view, stream_id, 0, epoch, snapshot);
    return list.toOwnedSlice(allocator);
}

fn pane(id: u8) [16]u8 {
    var value: [16]u8 = @splat(0);
    value[15] = id;
    return value;
}

fn requested() abi.ViewSize {
    return .{
        .size = @sizeOf(abi.ViewSize),
        .cols = view.cols,
        .rows = view.rows,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    };
}

fn resizedRequest() abi.ViewSize {
    return .{
        .size = @sizeOf(abi.ViewSize),
        .cols = 20,
        .rows = 4,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    };
}

fn releaseFrame(frame: *core.Frame, allocator: std.mem.Allocator) void {
    frame.deinit();
    allocator.destroy(frame);
}

fn waitForMirror(client: *core.Client) !void {
    for (0..200) |_| {
        try client.app.step(0);
        if (client.connection.?.mirror() != null) return;
    }
    return error.MirrorTimeout;
}

test "the C ABI attaches through P6.1 and copies a frame" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 1,
        .transport = memory.transport(),
    });

    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try testing.expect(handle != 0);
    try waitForMirror(client);

    const frame = try client.acquireFrame(handle, allocator);
    defer releaseFrame(frame, allocator);
    try testing.expectEqual(@as(usize, @sizeOf(abi.Frame)), frame.abi.size);
    try testing.expectEqual(@as(u32, 'h'), frame.abi.cells[0].text);
    try testing.expectEqual(@as(u32, 'w'), frame.abi.cells[6].text);
    try testing.expectEqual(@as(u32, view.cols), frame.abi.cols);
    try testing.expect(frame.abi.sequence > 0);

    try client.sendText(handle, "x");
    try client.setViewSize(handle, requested());
    try client.detach(handle);
    try testing.expectError(error.NotFound, client.acquireFrame(handle, allocator));
}

test "a changed view size reattaches so the daemon sees it" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 1,
        .transport = memory.transport(),
    });

    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try waitForMirror(client);
    memory.clearWritten();

    // The live attach is replaced by a fresh pane.attach carrying the new
    // size. The test peer never answers it, so only the request is checked.
    try client.setViewSize(handle, resizedRequest());
    try client.app.step(0);
    const written = memory.written();
    try testing.expect(std.mem.indexOf(u8, written, "\"pane.attach\"") != null);
    try testing.expect(std.mem.indexOf(u8, written, "\"cols\":20") != null);
    try testing.expect(std.mem.indexOf(u8, written, "\"rows\":4") != null);
}

test "hyperlink queries return the OSC 8 target, not the visible text" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildHyperlinkScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 3,
        .transport = memory.transport(),
    });
    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try waitForMirror(client);

    var found: ?[]u8 = null;
    for (0..200) |_| {
        try client.app.step(0);
        const candidate = try client.hyperlinkUri(handle, allocator, 0, 0);
        if (candidate) |bytes| {
            found = bytes;
            break;
        }
    }
    defer if (found) |bytes| allocator.free(bytes);
    try testing.expect(found != null);
    try testing.expectEqualStrings("https://true.example/path", found.?);

    const missing = try client.hyperlinkUri(handle, allocator, view.cols - 1, 0);
    defer if (missing) |bytes| allocator.free(bytes);
    try testing.expect(missing == null);
}

test "restoring a snapshot keeps an explicit hyperlink target" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildRestoredHyperlinkScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 4,
        .transport = memory.transport(),
    });
    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try waitForMirror(client);

    const uri = try client.hyperlinkUri(handle, allocator, 0, 0);
    defer if (uri) |bytes| allocator.free(bytes);
    try testing.expect(uri != null);
    try testing.expectEqualStrings("https://restored.example/", uri.?);
}

test "the C ABI reports a missing connection and a bad view size" {
    const client = try core.Client.init(testing.allocator, null);
    defer client.deinit();
    try testing.expectError(
        error.NotConnected,
        client.attach(std.mem.readInt(u128, &pane(1), .big), requested()),
    );

    var invalid = requested();
    invalid.cols = 1;
    try testing.expectError(
        error.InvalidArgument,
        core.viewSize(invalid),
    );
}

const Stepper = struct {
    app: *@import("app.zig").App,
    running: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),

    fn run(self: Stepper) void {
        while (self.running.load(.acquire)) {
            self.app.step(0) catch {
                self.failed.store(true, .release);
                return;
            };
        }
    }
};

test "thread sanitizer stress: steps and frame copies share a mirror" {
    const allocator = std.heap.c_allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 2,
        .transport = memory.transport(),
    });
    const handle = try client.attach(std.mem.readInt(u128, &pane(2), .big), requested());
    try waitForMirror(client);

    var running = std.atomic.Value(bool).init(true);
    var failed = std.atomic.Value(bool).init(false);
    const stepper = Stepper{ .app = &client.app, .running = &running, .failed = &failed };
    const step_thread = try std.Thread.spawn(.{}, Stepper.run, .{stepper});

    var readers: [3]std.Thread = undefined;
    for (&readers) |*thread| {
        thread.* = try std.Thread.spawn(.{}, stressReader, .{ client, handle, &failed });
    }
    for (&readers) |thread| thread.join();
    running.store(false, .release);
    step_thread.join();
    try testing.expect(!failed.load(.acquire));
}

fn stressReader(client: *core.Client, handle: u64, failed: *std.atomic.Value(bool)) void {
    for (0..200) |_| {
        const frame = client.acquireFrame(handle, std.heap.c_allocator) catch |err| switch (err) {
            error.NotFound => continue,
            else => {
                failed.store(true, .release);
                return;
            },
        };
        defer releaseFrame(frame, std.heap.c_allocator);
        if (frame.abi.size != @sizeOf(abi.Frame) or
            frame.abi.rows != view.rows or frame.abi.cols != view.cols or
            frame.abi.cells == null)
        {
            failed.store(true, .release);
            return;
        }
    }
}
