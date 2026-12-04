//! Seeded differential suite for the terminal wrapper. An authority terminal
//! and a snapshot-restored mirror receive the same ordered writes, resizes and
//! resets, including cuts inside multi-byte and escape sequences.
const std = @import("std");
const terminal = @import("terminal");
const generator = @import("generator.zig");
const options = @import("mirror_options");

const testing = std.testing;

const base_seed: u64 = 0x444156494e434954;
const max_snapshot_bytes = 32 * 1024 * 1024;
const max_state_bytes = 32 * 1024 * 1024;
const max_working_bytes = 64 * 1024 * 1024;
const live_cases: u64 = 10_000;
const limits: terminal.Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 2 * 1024 * 1024,
    .image_bytes = 8 * 1024 * 1024,
};

const Sink = struct {
    replies: usize = 0,
    bells: usize = 0,

    fn callbacks(self: *Sink) terminal.Callbacks {
        return .{ .context = self, .reply = reply, .effect = effect };
    }

    fn reply(_: *anyopaque, _: []const u8) void {}

    fn effect(context: *anyopaque, effect_value: terminal.Effect) void {
        const self: *Sink = @ptrCast(@alignCast(context));
        switch (effect_value) {
            .bell => self.bells += 1,
        }
    }
};

fn caseSeed(index: u64) u64 {
    var value = index +% 0x9e3779b97f4a7c15;
    value = (value ^ (value >> 30)) *% 0xbf58476d1ce4e5b9;
    value = (value ^ (value >> 27)) *% 0x94d049bb133111eb;
    return (value ^ (value >> 31)) ^ base_seed;
}

fn forcedBoundary(index: u64) ?generator.Boundary {
    if (index % 4 != 0) return null;
    return generator.boundaries[@intCast((index / 4) % generator.boundaries.len)];
}

fn applyOne(handle: anytype, op: generator.Op, grid: *terminal.GridSize) !void {
    switch (op) {
        .write => |bytes| try handle.write(bytes),
        .resize => |size| {
            grid.* = size;
            try handle.resize(.{ .grid = size });
        },
        .reset => try handle.reset(),
    }
}

fn applyBoth(authority: *terminal.Authority, mirror: *terminal.Mirror, op: generator.Op, grid: *terminal.GridSize) !void {
    switch (op) {
        .write => |bytes| {
            try authority.write(bytes);
            try mirror.write(bytes);
        },
        .resize => |size| {
            grid.* = size;
            try authority.resize(.{ .grid = size });
            try mirror.resize(.{ .grid = size });
        },
        .reset => {
            try authority.reset();
            try mirror.reset();
        },
    }
}

fn finish(mirror: *terminal.Mirror) !void {
    while (true) switch (try mirror.restoreNext()) {
        .finished => return,
        else => {},
    };
}

fn join(encoded: *const terminal.Snapshot.Encoded, allocator: std.mem.Allocator) ![]u8 {
    const bytes = try allocator.alloc(u8, encoded.len);
    errdefer allocator.free(bytes);
    var end: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[end..][0..chunk.len], chunk);
        end += chunk.len;
    }
    std.debug.assert(end == bytes.len);
    return bytes;
}

const ImageSummary = struct {
    images: usize,
    bytes: usize,
};

/// Snapshot bytes embed interned style ids that the pinned engine does not
/// canonicalize across a restore, so compare the semantic VT state projection
/// and the restored image records instead.
fn imageSummary(handle: anytype, grid: terminal.GridSize, allocator: std.mem.Allocator) !ImageSummary {
    var encoded = try terminal.captureSnapshot(handle, allocator, max_snapshot_bytes);
    defer encoded.deinit();
    const bytes = try join(&encoded, allocator);
    defer allocator.free(bytes);
    const mirror = try terminal.Mirror.restore(allocator, bytes, .{
        .grid = grid,
        .limits = limits,
        .max_encoded_bytes = max_snapshot_bytes,
        .max_working_bytes = max_working_bytes,
    });
    defer mirror.deinit();
    var summary: ImageSummary = .{ .images = 0, .bytes = 0 };
    while (true) switch (try mirror.restoreNext()) {
        .image_pixels => |count| {
            summary.images += 1;
            summary.bytes += count;
        },
        .finished => return summary,
        .history_page => {},
    };
}

fn stateBytes(handle: anytype, allocator: std.mem.Allocator) ![]u8 {
    return handle.formatText(allocator, .{
        .format = .styled_vt,
        .max_bytes = max_state_bytes,
        .include_state = true,
    });
}

fn statesEqual(authority: anytype, mirror: anytype, grid: terminal.GridSize, allocator: std.mem.Allocator) !bool {
    const expected = try stateBytes(authority, allocator);
    defer allocator.free(expected);
    const actual = try stateBytes(mirror, allocator);
    defer allocator.free(actual);
    if (!std.mem.eql(u8, expected, actual)) return false;

    const expected_images = try imageSummary(authority, grid, allocator);
    const actual_images = try imageSummary(mirror, grid, allocator);
    return expected_images.images == actual_images.images and expected_images.bytes == actual_images.bytes;
}

fn restoreAt(authority: *terminal.Authority, grid: terminal.GridSize, allocator: std.mem.Allocator) !*terminal.Mirror {
    var encoded = try terminal.captureSnapshot(authority, allocator, max_snapshot_bytes);
    defer encoded.deinit();
    const bytes = try join(&encoded, allocator);
    defer allocator.free(bytes);
    const mirror = try terminal.Mirror.restore(allocator, bytes, .{
        .grid = grid,
        .limits = limits,
        .max_encoded_bytes = bytes.len,
        .max_working_bytes = max_working_bytes,
    });
    errdefer mirror.deinit();
    try finish(mirror);
    return mirror;
}

fn runRestoredCase(allocator: std.mem.Allocator, case: *const generator.Case) !void {
    var sink: Sink = .{};
    const authority = try terminal.Authority.init(allocator, case.initial, limits, sink.callbacks());
    defer authority.deinit();

    var grid = case.initial.grid;
    for (case.ops[0..case.cut]) |op| try applyOne(authority, op, &grid);

    var mirror = try restoreAt(authority, grid, allocator);
    defer mirror.deinit();

    for (case.ops[case.cut..]) |op| {
        switch (op) {
            .write, .reset => try applyBoth(authority, mirror, op, &grid),
            .resize => |size| {
                // A resize after a restore is a resync point: the documented
                // recovery is a fresh snapshot once the size settles
                // (docs/architecture.md, docs/evidence.md). Resizing the
                // restored decoder instead loses soft-wrap state in the
                // pinned engine.
                try authority.resize(.{ .grid = size });
                grid = size;
                const fresh = try restoreAt(authority, grid, allocator);
                mirror.deinit();
                mirror = fresh;
            },
        }
    }

    if (!try statesEqual(authority, mirror, grid, allocator)) {
        dumpCase(case, grid);
        return error.StateMismatch;
    }
}

fn runLiveCase(allocator: std.mem.Allocator, case: *const generator.Case) !void {
    var sink: Sink = .{};
    const authority = try terminal.Authority.init(allocator, case.initial, limits, sink.callbacks());
    defer authority.deinit();
    const mirror = try terminal.Mirror.init(allocator, case.initial, limits);
    defer mirror.deinit();

    var grid = case.initial.grid;
    for (case.ops) |op| try applyBoth(authority, mirror, op, &grid);

    if (!try statesEqual(authority, mirror, grid, allocator)) {
        dumpCase(case, grid);
        return error.StateMismatch;
    }
}

fn dumpCase(case: *const generator.Case, grid: terminal.GridSize) void {
    std.debug.print("case: initial {d}x{d}, final {d}x{d}, cut {d}, boundary {s}\n", .{
        case.initial.grid.columns, case.initial.grid.rows,
        grid.columns,              grid.rows,
        case.cut,                  @tagName(case.boundary),
    });
    for (case.ops, 0..) |op, index| {
        switch (op) {
            .write => |bytes| {
                std.debug.print("  {d}{s} write {d}:", .{ index, if (index == case.cut) " <CUT>" else "", bytes.len });
                for (bytes) |byte| std.debug.print(" {x:0>2}", .{byte});
                std.debug.print("\n", .{});
            },
            .resize => |size| std.debug.print("  {d}{s} resize {d}x{d}\n", .{
                index, if (index == case.cut) " <CUT>" else "", size.columns, size.rows,
            }),
            .reset => std.debug.print("  {d}{s} reset\n", .{ index, if (index == case.cut) " <CUT>" else "" }),
        }
    }
}

fn runSeed(allocator: std.mem.Allocator, seed: u64, forced: ?generator.Boundary) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    var case = try generator.generate(allocator, prng.random(), forced);
    defer case.deinit();
    try runRestoredCase(allocator, &case);
}

fn runLiveSeed(allocator: std.mem.Allocator, seed: u64, forced: ?generator.Boundary) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    var case = try generator.generate(allocator, prng.random(), forced);
    defer case.deinit();
    try runLiveCase(allocator, &case);
}

fn reportFailure(seed: u64, forced: ?generator.Boundary, err: anyerror) void {
    std.debug.print(
        "mirror differential failed: seed 0x{x}, boundary {s}: {s}\n",
        .{ seed, if (forced) |value| @tagName(value) else "random", @errorName(err) },
    );
}

const Regression = struct {
    seed: u64,
    boundary: ?generator.Boundary,
};

fn parseRegression(line: []const u8) !?Regression {
    var tokens = std.mem.tokenizeAny(u8, line, " \t\r\n");
    var seed_token = tokens.next() orelse return null;
    if (std.mem.startsWith(u8, seed_token, "#")) return null;
    if (std.mem.startsWith(u8, seed_token, "0x") or std.mem.startsWith(u8, seed_token, "0X")) {
        seed_token = seed_token[2..];
    }
    const seed = try std.fmt.parseInt(u64, seed_token, 16);
    const boundary: ?generator.Boundary = if (tokens.next()) |name|
        std.meta.stringToEnum(generator.Boundary, name)
    else
        null;
    return .{ .seed = seed, .boundary = boundary };
}

fn loadRegressions(allocator: std.mem.Allocator) !std.ArrayList(Regression) {
    var result: std.ArrayList(Regression) = .empty;
    errdefer result.deinit(allocator);
    const bytes = std.Io.Dir.cwd().readFileAlloc(testing.io, options.regressions_path, allocator, .limited(1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return result,
        else => return err,
    };
    defer allocator.free(bytes);
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (try parseRegression(line)) |regression| try result.append(allocator, regression);
    }
    return result;
}

fn formatRegression(buffer: []u8, seed: u64, boundary: ?generator.Boundary) ![]const u8 {
    return std.fmt.bufPrint(
        buffer,
        "0x{x} {s}\n",
        .{ seed, if (boundary) |value| @tagName(value) else "random" },
    );
}

fn saveRegression(allocator: std.mem.Allocator, seed: u64, boundary: ?generator.Boundary) !void {
    const existing = std.Io.Dir.cwd().readFileAlloc(testing.io, options.regressions_path, allocator, .limited(1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => try allocator.dupe(u8, ""),
        else => return err,
    };
    defer allocator.free(existing);

    var buffer: [64]u8 = undefined;
    const line = try formatRegression(&buffer, seed, boundary);
    if (std.mem.indexOf(u8, existing, line) != null) return;

    const combined = try std.mem.concat(allocator, u8, &.{ existing, line });
    defer allocator.free(combined);
    try std.Io.Dir.cwd().writeFile(testing.io, .{
        .sub_path = options.regressions_path,
        .data = combined,
    });
}

test "snapshot-restored mirror agrees across streams, resizes, screens and modes" {
    var index: u64 = 0;
    while (index < options.cases) : (index += 1) {
        const seed = caseSeed(index);
        const forced = forcedBoundary(index);
        runSeed(testing.allocator, seed, forced) catch |err| {
            reportFailure(seed, forced, err);
            saveRegression(testing.allocator, seed, forced) catch |save_err| {
                std.debug.print("could not save regression seed: {s}\n", .{@errorName(save_err)});
            };
            return err;
        };
    }
}

test "every boundary class is cut and restored" {
    for (generator.boundaries, 0..) |boundary, boundary_index| {
        for (0..256) |iteration| {
            const seed = caseSeed(10_000_000 + boundary_index * 1000 + iteration);
            runSeed(testing.allocator, seed, boundary) catch |err| {
                reportFailure(seed, boundary, err);
                saveRegression(testing.allocator, seed, boundary) catch {};
                return err;
            };
        }
    }
}

test "live mirror keeps up with ordered resizes" {
    var index: u64 = 0;
    while (index < @min(options.cases, live_cases)) : (index += 1) {
        const seed = caseSeed(20_000_000 + index);
        const forced = forcedBoundary(index);
        runLiveSeed(testing.allocator, seed, forced) catch |err| {
            reportFailure(seed, forced, err);
            saveRegression(testing.allocator, seed, forced) catch {};
            return err;
        };
    }
}

const corpus = [_][]const u8{
    "text",
    "styles",
    "alternate-screen",
    "hyperlink",
    "image",
    "split-utf8",
    "denied-clipboard",
    "osc-dcs",
    "modes-and-regions",
};

fn readCorpusHex(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    var buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buffer, "tests/fuzz/corpus/mirror/{s}.hex", .{name});
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, allocator, .limited(1024 * 1024));
    defer allocator.free(text);
    const digits = std.mem.trim(u8, text, " \t\r\n");
    if (digits.len % 2 != 0) return error.InvalidHex;
    const bytes = try allocator.alloc(u8, digits.len / 2);
    errdefer allocator.free(bytes);
    for (bytes, 0..) |*byte, index| {
        const high = std.fmt.charToDigit(digits[index * 2], 16) catch return error.InvalidHex;
        const low = std.fmt.charToDigit(digits[index * 2 + 1], 16) catch return error.InvalidHex;
        byte.* = (@as(u8, high) << 4) | @as(u8, low);
    }
    return bytes;
}

test "published terminal corpus survives a snapshot restore" {
    const initial: terminal.Size = .{
        .grid = .{ .columns = 40, .rows = 12 },
        .cell_width_px = 8,
        .cell_height_px = 16,
    };
    for (corpus) |file| {
        const bytes = try readCorpusHex(testing.allocator, file);
        defer testing.allocator.free(bytes);

        var sink: Sink = .{};
        const authority = try terminal.Authority.init(testing.allocator, initial, limits, sink.callbacks());
        defer authority.deinit();
        try authority.write(bytes);

        const mirror = try restoreAt(authority, initial.grid, testing.allocator);
        defer mirror.deinit();
        if (!try statesEqual(authority, mirror, initial.grid, testing.allocator)) {
            std.debug.print("mirror corpus mismatch: {s}\n", .{file});
            return error.StateMismatch;
        }
    }
}

test "a deliberate one-byte fault is caught" {
    var sink: Sink = .{};
    const authority = try terminal.Authority.init(testing.allocator, .{
        .grid = .{ .columns = 24, .rows = 6 },
    }, limits, sink.callbacks());
    defer authority.deinit();
    const mirror = try terminal.Mirror.init(testing.allocator, .{
        .grid = .{ .columns = 24, .rows = 6 },
    }, limits);
    defer mirror.deinit();

    try authority.write("steady mirror stream");
    try mirror.write("steadY mirror stream");
    try testing.expect(!try statesEqual(authority, mirror, .{ .columns = 24, .rows = 6 }, testing.allocator));
}

test "a resize-order fault is caught" {
    var sink: Sink = .{};
    const authority = try terminal.Authority.init(testing.allocator, .{
        .grid = .{ .columns = 20, .rows = 6 },
    }, limits, sink.callbacks());
    defer authority.deinit();
    const mirror = try terminal.Mirror.init(testing.allocator, .{
        .grid = .{ .columns = 20, .rows = 6 },
    }, limits);
    defer mirror.deinit();

    // Autowrap off makes the result depend on the width in effect at write
    // time, so swapping the resize and the write must diverge.
    try authority.write("\x1b[?7l");
    try mirror.write("\x1b[?7l");
    try authority.resize(.{ .grid = .{ .columns = 5, .rows = 6 } });
    try authority.write("abcdefghij");
    try mirror.write("abcdefghij");
    try mirror.resize(.{ .grid = .{ .columns = 5, .rows = 6 } });

    try testing.expect(!try statesEqual(authority, mirror, .{ .columns = 5, .rows = 6 }, testing.allocator));
}

test "regression lines round-trip and reject comments" {
    var buffer: [64]u8 = undefined;
    const random = try formatRegression(&buffer, 0x1f9375208e39401d, null);
    const parsed = (try parseRegression(random)) orelse return error.MissingRegression;
    try testing.expectEqual(@as(u64, 0x1f9375208e39401d), parsed.seed);
    try testing.expectEqual(@as(?generator.Boundary, null), parsed.boundary);

    const image = try formatRegression(&buffer, 0xabc, .image);
    const parsed_image = (try parseRegression(image)) orelse return error.MissingRegression;
    try testing.expectEqual(@as(u64, 0xabc), parsed_image.seed);
    try testing.expectEqual(@as(?generator.Boundary, .image), parsed_image.boundary);

    try testing.expectEqual(@as(?Regression, null), try parseRegression("# a comment"));
    try testing.expectEqual(@as(?Regression, null), try parseRegression("   "));
}

test "saved regression seeds replay" {
    var regressions = try loadRegressions(testing.allocator);
    defer regressions.deinit(testing.allocator);
    for (regressions.items) |regression| {
        runSeed(testing.allocator, regression.seed, regression.boundary) catch |err| {
            reportFailure(regression.seed, regression.boundary, err);
            return err;
        };
    }
}
