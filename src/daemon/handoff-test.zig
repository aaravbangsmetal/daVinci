const std = @import("std");
const c = std.c;
const handoff = @import("handoff.zig");
const testing = std.testing;

fn sample(panes: []handoff.Pane) handoff.Record {
    return .{ .generation = 417, .daemon_pid = 1234, .panes = panes };
}

test "journal round-trips every field deterministically" {
    var carry = [_]u8{ 0x1b, '[' };
    var snapshot = [_]u8{ 's', 'n', 'a', 'p' };
    var panes = [_]handoff.Pane{
        .{
            .id = @splat(1),
            .master_fd = 7,
            .sequence = 9_900,
            .size = .{ .cols = 120, .rows = 40, .x_pixel = 1440, .y_pixel = 800 },
            .carry = &carry,
            .snapshot = &snapshot,
        },
        .{
            .id = @splat(2),
            .master_fd = 9,
            .sequence = 1,
            .size = .{ .cols = 80, .rows = 24 },
        },
    };

    const first = try handoff.encode(testing.allocator, sample(&panes));
    defer testing.allocator.free(first);
    const second = try handoff.encode(testing.allocator, sample(&panes));
    defer testing.allocator.free(second);
    try testing.expectEqualSlices(u8, first, second);

    var decoded = try handoff.decode(testing.allocator, first);
    defer decoded.deinit();
    try testing.expectEqual(@as(u64, 417), decoded.record.generation);
    try testing.expectEqual(@as(c.pid_t, 1234), decoded.record.daemon_pid);
    try testing.expectEqual(@as(usize, 2), decoded.record.panes.len);
    const pane = decoded.record.panes[0];
    try testing.expectEqualSlices(u8, &panes[0].id, &pane.id);
    try testing.expectEqual(@as(c.fd_t, 7), pane.master_fd);
    try testing.expectEqual(@as(u64, 9_900), pane.sequence);
    try testing.expectEqual(@as(u16, 120), pane.size.cols);
    try testing.expectEqual(@as(u16, 40), pane.size.rows);
    try testing.expectEqual(@as(u16, 1440), pane.size.x_pixel);
    try testing.expectEqual(@as(u16, 800), pane.size.y_pixel);
    try testing.expectEqualSlices(u8, &carry, pane.carry);
    try testing.expectEqualSlices(u8, &snapshot, pane.snapshot);
}

test "every truncation and every single-byte corruption is rejected" {
    var carry = [_]u8{ 0x1b, '[' };
    var panes = [_]handoff.Pane{.{
        .id = @splat(3),
        .master_fd = 4,
        .sequence = 1,
        .size = .{ .cols = 80, .rows = 24 },
        .carry = &carry,
        .snapshot = "state",
    }};
    const bytes = try handoff.encode(testing.allocator, sample(&panes));
    defer testing.allocator.free(bytes);

    for (0..bytes.len) |length| {
        try testing.expectError(error.Corrupt, handoff.decode(testing.allocator, bytes[0..length]));
    }

    var mutated = try testing.allocator.dupe(u8, bytes);
    defer testing.allocator.free(mutated);
    for (0..mutated.len) |index| {
        const saved = mutated[index];
        mutated[index] ^= 0x40;
        if (index == 8 or index == 9) {
            try testing.expectError(error.UnsupportedVersion, handoff.decode(testing.allocator, mutated));
        } else {
            try testing.expectError(error.Corrupt, handoff.decode(testing.allocator, mutated));
        }
        mutated[index] = saved;
    }
}

test "unknown version, invalid limits and ambiguous panes are rejected" {
    var panes = [_]handoff.Pane{
        .{ .id = @splat(4), .master_fd = 4, .size = .{ .cols = 80, .rows = 24 } },
        .{ .id = @splat(5), .master_fd = 5, .size = .{ .cols = 80, .rows = 24 } },
    };
    const bytes = try handoff.encode(testing.allocator, sample(&panes));
    defer testing.allocator.free(bytes);

    {
        var changed = try testing.allocator.dupe(u8, bytes);
        defer testing.allocator.free(changed);
        std.mem.writeInt(u16, changed[8..10], handoff.version + 1, .little);
        try testing.expectError(error.UnsupportedVersion, handoff.decode(testing.allocator, changed));
    }
    {
        var changed = try testing.allocator.dupe(u8, bytes);
        defer testing.allocator.free(changed);
        std.mem.writeInt(u32, changed[28..32], 1, .little);
        try testing.expectError(error.Corrupt, handoff.decode(testing.allocator, changed));
    }

    var duplicate_fd = panes;
    duplicate_fd[1].master_fd = duplicate_fd[0].master_fd;
    try testing.expectError(error.Corrupt, handoff.encode(testing.allocator, sample(&duplicate_fd)));

    var duplicate_id = panes;
    duplicate_id[1].id = duplicate_id[0].id;
    try testing.expectError(error.Corrupt, handoff.encode(testing.allocator, sample(&duplicate_id)));

    var bad_fd = panes;
    bad_fd[0].master_fd = 2;
    try testing.expectError(error.Corrupt, handoff.encode(testing.allocator, sample(&bad_fd)));

    var bad_size = panes;
    bad_size[0].size.cols = 0;
    try testing.expectError(error.Corrupt, handoff.encode(testing.allocator, sample(&bad_size)));

    const huge = try testing.allocator.alloc(u8, handoff.max_file_bytes + 1);
    defer testing.allocator.free(huge);
    @memset(huge, 0);
    try testing.expectError(error.TooLarge, handoff.decode(testing.allocator, huge));
}

test "save verifies and replaces atomically, load restores it, remove clears it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var carry = [_]u8{0x1b};
    var panes = [_]handoff.Pane{.{
        .id = @splat(6),
        .master_fd = 12,
        .sequence = 55,
        .size = .{ .cols = 90, .rows = 30 },
        .carry = &carry,
        .snapshot = "opaque",
    }};

    try handoff.save(testing.allocator, tmp.dir.handle, sample(&panes));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, handoff.temp_name, .{}));

    const stat = try tmp.dir.statFile(testing.io, handoff.file_name, .{});
    try testing.expectEqual(std.Io.File.Kind.file, stat.kind);
    try testing.expectEqual(@as(std.c.mode_t, 0o600), stat.permissions.toMode() & 0o777);

    const outcome = try handoff.load(testing.allocator, tmp.dir.handle, handoff.file_name);
    try testing.expect(outcome == .loaded);
    var decoded = outcome.loaded;
    defer decoded.deinit();
    try testing.expectEqual(@as(u64, 417), decoded.record.generation);
    try testing.expectEqualSlices(u8, &panes[0].id, &decoded.record.panes[0].id);

    handoff.remove(tmp.dir.handle, handoff.file_name);
    const missing = try handoff.load(testing.allocator, tmp.dir.handle, handoff.file_name);
    try testing.expect(missing == .missing);
}

test "a failed save keeps the last complete journal" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var panes = [_]handoff.Pane{.{
        .id = @splat(7),
        .master_fd = 13,
        .sequence = 1,
        .size = .{ .cols = 80, .rows = 24 },
        .snapshot = "good",
    }};
    try handoff.save(testing.allocator, tmp.dir.handle, sample(&panes));

    var broken = panes;
    broken[0].master_fd = 1;
    try testing.expectError(error.Corrupt, handoff.save(testing.allocator, tmp.dir.handle, sample(&broken)));

    const outcome = try handoff.load(testing.allocator, tmp.dir.handle, handoff.file_name);
    try testing.expect(outcome == .loaded);
    var decoded = outcome.loaded;
    defer decoded.deinit();
    try testing.expectEqualSlices(u8, "good", decoded.record.panes[0].snapshot);
}

test "one thousand bounded handoffs lose no ordered record under a flood" {
    var prng = std.Random.DefaultPrng.init(0xd00d);
    const random = prng.random();

    // A fixed-width record stream stands in for PTY output. Bytes arrive in
    // arbitrary chunks, so a handoff may fall inside a record and must carry
    // the partial record to the next image.
    const record = "0123456789abcdef";
    var carry: [record.len]u8 = undefined;
    var carry_len: usize = 0;
    var expected: u64 = 0;
    var next_byte: u64 = 0;
    var pending: std.ArrayList(u8) = .empty;
    defer pending.deinit(testing.allocator);

    var cycle: usize = 0;
    while (cycle < 1000) : (cycle += 1) {
        const chunk_len = random.intRangeAtMost(usize, 1, 97);
        try pending.ensureUnusedCapacity(testing.allocator, chunk_len);
        var i: usize = 0;
        while (i < chunk_len) : (i += 1) {
            pending.appendAssumeCapacity(@truncate(next_byte));
            next_byte +%= 1;
        }

        var offset: usize = 0;
        while (offset < pending.items.len) {
            const take = @min(record.len - carry_len, pending.items.len - offset);
            @memcpy(carry[carry_len..][0..take], pending.items[offset..][0..take]);
            carry_len += take;
            offset += take;
            if (carry_len == record.len) {
                for (carry, 0..) |byte, slot| {
                    const want = (expected * record.len + @as(u64, slot)) & 0xff;
                    try testing.expectEqual(@as(u8, @truncate(want)), byte);
                }
                expected += 1;
                carry_len = 0;
            }
        }
        pending.clearRetainingCapacity();

        var pane = [_]handoff.Pane{.{
            .id = @splat(8),
            .master_fd = 14,
            .sequence = expected,
            .size = .{ .cols = 80, .rows = 24 },
            .carry = carry[0..carry_len],
        }};
        const bytes = try handoff.encode(testing.allocator, .{
            .generation = cycle,
            .daemon_pid = 99,
            .panes = &pane,
        });
        defer testing.allocator.free(bytes);
        var decoded = try handoff.decode(testing.allocator, bytes);
        defer decoded.deinit();
        try testing.expectEqual(expected, decoded.record.panes[0].sequence);
        try testing.expectEqualSlices(u8, carry[0..carry_len], decoded.record.panes[0].carry);
    }
    try testing.expect(expected > 0);
}

test "descriptor flags are cleared before exec and restored after adoption" {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/dev/null", .{
        .ACCMODE = .RDWR,
        .CLOEXEC = true,
    }, 0);
    defer _ = c.close(fd);

    try testing.expect(handoff.isCloseOnExec(fd));
    try handoff.makeInheritable(fd);
    try testing.expect(!handoff.isCloseOnExec(fd));
    try handoff.makeCloseOnExec(fd);
    try testing.expect(handoff.isCloseOnExec(fd));
    try testing.expect(!handoff.isTerminal(fd));
    try testing.expectError(error.InvalidDescriptor, handoff.makeInheritable(-1));
}
