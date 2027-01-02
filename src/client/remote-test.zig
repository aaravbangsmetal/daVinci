//! A remote connection is proven without a second Mac by replacing the SSH
//! executable with a script that feeds the same frame stream `davincid bridge`
//! would carry. The client still spawns a real child, reads its pipes, runs the
//! handshake, attaches and renders; only the bytes at the far end are fixed.

const std = @import("std");
const c = std.c;
const abi = @import("abi.zig");
const attach = @import("attach.zig");
const client_mod = @import("client.zig");
const protocol = @import("protocol");
const test_support = @import("test-support.zig");
const testing = std.testing;

const view: attach.ViewSize = .{ .cols = 20, .rows = 4, .cell_w = 8, .cell_h = 16 };
const pane: u128 = 0x00112233445566778899aabbccddeeff;
const stream_id: u64 = 3;
const epoch: u32 = 7;

fn sleepMs(ms: u64) void {
    const request: c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = c.nanosleep(&request, null);
}

fn writeFile(dir: std.Io.Dir, name: []const u8, contents: []const u8, mode: c.mode_t) !void {
    var file = try dir.createFile(testing.io, name, .{
        .permissions = .fromMode(mode),
        .truncate = true,
    });
    defer file.close(testing.io);
    try file.writeStreamingAll(testing.io, contents);
}

test "a remote SSH child carries the stream through attach and render" {
    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [c.PATH_MAX]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &dir_buffer);
    const directory = dir_buffer[0..length];

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(allocator);
    try test_support.appendWelcome(&script, allocator);
    try test_support.appendAttachResponse(&script, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(allocator, view, "remote");
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&script, allocator, view, stream_id, 0, epoch, snapshot);
    try test_support.appendOutput(&script, allocator, stream_id, 1, "! ");
    try writeFile(tmp.dir, "stream.bin", script.items, 0o644);

    var stream_path: [c.PATH_MAX]u8 = undefined;
    const stream_file = try std.fmt.bufPrint(
        &stream_path,
        "{s}/stream.bin",
        .{directory},
    );
    var ssh_script: [c.PATH_MAX]u8 = undefined;
    const ssh_body = try std.fmt.bufPrint(
        &ssh_script,
        "#!/bin/sh\n/bin/cat '{s}'\n/bin/sleep 5\n",
        .{stream_file},
    );
    try writeFile(tmp.dir, "ssh", ssh_body, 0o755);

    var ssh_path: [c.PATH_MAX]u8 = undefined;
    const ssh_file = try std.fmt.bufPrint(&ssh_path, "{s}/ssh", .{directory});

    const client = try client_mod.Client.init(allocator, null);
    defer client.deinit();
    try client.connectRemoteOptions(.{
        .executable = ssh_file,
        .destination = "guest@example.test",
        .port = 2222,
    });
    try testing.expect(client.connection != null);

    const requested = abi.ViewSize{
        .size = @sizeOf(abi.ViewSize),
        .cols = view.cols,
        .rows = view.rows,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    };
    const handle = try client.attach(pane, requested);
    try testing.expect(handle != 0);

    var attempts: usize = 0;
    while (attempts < 400) : (attempts += 1) {
        if (client.connection.?.mirror() != null) break;
        sleepMs(5);
    }
    try testing.expect(client.connection.?.mirror() != null);

    const frame = try client.acquireFrame(handle, allocator);
    defer {
        frame.deinit();
        allocator.destroy(frame);
    }
    try testing.expect(frame.abi.cols == view.cols);
    try testing.expect(frame.abi.rows == view.rows);
    try testing.expectEqual(@as(u32, 'r'), frame.abi.cells[0].text);
    try testing.expectEqual(@as(u32, 'e'), frame.abi.cells[1].text);
}

test "remote connect rejects hostile input before a process starts" {
    const allocator = testing.allocator;
    const client = try client_mod.Client.init(allocator, null);
    defer client.deinit();

    try testing.expectError(error.InvalidArgument, client.connectRemote("", null));
    try testing.expectError(error.InvalidArgument, client.connectRemote("-oProxyCommand=id", null));
    try testing.expectError(error.InvalidArgument, client.connectRemote("host name", null));
    try testing.expectError(error.InvalidArgument, client.connectRemote("host/path", null));
}

test "a remote engine mismatch is reported without ending the session" {
    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [c.PATH_MAX]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &dir_buffer);
    const directory = dir_buffer[0..length];

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(allocator);
    const welcome = try protocol.handshake.encodeWelcome(allocator, &.{
        .daemon_id = @splat(9),
        .engine_build_id = "libghostty-vt-0.0.1",
        .limits = .{},
    });
    defer allocator.free(welcome);
    try test_support.appendFrame(&script, allocator, .welcome, 0, 0, welcome);
    try writeFile(tmp.dir, "stream.bin", script.items, 0o644);

    var stream_path: [c.PATH_MAX]u8 = undefined;
    const stream_file = try std.fmt.bufPrint(&stream_path, "{s}/stream.bin", .{directory});
    var ssh_script: [c.PATH_MAX]u8 = undefined;
    const ssh_body = try std.fmt.bufPrint(
        &ssh_script,
        "#!/bin/sh\n/bin/cat '{s}'\n/bin/sleep 5\n",
        .{stream_file},
    );
    try writeFile(tmp.dir, "ssh", ssh_body, 0o755);

    var ssh_path: [c.PATH_MAX]u8 = undefined;
    const ssh_file = try std.fmt.bufPrint(&ssh_path, "{s}/ssh", .{directory});

    const client = try client_mod.Client.init(allocator, null);
    defer client.deinit();
    try client.connectRemoteOptions(.{
        .executable = ssh_file,
        .destination = "guest@example.test",
    });

    var attempts: usize = 0;
    var state = client.connection_state.load(.acquire);
    while (state == 0 and attempts < 400) : (attempts += 1) {
        sleepMs(5);
        state = client.connection_state.load(.acquire);
    }
    try testing.expectEqual(@as(u8, 2), state);
}

test "a remote SSH session never exposes clipboard writes" {
    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [c.PATH_MAX]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &dir_buffer);
    const directory = dir_buffer[0..length];

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(allocator);
    try test_support.appendWelcome(&script, allocator);
    try test_support.appendAttachResponse(&script, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(allocator, view, "remote");
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&script, allocator, view, stream_id, 0, epoch, snapshot);
    try test_support.appendClipboard(&script, allocator, stream_id, .standard, &.{
        .{ .mime = "text/plain", .data = "should never reach pasteboard" },
    });
    try test_support.appendOutput(&script, allocator, stream_id, 1, "!");
    try writeFile(tmp.dir, "stream.bin", script.items, 0o644);

    var stream_path: [c.PATH_MAX]u8 = undefined;
    const stream_file = try std.fmt.bufPrint(&stream_path, "{s}/stream.bin", .{directory});
    var ssh_script: [c.PATH_MAX]u8 = undefined;
    const ssh_body = try std.fmt.bufPrint(
        &ssh_script,
        "#!/bin/sh\n/bin/cat '{s}'\n/bin/sleep 5\n",
        .{stream_file},
    );
    try writeFile(tmp.dir, "ssh", ssh_body, 0o755);

    var ssh_path: [c.PATH_MAX]u8 = undefined;
    const ssh_file = try std.fmt.bufPrint(&ssh_path, "{s}/ssh", .{directory});

    const client = try client_mod.Client.init(allocator, null);
    defer client.deinit();
    try client.connectRemoteOptions(.{
        .executable = ssh_file,
        .destination = "guest@example.test",
        .port = 2222,
    });
    const requested = abi.ViewSize{
        .size = @sizeOf(abi.ViewSize),
        .cols = view.cols,
        .rows = view.rows,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    };
    const handle = try client.attach(pane, requested);

    var attempts: usize = 0;
    while (attempts < 400) : (attempts += 1) {
        if (client.connection.?.mirror() != null) break;
        sleepMs(5);
    }
    try testing.expect(client.connection.?.mirror() != null);
    sleepMs(30);
    try testing.expectError(error.NotFound, client.takeClipboard(handle, allocator));
}
