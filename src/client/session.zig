//! One pane mirror on the client.
//!
//! A mirror is replaced, never patched. Snapshot chunks accumulate off to the
//! side until the complete snapshot can be restored into a fresh terminal;
//! only then does it replace the old mirror. Live events that arrive before
//! the snapshot is complete are buffered and applied in sequence to the new
//! mirror. A gap, bad epoch, short snapshot or overflow discards only the
//! candidate and asks the connection to attach again.

const std = @import("std");
const protocol = @import("protocol");
const terminal = @import("terminal");
const attach = @import("attach.zig");

const limits = protocol.limits;
const binary = protocol.binary;

pub const State = enum {
    idle,
    awaiting_snapshot,
    snapshotting,
    live,
    exited,
    needs_attach,
};

pub const GapReason = enum {
    sequence,
    epoch,
    snapshot_failed,
    snapshot_overflow,
    buffered_overflow,
    resync,
    stream_mismatch,
    apply_failed,
};

pub const Limits = struct {
    max_snapshot_bytes: usize = 64 * 1024 * 1024,
    max_chunk_bytes: usize = limits.snapshot_chunk_max,
    max_buffered_bytes: usize = limits.live_queue_per_subscription_max,
    max_working_bytes: usize = 64 * 1024 * 1024,
    mirror: terminal.Limits = .{
        .continuation_bytes = limits.parser_continuation_max,
        .scrollback_bytes = limits.scrollback_per_pane_max,
        .image_bytes = limits.image_data_per_pane_max,
    },
};

pub const Options = struct {
    pane_id: u128,
    view_size: attach.ViewSize,
    limits: Limits = .{},
};

pub const Update = struct {
    changed: bool = false,
    gap: ?GapReason = null,
};

const Pending = union(enum) {
    output: []const u8,
    resize: binary.Size,
    reset: u32,
    exit: binary.Exit,
};

const Buffered = struct {
    sequence: u64,
    event: Pending,
};

pub const Session = struct {
    allocator: std.mem.Allocator,
    pane_id: u128,
    view_size: attach.ViewSize,
    limits: Limits,

    mirror: ?*terminal.Mirror = null,
    generation: u64 = 0,
    state: State = .idle,

    stream_id: u64 = 0,
    epoch: u32 = 0,
    expected_sequence: u64 = 0,
    exit_status: ?binary.Exit = null,

    snapshot: std.ArrayList(u8) = .empty,
    snapshot_length: u64 = 0,
    snapshot_sequence: u64 = 0,
    snapshot_size: binary.Size = .{ .cols = 2, .rows = 1, .cell_w = 0, .cell_h = 0 },
    /// The current snapshot transfer carries only the renderable READY
    /// prefix and the mirror has no history behind it.
    snapshot_prefix_only: bool = false,
    snapshot_compressed: bool = false,
    screen_only: bool = false,

    /// Highest contiguous sequence and live output byte count the mirror has
    /// applied. Reset at each snapshot boundary; `takeAck` returns them once.
    applied_sequence: u64 = 0,
    applied_output_bytes: u64 = 0,
    ack_pending: bool = false,

    pending: std.ArrayList(Buffered) = .empty,
    pending_bytes: usize = 0,

    pub fn init(allocator: std.mem.Allocator, options: Options) Session {
        return .{
            .allocator = allocator,
            .pane_id = options.pane_id,
            .view_size = options.view_size,
            .limits = options.limits,
        };
    }

    pub fn deinit(self: *Session) void {
        self.clearPending();
        self.pending.deinit(self.allocator);
        self.clearSnapshot();
        self.snapshot.deinit(self.allocator);
        if (self.mirror) |mirror| mirror.deinit();
        self.mirror = null;
        self.* = undefined;
    }

    pub fn needsAttach(self: *const Session) bool {
        return self.state == .idle or self.state == .needs_attach;
    }

    pub fn isLive(self: *const Session) bool {
        return self.state == .live;
    }

    /// Clamps the snapshot and buffering budgets to what the daemon
    /// advertised. Untrusted values can only lower the local ceiling.
    pub fn applyAdvertisedLimits(self: *Session, snapshot_bytes: u64, buffered_bytes: u32) void {
        if (std.math.cast(usize, snapshot_bytes)) |value| {
            self.limits.max_snapshot_bytes = @min(self.limits.max_snapshot_bytes, value);
        }
        self.limits.max_buffered_bytes = @min(self.limits.max_buffered_bytes, buffered_bytes);
    }

    /// The transport is gone. Keep the last mirror for drawing, but discard
    /// every partial frame and buffered event; the next attach starts fresh.
    pub fn disconnected(self: *Session) void {
        self.clearPending();
        self.clearSnapshot();
        self.stream_id = 0;
        self.expected_sequence = 0;
        self.exit_status = null;
        self.state = .idle;
    }

    pub fn beginAttach(self: *Session, stream_id: u64, epoch: u32) void {
        self.clearPending();
        self.clearSnapshot();
        self.stream_id = stream_id;
        self.epoch = epoch;
        self.expected_sequence = 0;
        self.exit_status = null;
        self.applied_sequence = 0;
        self.applied_output_bytes = 0;
        self.ack_pending = false;
        self.state = .awaiting_snapshot;
    }

    /// Return the cumulative acknowledgment once the mirror has advanced.
    /// The caller sends it only after a windowed attach was accepted.
    pub fn takeAck(self: *Session) ?binary.OutputAck {
        if (!self.ack_pending) return null;
        self.ack_pending = false;
        return .{
            .highest_sequence_applied = self.applied_sequence,
            .total_output_bytes_consumed = self.applied_output_bytes,
        };
    }

    /// True when the mirror draws the current screen but has no history.
    pub fn isScreenOnly(self: *const Session) bool {
        return self.screen_only;
    }

    /// Ask the owner to attach again without discarding the current mirror.
    /// A resize that arrives before the first snapshot finishes must also
    /// reattach, otherwise the pane's program keeps the old grid size. The
    /// next snapshot establishes a new boundary; history can follow.
    pub fn requestReattach(self: *Session) void {
        switch (self.state) {
            .live, .exited, .awaiting_snapshot, .snapshotting => self.state = .needs_attach,
            else => {},
        }
    }

    pub fn onSnapshotBegin(
        self: *Session,
        stream_id: u64,
        sequence: u64,
        flags: u8,
        payload: []const u8,
    ) Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        if (self.state != .awaiting_snapshot and self.state != .snapshotting) return self.fail(.sequence);

        const value = binary.decode(.snapshot_begin, payload) catch return self.fail(.snapshot_failed);
        const begin = value.snapshot_begin;
        if (begin.epoch != self.epoch) return self.fail(.epoch);
        if (begin.length > self.limits.max_snapshot_bytes) return self.fail(.snapshot_overflow);
        if (begin.length == 0) return self.fail(.snapshot_failed);

        self.clearSnapshot();
        self.clearPending();
        self.snapshot_length = begin.length;
        self.snapshot_sequence = sequence;
        self.snapshot_size = begin.size;
        self.snapshot_prefix_only = flags & protocol.snapshot_prefix_only != 0;
        self.snapshot_compressed = flags & protocol.snapshot_compressed != 0;
        self.expected_sequence = std.math.add(u64, sequence, 1) catch return self.fail(.sequence);
        self.state = .snapshotting;
        return .{};
    }

    pub fn onSnapshotChunk(self: *Session, stream_id: u64, payload: []const u8) error{OutOfMemory}!Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        if (self.state != .snapshotting) return self.fail(.sequence);
        if (payload.len > self.limits.max_chunk_bytes) return self.fail(.snapshot_overflow);
        const filled: u64 = @intCast(self.snapshot.items.len);
        if (self.snapshot_compressed) {
            const bound = protocol.compression.compressedBound(self.snapshot_length);
            if (filled > bound or payload.len > bound - filled) return self.fail(.snapshot_overflow);
        } else {
            if (filled > self.snapshot_length) return self.fail(.snapshot_overflow);
            const remaining = self.snapshot_length - filled;
            if (payload.len > remaining) return self.fail(.snapshot_overflow);
        }
        try self.snapshot.appendSlice(self.allocator, payload);
        return .{};
    }

    pub fn onSnapshotEnd(self: *Session, stream_id: u64) error{OutOfMemory}!Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        if (self.state != .snapshotting) return self.fail(.sequence);
        if (!self.snapshot_compressed and self.snapshot.items.len != self.snapshot_length)
            return self.fail(.snapshot_failed);

        const plain = if (self.snapshot_compressed)
            protocol.compression.decompress(self.allocator, self.snapshot.items, @intCast(self.snapshot_length)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return self.fail(.snapshot_failed),
            }
        else
            null;
        defer if (plain) |bytes| self.allocator.free(bytes);
        const bytes = if (plain) |value| value else self.snapshot.items;
        if (bytes.len != self.snapshot_length) return self.fail(.snapshot_failed);

        const candidate = terminal.Mirror.restore(self.allocator, bytes, .{
            .grid = .{ .columns = self.snapshot_size.cols, .rows = self.snapshot_size.rows },
            .limits = self.limits.mirror,
            .max_encoded_bytes = self.limits.max_snapshot_bytes,
            .max_working_bytes = self.limits.max_working_bytes,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return self.fail(.snapshot_failed),
        };
        var committed = false;
        defer if (!committed) candidate.deinit();

        if (self.snapshot_prefix_only) {
            candidate.cancelRestore() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return self.fail(.snapshot_failed),
            };
        } else {
            while (true) {
                const step = candidate.restoreNext() catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return self.fail(.snapshot_failed),
                };
                if (step == .finished) break;
            }
        }

        self.applied_sequence = self.snapshot_sequence;
        self.applied_output_bytes = 0;
        self.ack_pending = true;

        var applied_exit = false;
        for (self.pending.items) |buffered| {
            if (buffered.sequence != self.expected_sequence) return self.fail(.sequence);
            switch (buffered.event) {
                .output => |output| candidate.write(output) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return self.fail(.apply_failed),
                },
                .resize => |size| candidate.resize(wireSize(size)) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return self.fail(.apply_failed),
                },
                .reset => candidate.reset() catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return self.fail(.apply_failed),
                },
                .exit => |exit| {
                    self.exit_status = exit;
                    applied_exit = true;
                },
            }
            self.recordApplied(buffered.event);
            if (self.advance()) |reason| return self.fail(reason);
        }

        if (self.mirror) |old| old.deinit();
        self.mirror = candidate;
        committed = true;
        self.generation +|= 1;
        self.screen_only = self.snapshot_prefix_only;
        self.clearPending();
        self.clearSnapshot();
        self.state = if (applied_exit) .exited else .live;
        return .{ .changed = true };
    }

    pub fn onOutput(self: *Session, stream_id: u64, sequence: u64, bytes: []const u8) error{OutOfMemory}!Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        return self.onLiveOrBuffer(.{ .output = bytes }, sequence);
    }

    pub fn onResize(self: *Session, stream_id: u64, sequence: u64, payload: []const u8) error{OutOfMemory}!Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        const value = binary.decode(.resize, payload) catch return self.fail(.snapshot_failed);
        return self.onLiveOrBuffer(.{ .resize = value.resize }, sequence);
    }

    pub fn onReset(self: *Session, stream_id: u64, sequence: u64, payload: []const u8) error{OutOfMemory}!Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        const value = binary.decode(.reset, payload) catch return self.fail(.snapshot_failed);
        return self.onLiveOrBuffer(.{ .reset = value.reset }, sequence);
    }

    pub fn onExit(self: *Session, stream_id: u64, sequence: u64, payload: []const u8) error{OutOfMemory}!Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        const value = binary.decode(.exit, payload) catch return self.fail(.snapshot_failed);
        return self.onLiveOrBuffer(.{ .exit = value.exit }, sequence);
    }

    pub fn onResync(self: *Session, stream_id: u64) Update {
        if (self.stream_id != stream_id) return self.fail(.stream_mismatch);
        return self.fail(.resync);
    }

    fn onLiveOrBuffer(self: *Session, event: Pending, sequence: u64) error{OutOfMemory}!Update {
        switch (self.state) {
            .idle, .needs_attach, .exited => return .{},
            .awaiting_snapshot, .snapshotting => {
                if (try self.buffer(event, sequence)) |reason| return self.fail(reason);
                return .{};
            },
            .live => {
                if (sequence != self.expected_sequence) return self.fail(.sequence);
                if (self.advance()) |reason| return self.fail(reason);
                self.applyLive(event);
                if (self.state == .needs_attach) return .{ .gap = .apply_failed };
                self.recordApplied(event);
                return .{ .changed = true };
            },
        }
    }

    fn buffer(self: *Session, event: Pending, sequence: u64) error{OutOfMemory}!?GapReason {
        const size = switch (event) {
            .output => |bytes| bytes.len,
            else => 16,
        };
        if (size > self.limits.max_buffered_bytes - @min(self.pending_bytes, self.limits.max_buffered_bytes))
            return .buffered_overflow;
        const owned: Pending = switch (event) {
            .output => |bytes| .{ .output = try self.allocator.dupe(u8, bytes) },
            else => event,
        };
        errdefer if (owned == .output) self.allocator.free(@constCast(owned.output));
        try self.pending.append(self.allocator, .{ .sequence = sequence, .event = owned });
        self.pending_bytes += size;
        return null;
    }

    fn applyLive(self: *Session, event: Pending) void {
        const mirror = self.mirror orelse return;
        switch (event) {
            .output => |bytes| mirror.write(bytes) catch {
                _ = self.fail(.apply_failed);
            },
            .resize => |size| mirror.resize(wireSize(size)) catch {
                _ = self.fail(.apply_failed);
            },
            .reset => mirror.reset() catch {
                _ = self.fail(.apply_failed);
            },
            .exit => |exit| {
                self.exit_status = exit;
                self.state = .exited;
            },
        }
    }

    fn advance(self: *Session) ?GapReason {
        self.expected_sequence = std.math.add(u64, self.expected_sequence, 1) catch return .sequence;
        return null;
    }

    fn recordApplied(self: *Session, event: Pending) void {
        switch (event) {
            .output => |bytes| self.applied_output_bytes +|= bytes.len,
            else => {},
        }
        if (self.expected_sequence != 0) self.applied_sequence = self.expected_sequence - 1;
        self.ack_pending = true;
    }

    fn fail(self: *Session, reason: GapReason) Update {
        self.clearPending();
        self.clearSnapshot();
        self.state = .needs_attach;
        return .{ .gap = reason };
    }

    fn clearPending(self: *Session) void {
        for (self.pending.items) |buffered| switch (buffered.event) {
            .output => |bytes| self.allocator.free(@constCast(bytes)),
            else => {},
        };
        self.pending.clearRetainingCapacity();
        self.pending_bytes = 0;
    }

    fn clearSnapshot(self: *Session) void {
        self.snapshot.clearRetainingCapacity();
        self.snapshot_length = 0;
    }
};

const testing = std.testing;

const test_size: attach.ViewSize = .{ .cols = 40, .rows = 12, .cell_w = 8, .cell_h = 16 };

const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

fn makeSnapshot(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var sink: u8 = 0;
    const authority = try terminal.Authority.init(allocator, test_size.terminalSize(), .{
        .continuation_bytes = limits.parser_continuation_max,
        .scrollback_bytes = limits.scrollback_per_pane_max,
        .image_bytes = limits.image_data_per_pane_max,
    }, .{ .context = &sink, .reply = NoCallbacks.reply, .effect = NoCallbacks.effect });
    defer authority.deinit();
    try authority.write(text);
    var encoded = try authority.encodeSnapshot(allocator, 4 * 1024 * 1024);
    defer encoded.deinit();
    return joinChunks(allocator, &encoded);
}

fn joinChunks(allocator: std.mem.Allocator, encoded: *const terminal.Snapshot.Encoded) ![]u8 {
    const bytes = try allocator.alloc(u8, encoded.len);
    var offset: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[offset..][0..chunk.len], chunk);
        offset += chunk.len;
    }
    return bytes;
}

fn wireSize(size: binary.Size) terminal.Size {
    return .{
        .grid = .{ .columns = size.cols, .rows = size.rows },
        .cell_width_px = size.cell_w,
        .cell_height_px = size.cell_h,
    };
}

fn beginPayload(length: u64) [20]u8 {
    var out: [20]u8 = undefined;
    const bytes = binary.encode(&out, .{ .snapshot_begin = .{
        .epoch = 7,
        .size = .{ .cols = test_size.cols, .rows = test_size.rows, .cell_w = 8, .cell_h = 16 },
        .length = length,
    } }) catch unreachable;
    var result: [20]u8 = undefined;
    @memcpy(&result, bytes);
    return result;
}

test "a snapshot builds a mirror and live output continues at N+1" {
    var session: Session = .init(testing.allocator, .{ .pane_id = 1, .view_size = test_size });
    defer session.deinit();

    const snapshot = try makeSnapshot(testing.allocator, "hello\r\n");
    defer testing.allocator.free(snapshot);

    session.beginAttach(3, 7);
    var begin = beginPayload(snapshot.len);
    try testing.expectEqual(@as(?GapReason, null), session.onSnapshotBegin(3, 10, 0, &begin).gap);
    try testing.expectEqual(@as(?GapReason, null), (try session.onSnapshotChunk(3, snapshot)).gap);
    const end = try session.onSnapshotEnd(3);
    try testing.expect(end.changed);
    try testing.expect(session.isLive());

    const live = try session.onOutput(3, 11, "world\r\n");
    try testing.expect(live.changed);

    const text = try session.mirror.?.formatText(testing.allocator, .{
        .format = .plain_unwrapped,
        .max_bytes = 1 << 16,
    });
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "hello") != null);
    try testing.expect(std.mem.indexOf(u8, text, "world") != null);
}

test "live events buffer until the snapshot is complete" {
    var session: Session = .init(testing.allocator, .{ .pane_id = 1, .view_size = test_size });
    defer session.deinit();
    const snapshot = try makeSnapshot(testing.allocator, "base\r\n");
    defer testing.allocator.free(snapshot);

    session.beginAttach(1, 7);
    var begin = beginPayload(snapshot.len);
    _ = session.onSnapshotBegin(1, 4, 0, &begin);
    _ = try session.onOutput(1, 5, "live\r\n");
    _ = try session.onSnapshotChunk(1, snapshot);
    try testing.expect((try session.onSnapshotEnd(1)).changed);

    const text = try session.mirror.?.formatText(testing.allocator, .{
        .format = .plain_unwrapped,
        .max_bytes = 1 << 16,
    });
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "base") != null);
    try testing.expect(std.mem.indexOf(u8, text, "live") != null);
}

test "a sequence gap keeps the old mirror and asks for a new attach" {
    var session: Session = .init(testing.allocator, .{ .pane_id = 1, .view_size = test_size });
    defer session.deinit();
    const snapshot = try makeSnapshot(testing.allocator, "old\r\n");
    defer testing.allocator.free(snapshot);

    session.beginAttach(1, 7);
    var begin = beginPayload(snapshot.len);
    _ = session.onSnapshotBegin(1, 0, 0, &begin);
    _ = try session.onSnapshotChunk(1, snapshot);
    _ = try session.onSnapshotEnd(1);
    const generation = session.generation;

    const update = try session.onOutput(1, 9, "skipped\r\n");
    try testing.expectEqual(GapReason.sequence, update.gap.?);
    try testing.expect(session.needsAttach());
    try testing.expectEqual(generation, session.generation);
    try testing.expect(session.mirror != null);
}

test "a short snapshot never replaces the working mirror" {
    var session: Session = .init(testing.allocator, .{ .pane_id = 1, .view_size = test_size });
    defer session.deinit();
    const snapshot = try makeSnapshot(testing.allocator, "old\r\n");
    defer testing.allocator.free(snapshot);

    session.beginAttach(1, 7);
    var begin = beginPayload(snapshot.len);
    _ = session.onSnapshotBegin(1, 0, 0, &begin);
    _ = try session.onSnapshotChunk(1, snapshot);
    _ = try session.onSnapshotEnd(1);
    const generation = session.generation;

    session.beginAttach(3, 7);
    begin = beginPayload(snapshot.len + 5);
    _ = session.onSnapshotBegin(3, 2, 0, &begin);
    _ = try session.onSnapshotChunk(3, snapshot);
    const update = try session.onSnapshotEnd(3);
    try testing.expectEqual(GapReason.snapshot_failed, update.gap.?);
    try testing.expectEqual(generation, session.generation);
    try testing.expect(session.needsAttach());
}

test "the buffered live limit is enforced before copying" {
    var session: Session = .init(testing.allocator, .{
        .pane_id = 1,
        .view_size = test_size,
        .limits = .{ .max_buffered_bytes = 4 },
    });
    defer session.deinit();
    const snapshot = try makeSnapshot(testing.allocator, "base\r\n");
    defer testing.allocator.free(snapshot);

    session.beginAttach(1, 7);
    var begin = beginPayload(snapshot.len);
    _ = session.onSnapshotBegin(1, 0, 0, &begin);
    const update = try session.onOutput(1, 1, "too large");
    try testing.expectEqual(GapReason.buffered_overflow, update.gap.?);
    try testing.expect(session.needsAttach());
}
