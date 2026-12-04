const std = @import("std");
const terminal = @import("root.zig");

const testing = std.testing;
const Snapshot = terminal.Snapshot;
const size: terminal.Size = .{ .grid = .{ .columns = 80, .rows = 24 } };
const options: Snapshot.RestoreOptions = .{
    .grid = size.grid,
    .limits = .{
        .continuation_bytes = 1024 * 1024,
        .scrollback_bytes = 10 * 1024 * 1024,
        .image_bytes = 64 * 1024 * 1024,
    },
    .max_encoded_bytes = 2 * 1024 * 1024,
    .max_working_bytes = 16 * 1024 * 1024,
};

fn discardReply(_: *anyopaque, _: []const u8) void {}
fn discardEffect(_: *anyopaque, _: terminal.Effect) void {}

fn authority() !*terminal.Authority {
    const Context = struct {
        var unused: u8 = 0;
    };
    return terminal.Authority.init(testing.allocator, size, options.limits, .{
        .context = &Context.unused,
        .reply = discardReply,
        .effect = discardEffect,
    });
}

fn join(encoded: *const Snapshot.Encoded) ![]u8 {
    const bytes = try testing.allocator.alloc(u8, encoded.len);
    errdefer testing.allocator.free(bytes);
    var end: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        if (index + 1 < encoded.chunkCount()) try testing.expectEqual(Snapshot.chunk_bytes, chunk.len);
        try testing.expect(chunk.len > 0 and chunk.len <= Snapshot.chunk_bytes);
        @memcpy(bytes[end..][0..chunk.len], chunk);
        end += chunk.len;
    }
    try testing.expectEqual(bytes.len, end);
    return bytes;
}

test "snapshot chunks restore at READY and advance by history page or image record" {
    const source = try authority();
    defer source.deinit();
    for (0..1800) |_| try source.write("styled \x1b[31mred\x1b[0m wide Ａ\r\n");
    try source.write("\x1b_Ga=t,f=24,s=1,v=1,i=1;AQID\x1b\\");
    try source.write("\x1b[?1049h\x1b[Hready:\xc3");
    var encoded = try source.encodeSnapshot(testing.allocator, options.max_encoded_bytes);
    defer encoded.deinit();
    try testing.expect(encoded.chunkCount() > 1);
    const bytes = try join(&encoded);
    defer testing.allocator.free(bytes);

    var exact = try source.encodeSnapshot(testing.allocator, bytes.len);
    defer exact.deinit();
    try testing.expectEqual(bytes.len, exact.len);
    try testing.expectError(error.LimitExceeded, source.encodeSnapshot(testing.allocator, bytes.len - 1));

    const mirror = try terminal.Mirror.restore(testing.allocator, bytes, options);
    defer mirror.deinit();
    try testing.expectEqual(try source.cursor(), try mirror.cursor());
    try mirror.write("\xa9\x07\x1b[6n");
    try source.write("\xa9\x07\x1b[6n");
    try testing.expectEqual(terminal.Cursor{ .row = 0, .column = 7 }, try mirror.cursor());
    try testing.expectEqual(try source.cursor(), try mirror.cursor());

    var pages: usize = 0;
    var image_bytes: usize = 0;
    while (true) switch (try mirror.restoreNext()) {
        .history_page => |rows| {
            try testing.expect(rows > 0);
            pages += 1;
        },
        .image_pixels => |count| image_bytes += count,
        .finished => break,
    };
    try testing.expect(pages > 1);
    try testing.expectEqual(@as(usize, 3), image_bytes);
    try testing.expectError(error.NoValue, mirror.restoreNext());
    try mirror.write("\x1b[?1049l");
    try source.write("\x1b[?1049l");
    try testing.expectEqual(try source.cursor(), try mirror.cursor());
}

fn decode(allocator: std.mem.Allocator, bytes: []const u8, selected: Snapshot.RestoreOptions) !void {
    const mirror = try terminal.Mirror.restore(allocator, bytes, selected);
    defer mirror.deinit();
    while (try mirror.restoreNext() != .finished) {}
}

test "seeded snapshot rejection covers generated truncation, invalid headers, and size limits" {
    const source = try authority();
    defer source.deinit();
    try source.write("synthetic \x1b[31mstyled\x1b[0m");
    var encoded = try source.encodeSnapshot(testing.allocator, options.max_encoded_bytes);
    defer encoded.deinit();
    const bytes = try join(&encoded);
    defer testing.allocator.free(bytes);
    try decode(testing.allocator, bytes, options);

    var prng = std.Random.DefaultPrng.init(0x646176696e6369);
    const random = prng.random();
    for (0..256) |iteration| {
        switch (iteration % 3) {
            0 => {
                const length = random.uintLessThan(usize, bytes.len);
                try testing.expectError(error.InvalidValue, decode(testing.allocator, bytes[0..length], options));
            },
            1 => {
                const saved = bytes[0];
                bytes[0] ^= random.intRangeAtMost(u8, 1, 255);
                defer bytes[0] = saved;
                try testing.expectError(error.InvalidValue, decode(testing.allocator, bytes, options));
            },
            2 => {
                var rejected = options;
                rejected.max_encoded_bytes = random.uintLessThan(usize, bytes.len);
                var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
                try testing.expectError(error.LimitExceeded, decode(failing.allocator(), bytes, rejected));
                try testing.expect(!failing.has_induced_failure);
            },
            else => unreachable,
        }
    }

    var rejected = options;
    rejected.grid.rows += 1;
    try testing.expectError(error.InvalidValue, decode(testing.allocator, bytes, rejected));
    rejected = options;
    rejected.max_working_bytes = 1;
    try testing.expectError(error.LimitExceeded, decode(testing.allocator, bytes, rejected));

    const trailing = try std.mem.concat(testing.allocator, u8, &.{ bytes, &.{0} });
    defer testing.allocator.free(trailing);
    try testing.expectError(error.InvalidValue, decode(testing.allocator, trailing, options));
}

test "late failure and cancellation release the decoder and keep the READY screen" {
    const source = try authority();
    defer source.deinit();
    for (0..150) |_| try source.write("history row\r\n");
    try source.write("ready");
    var encoded = try source.encodeSnapshot(testing.allocator, options.max_encoded_bytes);
    defer encoded.deinit();
    const bytes = try join(&encoded);
    defer testing.allocator.free(bytes);

    const mirror = try terminal.Mirror.restore(testing.allocator, bytes[0 .. bytes.len - 1], options);
    defer mirror.deinit();
    try testing.expectError(error.InvalidValue, finish(mirror));
    try testing.expectError(error.NoValue, mirror.restoreNext());
    try testing.expectEqual(try source.cursor(), try mirror.cursor());

    const cancelled = try terminal.Mirror.restore(testing.allocator, bytes, options);
    defer cancelled.deinit();
    try cancelled.cancelRestore();
    try cancelled.cancelRestore();
    try testing.expectError(error.NoValue, cancelled.restoreNext());
    try cancelled.write("!");
    try testing.expectEqual(terminal.Cursor{ .row = 23, .column = 6 }, try cancelled.cursor());
}

fn finish(mirror: *terminal.Mirror) !void {
    while (try mirror.restoreNext() != .finished) {}
}

fn encodeWithAllocator(allocator: std.mem.Allocator, source: *terminal.Authority) !void {
    var encoded = try source.encodeSnapshot(allocator, options.max_encoded_bytes);
    defer encoded.deinit();
}

test "snapshot wrapper releases encode and restore allocations at failure sites" {
    const source = try authority();
    defer source.deinit();
    for (0..120) |_| try source.write("synthetic history\r\n");
    try source.write("\x1b[");
    try testing.checkAllAllocationFailures(testing.allocator, encodeWithAllocator, .{source});
    var encoded = try source.encodeSnapshot(testing.allocator, options.max_encoded_bytes);
    defer encoded.deinit();
    const bytes = try join(&encoded);
    defer testing.allocator.free(bytes);
    try testing.checkAllAllocationFailures(testing.allocator, decode, .{ bytes, options });

    var rejected = options;
    rejected.limits.continuation_bytes = 1;
    try testing.expectError(error.LimitExceeded, decode(testing.allocator, bytes, rejected));
}

fn screenText(target: anytype, allocator: std.mem.Allocator) ![]u8 {
    return target.formatText(allocator, .{ .format = .plain, .max_bytes = 1024 * 1024 });
}

test "READY-only prefix carries the current screen without history" {
    const source = try authority();
    defer source.deinit();

    const alphabet = "0123456789abcdef";
    var prng = std.Random.DefaultPrng.init(0x7265616479707265);
    const random = prng.random();
    var token: [32]u8 = undefined;
    for (0..3000) |_| {
        for (&token) |*byte| byte.* = alphabet[random.uintLessThan(usize, alphabet.len)];
        try source.write("history ");
        try source.write(&token);
        try source.write("\r\n");
    }
    try source.write("\x1b[1;31mready screen\x1b[0m Ａ");

    var full = try source.encodeSnapshot(testing.allocator, options.max_encoded_bytes);
    defer full.deinit();
    const full_bytes = try join(&full);
    defer testing.allocator.free(full_bytes);

    var ready = try source.encodeReadySnapshot(testing.allocator, options.max_encoded_bytes);
    defer ready.deinit();
    const ready_bytes = try join(&ready);
    defer testing.allocator.free(ready_bytes);

    try testing.expect(ready_bytes.len < full_bytes.len);
    try testing.expect(ready_bytes.len * 4 < full_bytes.len);

    // The prefix alone must decode to the same renderable screen, with no
    // history records left to apply.
    const ready_mirror = try terminal.Mirror.restore(testing.allocator, ready_bytes, options);
    defer ready_mirror.deinit();
    try testing.expectEqual(try source.cursor(), try ready_mirror.cursor());
    // A prefix is not a complete snapshot: there is no FINISH marker to
    // apply. The client keeps only the READY screen and asks for history
    // through a later full attach.
    try ready_mirror.cancelRestore();

    const full_mirror = try terminal.Mirror.restore(testing.allocator, full_bytes, options);
    defer full_mirror.deinit();
    try testing.expectEqual(try source.cursor(), try full_mirror.cursor());

    // Both decodes stop at READY, so their renderable screens must match.
    const ready_screen = try screenText(ready_mirror, testing.allocator);
    defer testing.allocator.free(ready_screen);
    const full_screen = try screenText(full_mirror, testing.allocator);
    defer testing.allocator.free(full_screen);
    try testing.expectEqualStrings(full_screen, ready_screen);

    // History is still recoverable from a fresh full snapshot afterward.
    var history_rows: usize = 0;
    while (true) switch (try full_mirror.restoreNext()) {
        .history_page => |rows| history_rows += rows,
        .image_pixels => return error.UnexpectedImage,
        .finished => break,
    };
    try testing.expect(history_rows > 0);
    try testing.expectEqual(try source.cursor(), try full_mirror.cursor());
}

fn encodeReadyWithAllocator(allocator: std.mem.Allocator, source: *terminal.Authority) !void {
    var encoded = try source.encodeReadySnapshot(allocator, options.max_encoded_bytes);
    defer encoded.deinit();
}

test "READY prefix encode releases allocations at every failure site" {
    const source = try authority();
    defer source.deinit();
    for (0..80) |row| {
        try source.write("synthetic history row ");
        try source.write(if (row % 2 == 0) "even" else "odd");
        try source.write("\r\n");
    }
    try source.write("ready");
    try testing.checkAllAllocationFailures(testing.allocator, encodeReadyWithAllocator, .{source});
}

test "READY prefix rejects zero-length and undersized snapshots" {
    const source = try authority();
    defer source.deinit();
    try source.write("ready");
    try testing.expectError(error.LimitExceeded, source.encodeReadySnapshot(testing.allocator, 0));
    try testing.expectError(error.LimitExceeded, source.encodeReadySnapshot(testing.allocator, 4));
}

/// A snapshot recorded by libghostty-vt-1.0.2. It pins the decoder across an
/// engine update: the next engine must still restore this screen, or P17.6
/// requires the previous mirror engine to ship in isolation. The bytes are
/// opaque; never compare them, only restore them.
const compat_snapshot = @embedFile("fixtures/snapshot-v1.bin");

test "recorded snapshot restores across an engine update" {
    try testing.expectEqual(@as(usize, 1314), compat_snapshot.len);

    const mirror = try terminal.Mirror.restore(testing.allocator, compat_snapshot, options);
    defer mirror.deinit();
    const text = try screenText(mirror, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("compat screen \u{FF21}\nsecond line", text);
    try testing.expectEqual(terminal.Cursor{ .row = 1, .column = 11 }, try mirror.cursor());

    while (true) switch (try mirror.restoreNext()) {
        .history_page => |rows| try testing.expect(rows > 0),
        .image_pixels => return error.UnexpectedImage,
        .finished => break,
    };

    var wrong_grid = options;
    wrong_grid.grid = .{ .columns = 81, .rows = 24 };
    try testing.expectError(
        error.InvalidValue,
        terminal.Mirror.restore(testing.allocator, compat_snapshot, wrong_grid),
    );
}
