//! Runs only via tests/remote/reconnect. The SSH stand-in runs the real bridge
//! and lets the test cut one connection without stopping the daemon or PTY.
const std = @import("std");
const c = std.c;
const abi = @import("abi.zig");
const Client = @import("client.zig").Client;
const monotonicMs = @import("connection.zig").monotonicMs;
const testing = std.testing;
const allocator = testing.allocator;

const view: abi.ViewSize = .{
    .size = @sizeOf(abi.ViewSize),
    .cols = 80,
    .rows = 24,
    .cell_width = 8,
    .cell_height = 16,
};

fn environment(name: [:0]const u8) ![]const u8 {
    return if (c.getenv(name)) |value| std.mem.span(value) else error.MissingHarnessEnvironment;
}

fn pauseBriefly() void {
    _ = c.nanosleep(&.{ .sec = 0, .nsec = 10 * std.time.ns_per_ms }, null);
}

fn waitForScreen(client: *Client, handle: u64, expected: []const u8) !*ClientFrame {
    const until = monotonicMs() + 10000;
    while (monotonicMs() < until) : (pauseBriefly()) {
        const frame = client.acquireFrame(handle, allocator) catch |err| switch (err) {
            error.NotFound => continue,
            else => return err,
        };
        if (countRows(frame, expected) > 0) return frame;
        release(frame);
    }
    std.debug.print("timed out waiting for fixture marker {s}\n", .{expected});
    return error.ScreenDidNotUpdate;
}

const ClientFrame = @import("client.zig").Frame;

fn release(frame: *ClientFrame) void {
    frame.deinit();
    allocator.destroy(frame);
}

fn countRows(frame: *const ClientFrame, expected: []const u8) usize {
    const cols: usize = frame.abi.cols;
    if (expected.len > cols) return 0;
    var count: usize = 0;
    for (0..frame.abi.rows) |row| {
        const cells = frame.abi.cells[row * cols ..][0..cols];
        for (expected, cells[0..expected.len]) |byte, cell| {
            if (byte != cell.text) break;
        } else if (expected.len == cols or cells[expected.len].text == 0 or
            cells[expected.len].text == ' ')
        {
            count += 1;
        }
    }
    return count;
}

fn waitForDisconnect(client: *Client) !void {
    const until = monotonicMs() + 5000;
    while (monotonicMs() < until) : (pauseBriefly()) {
        if (client.connection_state.load(.acquire) == 0) return;
    }
    return error.ClientDidNotObserveDisconnect;
}

test "live bridge disconnect restores the same pane without input replay" {
    var dir = try std.Io.Dir.openDirAbsolute(testing.io, try environment("DAVINCI_RECONNECT_DIR"), .{});
    defer dir.close(testing.io);
    const pane = try std.fmt.parseInt(u128, try environment("DAVINCI_RECONNECT_PANE"), 16);

    // A separate local viewer continues to observe and drive the same PTY.
    const observer = try Client.init(allocator, null);
    defer observer.deinit();
    try observer.connect(try environment("DAVINCI_SOCKET"));
    const observed = try observer.attach(pane, view);
    release(try waitForScreen(observer, observed, "fixture-ready"));

    const remote = try Client.init(allocator, null);
    defer remote.deinit();
    try remote.connectRemoteOptions(.{
        .executable = try environment("DAVINCI_RECONNECT_SHIM"),
        .destination = "fixture@example.test",
    });
    const handle = try remote.attach(pane, view);
    release(try waitForScreen(remote, handle, "fixture-ready"));
    try remote.sendText(handle, "before\n");
    release(try waitForScreen(observer, observed, "heard-before"));

    // Keep the replacement bridge waiting until we've checked the offline
    // interval. Kill only the PID the shim wrote in our private directory.
    const hold = try dir.createFile(testing.io, "hold", .{});
    hold.close(testing.io);
    defer dir.deleteFile(testing.io, "hold") catch {};
    const pid_text = try dir.readFileAlloc(testing.io, "bridge-pid", allocator, .limited(32));
    defer allocator.free(pid_text);
    const pid = try std.fmt.parseInt(c.pid_t, std.mem.trim(u8, pid_text, "\r\n"), 10);
    if (pid <= 1 or c.kill(pid, c.SIG.TERM) != 0) return error.CouldNotStopBridge;
    try waitForDisconnect(remote);

    try remote.sendText(handle, "discard-me\n");
    try observer.sendText(observed, "while-away\n");
    release(try waitForScreen(observer, observed, "heard-while-away"));
    try dir.deleteFile(testing.io, "hold");

    // The original client and logical handle must recover without a new
    // attach from the caller. A stale frame cannot contain the offline marker.
    release(try waitForScreen(remote, handle, "heard-while-away"));
    try remote.sendText(handle, "after\n");
    const recovered = try waitForScreen(remote, handle, "heard-after");
    defer release(recovered);
    try testing.expectEqual(@as(usize, 1), countRows(recovered, "heard-before"));
    try testing.expectEqual(@as(usize, 1), countRows(recovered, "heard-while-away"));
    try testing.expectEqual(@as(usize, 1), countRows(recovered, "heard-after"));
    try testing.expectEqual(@as(usize, 0), countRows(recovered, "heard-discard-me"));
}
