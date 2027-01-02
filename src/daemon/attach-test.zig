const std = @import("std");
const terminal = @import("terminal");
const protocol = @import("protocol");
const attach = @import("attach.zig");
const subscriptions = @import("subscriptions.zig");
const slow_clients = @import("slow-clients.zig");

const testing = std.testing;
const Snapshot = terminal.Snapshot;

const test_size: terminal.Size = .{ .grid = .{ .columns = 80, .rows = 24 } };
const test_limits: terminal.Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 10 * 1024 * 1024,
    .image_bytes = 64 * 1024 * 1024,
};
const max_snapshot = 4 * 1024 * 1024;

fn encodedBytes(allocator: std.mem.Allocator, bytes: []const u8) !Snapshot.Encoded {
    var encoded: Snapshot.Encoded = .{ .allocator = allocator };
    errdefer encoded.deinit();
    var offset: usize = 0;
    while (offset < bytes.len) {
        const length = @min(Snapshot.chunk_bytes, bytes.len - offset);
        const chunk = try allocator.alloc(u8, length);
        errdefer allocator.free(chunk);
        @memcpy(chunk, bytes[offset..][0..length]);
        try encoded.chunks.append(allocator, chunk);
        encoded.len += length;
        offset += length;
    }
    return encoded;
}

const FakePane = struct {
    allocator: std.mem.Allocator,
    log: std.ArrayList(u8) = .empty,
    sequence: u64 = 0,
    epoch: u32 = 1,
    applied: ?terminal.Size = null,
    apply_calls: usize = 0,
    snapshot_calls: usize = 0,
    ready_calls: usize = 0,
    last_step: Step = .none,
    snapshot_sequence: u64 = 0,
    snapshot_log_len: usize = 0,

    const Step = enum { none, size, snapshot, ready };

    fn deinit(self: *FakePane) void {
        self.log.deinit(self.allocator);
    }

    fn pane(self: *FakePane) attach.Pane {
        return .{
            .context = self,
            .applyViewSize = applyViewSize,
            .sequence = lastSequence,
            .epoch = currentEpoch,
            .encodeSnapshot = encodeSnapshot,
            .encodeReadySnapshot = encodeReadySnapshot,
        };
    }

    /// Record one live output event and advance the contiguous sequence.
    fn writeEvent(self: *FakePane, bytes: []const u8) !u64 {
        try self.log.appendSlice(self.allocator, bytes);
        self.sequence += 1;
        return self.sequence;
    }

    fn applyViewSize(context: *anyopaque, size: terminal.Size) attach.PaneError!void {
        const self: *FakePane = @ptrCast(@alignCast(context));
        self.applied = size;
        self.apply_calls += 1;
        self.last_step = .size;
    }

    fn lastSequence(context: *anyopaque) u64 {
        const self: *FakePane = @ptrCast(@alignCast(context));
        return self.sequence;
    }

    fn currentEpoch(context: *anyopaque) u32 {
        const self: *FakePane = @ptrCast(@alignCast(context));
        return self.epoch;
    }

    fn encodeSnapshot(context: *anyopaque, allocator: std.mem.Allocator, max_bytes: usize) attach.PaneError!Snapshot.Encoded {
        const self: *FakePane = @ptrCast(@alignCast(context));
        self.snapshot_calls += 1;
        self.last_step = .snapshot;
        self.snapshot_sequence = self.sequence;
        self.snapshot_log_len = self.log.items.len;
        if (self.log.items.len > max_bytes) return error.LimitExceeded;
        return encodedBytes(allocator, self.log.items);
    }

    fn encodeReadySnapshot(context: *anyopaque, allocator: std.mem.Allocator, max_bytes: usize) attach.PaneError!Snapshot.Encoded {
        const self: *FakePane = @ptrCast(@alignCast(context));
        self.ready_calls += 1;
        self.last_step = .ready;
        self.snapshot_sequence = self.sequence;
        self.snapshot_log_len = self.log.items.len;
        if (self.log.items.len > max_bytes) return error.LimitExceeded;
        // Stand in for a READY prefix: always shorter than the full log.
        const prefix = self.log.items[0..@min(self.log.items.len, 3)];
        return encodedBytes(allocator, prefix);
    }
};

const Client = struct {
    allocator: std.mem.Allocator,
    snapshot: std.ArrayList(u8) = .empty,
    live: std.ArrayList(u8) = .empty,
    next_sequence: u64,
    ended: bool = false,
    chunks: usize = 0,
    live_events: usize = 0,

    fn init(allocator: std.mem.Allocator, attachment: *const attach.Attachment) Client {
        return .{ .allocator = allocator, .next_sequence = attachment.sequence + 1 };
    }

    fn deinit(self: *Client) void {
        self.snapshot.deinit(self.allocator);
        self.live.deinit(self.allocator);
    }

    fn onChunk(self: *Client, chunk: []const u8) !void {
        try testing.expect(!self.ended);
        try self.snapshot.appendSlice(self.allocator, chunk);
        self.chunks += 1;
    }

    fn onLive(self: *Client, sequence: u64, bytes: []const u8) !void {
        try testing.expectEqual(self.next_sequence, sequence);
        try self.live.appendSlice(self.allocator, bytes);
        self.next_sequence += 1;
        self.live_events += 1;
    }

    fn onEnd(self: *Client) !void {
        try testing.expect(!self.ended);
        self.ended = true;
    }
};

fn joinEncoded(allocator: std.mem.Allocator, encoded: *const Snapshot.Encoded) ![]u8 {
    const bytes = try allocator.alloc(u8, encoded.len);
    errdefer allocator.free(bytes);
    var offset: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[offset..][0..chunk.len], chunk);
        offset += chunk.len;
    }
    try testing.expectEqual(bytes.len, offset);
    return bytes;
}

fn randomViewSize(random: std.Random) attach.ViewSize {
    return .{
        .cols = random.intRangeAtMost(u16, 2, 200),
        .rows = random.intRangeAtMost(u16, 1, 100),
        .cell_w = random.intRangeAtMost(u16, 0, 20),
        .cell_h = random.intRangeAtMost(u16, 0, 40),
    };
}

test "attach applies the view size before capturing the snapshot and starting N+1" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");
    _ = try pane.writeEvent(" more");
    pane.epoch = 9;

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const view: attach.ViewSize = .{ .cols = 100, .rows = 30, .cell_w = 9, .cell_h = 18 };
    var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
    }, &table, max_snapshot);
    defer attachment.deinit();

    try testing.expectEqual(FakePane.Step.snapshot, pane.last_step);
    try testing.expectEqual(@as(usize, 1), pane.apply_calls);
    try testing.expectEqual(@as(usize, 1), pane.snapshot_calls);
    try testing.expectEqual(@as(?terminal.Size, view.terminalSize()), pane.applied);
    try testing.expectEqual(pane.sequence, pane.snapshot_sequence);
    try testing.expectEqual(@as(u64, 2), attachment.sequence);
    try testing.expectEqual(@as(u32, 9), attachment.epoch);
    try testing.expect(!attachment.prefix_only);
    try testing.expectEqual(@as(u8, 0), attachment.beginFlags());
    try testing.expectEqual(@as(u64, 1), attachment.stream_id);
    try testing.expectEqual(@as(usize, 1), table.count);

    const stream = table.get(attachment.stream_id).?;
    try testing.expectEqual(attachment.sequence, stream.sent_sequence);
    try testing.expectEqual(attachment.sequence, stream.acked_sequence);
    try testing.expectEqual(@as(u64, attachment.sequence + 1), pane.writeEvent("live"));
}

test "invalid requests never resize the pane or consume a stream" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const good: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    try testing.expectError(error.InvalidViewSize, attach.begin(
        testing.allocator,
        pane.pane(),
        .{ .cols = 1, .rows = 24, .cell_w = 8, .cell_h = 16 },
        .{},
        &table,
        max_snapshot,
    ));
    try testing.expectError(error.InvalidViewSize, attach.begin(
        testing.allocator,
        pane.pane(),
        .{ .cols = 80, .rows = 0, .cell_w = 8, .cell_h = 16 },
        .{},
        &table,
        max_snapshot,
    ));
    try testing.expectError(error.InvalidWindow, attach.begin(
        testing.allocator,
        pane.pane(),
        good,
        .{ .opted_in = true, .window = subscriptions.min_window - 1 },
        &table,
        max_snapshot,
    ));
    try testing.expectError(error.InvalidWindow, attach.begin(
        testing.allocator,
        pane.pane(),
        good,
        .{ .opted_in = true, .window = subscriptions.max_window + 1 },
        &table,
        max_snapshot,
    ));
    try testing.expectError(error.ScreenOnlyUnsupported, attach.begin(
        testing.allocator,
        pane.pane(),
        good,
        .{ .screen_only = true },
        &table,
        max_snapshot,
    ));
    try testing.expectEqual(@as(usize, 0), pane.apply_calls);
    try testing.expectEqual(@as(usize, 0), pane.snapshot_calls);
    try testing.expectEqual(@as(usize, 0), table.count);
}

test "screen-only attach uses the READY prefix and publishes a windowed stream" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");
    _ = try pane.writeEvent(" more");
    pane.epoch = 9;

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const view: attach.ViewSize = .{ .cols = 100, .rows = 30, .cell_w = 9, .cell_h = 18 };
    var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
        .screen_only = true,
    }, &table, max_snapshot);
    defer attachment.deinit();

    try testing.expectEqual(FakePane.Step.ready, pane.last_step);
    try testing.expectEqual(@as(usize, 1), pane.apply_calls);
    try testing.expectEqual(@as(usize, 1), pane.ready_calls);
    try testing.expectEqual(@as(usize, 0), pane.snapshot_calls);
    try testing.expect(attachment.prefix_only);
    try testing.expectEqual(@as(u8, 0x01), attachment.beginFlags());
    try testing.expectEqual(pane.sequence, attachment.sequence);

    var begin_buffer: [20]u8 = undefined;
    const begin = try attachment.encodeBegin(&begin_buffer);
    const header = try protocol.encodeHeader(.{
        .message_type = .snapshot_begin,
        .flags = attachment.beginFlags(),
        .stream_id = attachment.stream_id,
        .sequence = attachment.sequence,
        .payload = begin,
    });
    const decoded = try protocol.decodeHeader(&header, protocol.limits.frame_payload_max);
    try testing.expect(decoded.prefixOnly());

    const bytes = try joinEncoded(testing.allocator, &attachment.snapshot);
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings(pane.log.items[0..3], bytes);
    try testing.expectEqual(@as(usize, 1), table.count);
}

test "a slow-client overflow reattaches with a READY prefix" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);
    const original = try table.allocate(true, subscriptions.min_window, pane.sequence);

    var slow = slow_clients.Table.init(.{ .per_subscription_bytes = 4, .per_client_bytes = 16 });
    defer slow.deinit(testing.allocator);
    try slow.add(original);

    const append = try slow.append(testing.allocator, original, pane.sequence, "0123456789", 1_000);
    const overflow = switch (append) {
        .overflow => |value| value,
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(original, overflow.stream_id);
    const due = slow.takeDue(overflow.retry_at_ms).?;
    try testing.expectEqual(original, due.stream_id);

    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
        .screen_only = true,
    }, &table, max_snapshot);
    defer attachment.deinit();

    try testing.expect(attachment.prefix_only);
    try testing.expectEqual(@as(u8, 0x01), attachment.beginFlags());
    try slow.reattach(due.stream_id, attachment.stream_id);
    try testing.expectEqual(@as(usize, 0), slow.pendingBytes(attachment.stream_id));
}

test "a pane without a READY encoder rejects screen-only attach before resizing" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    var unsupported = pane.pane();
    unsupported.encodeReadySnapshot = null;
    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    try testing.expectError(error.ScreenOnlyUnsupported, attach.begin(
        testing.allocator,
        unsupported,
        view,
        .{ .opted_in = true, .window = subscriptions.min_window, .screen_only = true },
        &table,
        max_snapshot,
    ));
    try testing.expectEqual(@as(usize, 0), pane.apply_calls);
    try testing.expectEqual(@as(usize, 0), table.count);
}

test "a failed snapshot or exhausted table leaves the size applied and no stream" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const view: attach.ViewSize = .{ .cols = 90, .rows = 20, .cell_w = 8, .cell_h = 16 };
    try testing.expectError(error.LimitExceeded, attach.begin(
        testing.allocator,
        pane.pane(),
        view,
        .{},
        &table,
        1,
    ));
    try testing.expectEqual(@as(usize, 1), pane.apply_calls);
    try testing.expectEqual(@as(usize, 1), pane.snapshot_calls);
    try testing.expectEqual(@as(usize, 0), table.count);

    for (0..subscriptions.max_streams) |_| {
        _ = try table.allocate(false, 0, 0);
    }
    try testing.expectError(error.StreamLimit, attach.begin(
        testing.allocator,
        pane.pane(),
        view,
        .{},
        &table,
        max_snapshot,
    ));
    try testing.expectEqual(subscriptions.max_streams, table.count);
}

test "compressed attach declares the plain length and shrinks the chunks" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    var line: [1200]u8 = undefined;
    const pattern = "history history history history history history\r\n";
    for (&line, 0..) |*byte, index| byte.* = pattern[index % pattern.len];
    _ = try pane.writeEvent(&line);

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
        .compression = true,
    }, &table, max_snapshot);
    defer attachment.deinit();

    try testing.expect(attachment.compressed);
    try testing.expectEqual(@as(usize, line.len), attachment.snapshot_length);
    try testing.expect(attachment.snapshot.len < line.len);
    try testing.expectEqual(@as(u8, protocol.snapshot_compressed), attachment.beginFlags());

    const compressed = try joinEncoded(testing.allocator, &attachment.snapshot);
    defer testing.allocator.free(compressed);
    const restored = try protocol.compression.decompress(testing.allocator, compressed, line.len);
    defer testing.allocator.free(restored);
    try testing.expectEqualStrings(&line, restored);

    var begin_buffer: [20]u8 = undefined;
    const begin = try attachment.encodeBegin(&begin_buffer);
    const decoded = (try protocol.binary.decode(.snapshot_begin, begin)).snapshot_begin;
    try testing.expectEqual(@as(u64, line.len), decoded.length);
}

test "compression combines with READY-only catch-up" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history history history history history history");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
        .screen_only = true,
        .compression = true,
    }, &table, max_snapshot);
    defer attachment.deinit();

    try testing.expect(attachment.prefix_only);
    // The fake READY prefix is three bytes, so compression correctly falls
    // back to the plain transfer.
    try testing.expect(!attachment.compressed);
    try testing.expectEqual(protocol.snapshot_prefix_only, attachment.beginFlags());
    const restored = try joinEncoded(testing.allocator, &attachment.snapshot);
    defer testing.allocator.free(restored);
    try testing.expectEqualStrings(pane.log.items[0..3], restored);
}

test "incompressible snapshots fall back to an uncompressed transfer" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    var noise: [512]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x5051342e);
    prng.random().bytes(&noise);
    _ = try pane.writeEvent(&noise);

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);
    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
        .compression = true,
    }, &table, max_snapshot);
    defer attachment.deinit();

    try testing.expect(!attachment.compressed);
    try testing.expectEqual(@as(u8, 0), attachment.beginFlags());
    try testing.expectEqual(@as(usize, noise.len), attachment.snapshot_length);
}

test "compression requires an opted-in window" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);
    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    try testing.expectError(error.CompressionRequiresWindow, attach.begin(
        testing.allocator,
        pane.pane(),
        view,
        .{ .compression = true },
        &table,
        max_snapshot,
    ));
    try testing.expectEqual(@as(usize, 0), pane.apply_calls);
    try testing.expectEqual(@as(usize, 0), table.count);
}

test "clipboard write opt-in requires a windowed attach and stays off by default" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);
    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    try testing.expectError(error.ClipboardRequiresWindow, attach.begin(
        testing.allocator,
        pane.pane(),
        view,
        .{ .clipboard_write = true },
        &table,
        max_snapshot,
    ));
    try testing.expectEqual(@as(usize, 0), table.count);

    var default_attach = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
    }, &table, max_snapshot);
    defer default_attach.deinit();
    try testing.expect(!default_attach.clipboard_write);

    var opted_in = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
        .clipboard_write = true,
    }, &table, max_snapshot);
    defer opted_in.deinit();
    try testing.expect(opted_in.clipboard_write);
}

test "begin releases its snapshot at every allocation failure site" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseBeginAllocations, .{});
}

fn exerciseBeginAllocations(allocator: std.mem.Allocator) !void {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("some history that spans more than one chunk when it grows");
    _ = try pane.writeEvent(" and more");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const view: attach.ViewSize = .{ .cols = 120, .rows = 40, .cell_w = 0, .cell_h = 0 };
    var attachment = attach.begin(allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.default_window,
    }, &table, max_snapshot) catch |err| {
        try testing.expectEqual(@as(usize, 0), table.count);
        return err;
    };
    defer attachment.deinit();
    try testing.expectEqual(@as(usize, 1), table.count);
}

test "legacy and opt-in attach keep their separate stream id classes" {
    var pane: FakePane = .{ .allocator = testing.allocator };
    defer pane.deinit();
    _ = try pane.writeEvent("history");
    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);

    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
    var legacy = try attach.begin(testing.allocator, pane.pane(), view, .{}, &table, max_snapshot);
    defer legacy.deinit();
    var opted = try attach.begin(testing.allocator, pane.pane(), view, .{
        .opted_in = true,
        .window = subscriptions.min_window,
    }, &table, max_snapshot);
    defer opted.deinit();

    try testing.expectEqual(@as(u64, 2), legacy.stream_id);
    try testing.expectEqual(@as(u64, 1), opted.stream_id);
    try testing.expectEqual(@as(usize, 2), table.count);
}

test "attach during a flood has no gap, duplicate or lost history in 10,000 trials" {
    var prng = std.Random.DefaultPrng.init(0x50352e34);
    const random = prng.random();

    for (0..10_000) |trial| {
        var pane: FakePane = .{ .allocator = testing.allocator };
        defer pane.deinit();
        pane.epoch = random.uintAtMost(u32, 100);

        const pre_writes = random.intRangeAtMost(usize, 1, 12);
        for (0..pre_writes) |_| {
            var buffer: [300]u8 = undefined;
            const length = random.intRangeAtMost(usize, 1, buffer.len);
            random.bytes(buffer[0..length]);
            _ = try pane.writeEvent(buffer[0..length]);
        }

        var table: subscriptions.Table = .{};
        defer table.deinit(testing.allocator);

        const opted_in = random.boolean();
        var attachment = try attach.begin(testing.allocator, pane.pane(), randomViewSize(random), .{
            .opted_in = opted_in,
            .window = subscriptions.min_window,
        }, &table, max_snapshot);
        defer attachment.deinit();

        try testing.expectEqual(FakePane.Step.snapshot, pane.last_step);
        try testing.expectEqual(pane.sequence, attachment.sequence);
        try testing.expectEqual(pane.snapshot_sequence, attachment.sequence);
        try testing.expectEqual(@as(usize, 1), table.count);

        var client = Client.init(testing.allocator, &attachment);
        defer client.deinit();

        const live_after = random.intRangeAtMost(usize, 1, 12);
        var generated: usize = 0;
        var chunks_before_live = random.boolean();

        while (!attachment.finished() or generated < live_after) {
            if (!attachment.finished() and (chunks_before_live or random.boolean())) {
                const chunk = attachment.nextChunk().?;
                try client.onChunk(chunk);
                if (attachment.finished()) {
                    chunks_before_live = false;
                    try client.onEnd();
                }
                continue;
            }
            if (!client.ended) {
                // Force progress to END even when the trial prefers live-first.
                if (attachment.finished()) try client.onEnd();
            }
            if (generated < live_after) {
                var buffer: [300]u8 = undefined;
                const length = random.intRangeAtMost(usize, 1, buffer.len);
                random.bytes(buffer[0..length]);
                const sequence = try pane.writeEvent(buffer[0..length]);
                try client.onLive(sequence, buffer[0..length]);
                generated += 1;
                continue;
            }
            if (!attachment.finished()) continue;
        }

        if (!client.ended) try client.onEnd();
        try testing.expectEqual(@as(usize, attachment.chunkCount()), client.chunks);
        try testing.expectEqual(live_after, client.live_events);
        try testing.expectEqual(pane.sequence + 1, client.next_sequence);
        try testing.expectEqual(pane.snapshot_log_len, client.snapshot.items.len);
        try testing.expectEqualSlices(u8, pane.log.items[0..pane.snapshot_log_len], client.snapshot.items);
        try testing.expectEqualSlices(u8, pane.log.items[pane.snapshot_log_len..], client.live.items);
        try testing.expectEqual(pane.log.items.len, client.snapshot.items.len + client.live.items.len);

        if (trial == 0) try testing.expect(attachment.chunkCount() >= 1);
    }
}

const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

const RealPane = struct {
    authority: *terminal.Authority,
    sequence: u64 = 0,
    epoch: u32 = 3,
    applied: ?terminal.Size = null,

    fn pane(self: *RealPane) attach.Pane {
        return .{
            .context = self,
            .applyViewSize = applyViewSize,
            .sequence = lastSequence,
            .epoch = currentEpoch,
            .encodeSnapshot = encodeSnapshot,
            .encodeReadySnapshot = encodeReadySnapshot,
        };
    }

    fn writeEvent(self: *RealPane, bytes: []const u8) !u64 {
        try self.authority.write(bytes);
        self.sequence += 1;
        return self.sequence;
    }

    fn applyViewSize(context: *anyopaque, size: terminal.Size) attach.PaneError!void {
        const self: *RealPane = @ptrCast(@alignCast(context));
        self.applied = size;
        try self.authority.resize(size);
    }

    fn lastSequence(context: *anyopaque) u64 {
        const self: *RealPane = @ptrCast(@alignCast(context));
        return self.sequence;
    }

    fn currentEpoch(context: *anyopaque) u32 {
        const self: *RealPane = @ptrCast(@alignCast(context));
        return self.epoch;
    }

    fn encodeSnapshot(context: *anyopaque, allocator: std.mem.Allocator, max_bytes: usize) attach.PaneError!Snapshot.Encoded {
        const self: *RealPane = @ptrCast(@alignCast(context));
        return self.authority.encodeSnapshot(allocator, max_bytes);
    }

    fn encodeReadySnapshot(context: *anyopaque, allocator: std.mem.Allocator, max_bytes: usize) attach.PaneError!Snapshot.Encoded {
        const self: *RealPane = @ptrCast(@alignCast(context));
        return self.authority.encodeReadySnapshot(allocator, max_bytes);
    }
};

test "a real terminal snapshot is captured at the attaching view's size and live pages interleave" {
    var prng = std.Random.DefaultPrng.init(0x41545443);
    const random = prng.random();

    for (0..20) |_| {
        var sink: u8 = 0;
        const authority = try terminal.Authority.init(testing.allocator, test_size, test_limits, .{
            .context = &sink,
            .reply = NoCallbacks.reply,
            .effect = NoCallbacks.effect,
        });
        defer authority.deinit();
        var pane: RealPane = .{ .authority = authority };

        const history_rows = random.intRangeAtMost(usize, 1, 120);
        for (0..history_rows) |row| {
            const line = try std.fmt.allocPrint(testing.allocator, "\x1b[3{d}mhistory {d}\x1b[0m\r\n", .{ row % 8, row });
            defer testing.allocator.free(line);
            _ = try pane.writeEvent(line);
        }
        const ready = "prompt$ ";
        _ = try pane.writeEvent(ready);

        var table: subscriptions.Table = .{};
        defer table.deinit(testing.allocator);

        const view: attach.ViewSize = .{
            .cols = random.intRangeAtMost(u16, 60, 140),
            .rows = random.intRangeAtMost(u16, 16, 50),
            .cell_w = 9,
            .cell_h = 18,
        };
        var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
            .opted_in = true,
            .window = subscriptions.min_window,
        }, &table, max_snapshot);
        defer attachment.deinit();
        try testing.expectEqual(@as(?terminal.Size, view.terminalSize()), pane.applied);

        const bytes = try joinEncoded(testing.allocator, &attachment.snapshot);
        defer testing.allocator.free(bytes);
        const mirror = try terminal.Mirror.restore(testing.allocator, bytes, .{
            .grid = view.terminalSize().grid,
            .limits = test_limits,
            .max_encoded_bytes = bytes.len,
            .max_working_bytes = 32 * 1024 * 1024,
        });
        defer mirror.deinit();

        // Live output may arrive between history pages. Apply it to the
        // authoritative terminal and the restoring mirror in the same order.
        var live_events: usize = 0;
        while (true) {
            const writes = random.intRangeAtMost(usize, 0, 3);
            for (0..writes) |_| {
                var buffer: [160]u8 = undefined;
                const line = try std.fmt.bufPrint(&buffer, "\x1b[32mlive {d}\x1b[0m\r\n", .{live_events});
                _ = try pane.writeEvent(line);
                try mirror.write(line);
                live_events += 1;
            }
            if (try mirror.restoreNext() == .finished) break;
        }
        for (0..random.intRangeAtMost(usize, 1, 10)) |_| {
            var buffer: [160]u8 = undefined;
            const line = try std.fmt.bufPrint(&buffer, "\x1b[32mlive {d}\x1b[0m\r\n", .{live_events});
            _ = try pane.writeEvent(line);
            try mirror.write(line);
            live_events += 1;
        }

        try testing.expectEqual(try authority.cursor(), try mirror.cursor());
        const expected = try authority.formatText(testing.allocator, .{ .format = .plain_unwrapped, .max_bytes = 1 << 20 });
        defer testing.allocator.free(expected);
        const actual = try mirror.formatText(testing.allocator, .{ .format = .plain_unwrapped, .max_bytes = 1 << 20 });
        defer testing.allocator.free(actual);
        try testing.expectEqualStrings(expected, actual);
    }
}

fn plainScreen(target: anytype, allocator: std.mem.Allocator) ![]u8 {
    return target.formatText(allocator, .{ .format = .plain, .max_bytes = 1 << 20 });
}

test "a 1 MB/s windowed client keeps a current screen and recovers history" {
    var sink: u8 = 0;
    const authority = try terminal.Authority.init(testing.allocator, test_size, test_limits, .{
        .context = &sink,
        .reply = NoCallbacks.reply,
        .effect = NoCallbacks.effect,
    });
    defer authority.deinit();
    var pane: RealPane = .{ .authority = authority };

    const alphabet = "0123456789abcdef";
    var prng = std.Random.DefaultPrng.init(0x63617463687570);
    const random = prng.random();
    var token: [24]u8 = undefined;
    for (0..4000) |_| {
        for (&token) |*byte| byte.* = alphabet[random.uintLessThan(usize, alphabet.len)];
        _ = try pane.writeEvent("flood ");
        _ = try pane.writeEvent(&token);
        _ = try pane.writeEvent("\r\n");
    }
    _ = try pane.writeEvent("prompt$ ");

    var table: subscriptions.Table = .{};
    defer table.deinit(testing.allocator);
    const view: attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 9, .cell_h = 18 };

    const frames_per_second = 4;
    const seconds = 2;
    var delivered: usize = 0;
    var catch_ups: usize = 0;
    for (0..frames_per_second * seconds) |_| {
        for (0..40) |_| {
            for (&token) |*byte| byte.* = alphabet[random.uintLessThan(usize, alphabet.len)];
            _ = try pane.writeEvent("live ");
            _ = try pane.writeEvent(&token);
            _ = try pane.writeEvent("\r\n");
        }

        var attachment = try attach.begin(testing.allocator, pane.pane(), view, .{
            .opted_in = true,
            .window = subscriptions.min_window,
            .screen_only = true,
        }, &table, max_snapshot);
        defer attachment.deinit();
        try testing.expect(attachment.prefix_only);
        try testing.expectEqual(pane.sequence, attachment.sequence);

        const prefix = try joinEncoded(testing.allocator, &attachment.snapshot);
        defer testing.allocator.free(prefix);
        delivered += prefix.len;

        var full = try authority.encodeSnapshot(testing.allocator, max_snapshot);
        defer full.deinit();
        const full_bytes = try joinEncoded(testing.allocator, &full);
        defer testing.allocator.free(full_bytes);
        try testing.expect(prefix.len * 3 < full_bytes.len);

        const ready_mirror = try terminal.Mirror.restore(testing.allocator, prefix, .{
            .grid = view.terminalSize().grid,
            .limits = test_limits,
            .max_encoded_bytes = prefix.len,
            .max_working_bytes = 16 * 1024 * 1024,
        });
        defer ready_mirror.deinit();
        const full_mirror = try terminal.Mirror.restore(testing.allocator, full_bytes, .{
            .grid = view.terminalSize().grid,
            .limits = test_limits,
            .max_encoded_bytes = full_bytes.len,
            .max_working_bytes = 16 * 1024 * 1024,
        });
        defer full_mirror.deinit();

        try testing.expectEqual(try full_mirror.cursor(), try ready_mirror.cursor());
        const expected = try plainScreen(full_mirror, testing.allocator);
        defer testing.allocator.free(expected);
        const actual = try plainScreen(ready_mirror, testing.allocator);
        defer testing.allocator.free(actual);
        try testing.expectEqualStrings(expected, actual);

        catch_ups += 1;
    }

    try testing.expectEqual(@as(usize, frames_per_second * seconds), catch_ups);
    // Eight complete current-screen refreshes in two seconds fit well inside
    // a 1 MB/s connection.
    try testing.expect(delivered <= 1_000_000 * seconds);

    // A fresh full attach afterward restores the history that the catch-up
    // prefixes deliberately omitted.
    var full = try authority.encodeSnapshot(testing.allocator, max_snapshot);
    defer full.deinit();
    const full_bytes = try joinEncoded(testing.allocator, &full);
    defer testing.allocator.free(full_bytes);
    const mirror = try terminal.Mirror.restore(testing.allocator, full_bytes, .{
        .grid = view.terminalSize().grid,
        .limits = test_limits,
        .max_encoded_bytes = full_bytes.len,
        .max_working_bytes = 32 * 1024 * 1024,
    });
    defer mirror.deinit();
    var history_rows: usize = 0;
    while (true) switch (try mirror.restoreNext()) {
        .history_page => |rows| history_rows += rows,
        .image_pixels => return error.UnexpectedImage,
        .finished => break,
    };
    try testing.expect(history_rows > 0);
}
