const std = @import("std");
const protocol = @import("protocol");
const terminal = @import("terminal");
const attach = @import("attach.zig");
const connection = @import("connection.zig");
const id = @import("id.zig");
const session = @import("session.zig");
const test_support = @import("test-support.zig");
const transport = @import("transport.zig");

const testing = std.testing;
const limits = protocol.limits;
const binary = protocol.binary;

const view: attach.ViewSize = .{ .cols = 40, .rows = 12, .cell_w = 8, .cell_h = 16 };
const machine: id.MachineId = 0x11112222333344445555666677778888;
const pane: u128 = 0xaaaabbbbccccddddeeeeffff00001111;
const stream: u64 = 3;
const epoch: u32 = 7;

const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

fn makeSnapshot(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var sink: u8 = 0;
    const authority = try terminal.Authority.init(allocator, view.terminalSize(), .{
        .continuation_bytes = limits.parser_continuation_max,
        .scrollback_bytes = limits.scrollback_per_pane_max,
        .image_bytes = limits.image_data_per_pane_max,
    }, .{ .context = &sink, .reply = NoCallbacks.reply, .effect = NoCallbacks.effect });
    defer authority.deinit();
    try authority.write(text);
    var encoded = try authority.encodeSnapshot(allocator, 4 * 1024 * 1024);
    defer encoded.deinit();

    const bytes = try allocator.alloc(u8, encoded.len);
    var offset: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[offset..][0..chunk.len], chunk);
        offset += chunk.len;
    }
    return bytes;
}

fn appendFrame(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    message_type: protocol.MessageType,
    stream_id: u64,
    sequence: u64,
    payload: []const u8,
) !void {
    const length = try protocol.encodedLen(payload.len);
    const bytes = try allocator.alloc(u8, length);
    defer allocator.free(bytes);
    _ = try protocol.encode(bytes, .{
        .message_type = message_type,
        .stream_id = stream_id,
        .sequence = sequence,
        .payload = payload,
    });
    try list.appendSlice(allocator, bytes);
}

fn appendWelcome(list: *std.ArrayList(u8), allocator: std.mem.Allocator) !void {
    const payload = try protocol.handshake.encodeWelcome(allocator, &.{
        .daemon_id = @splat(9),
        .engine_build_id = connection.engine_build_id,
        .limits = .{},
    });
    defer allocator.free(payload);
    try appendFrame(list, allocator, .welcome, 0, 0, payload);
}

fn appendAttachResponse(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    request_id: u64,
    stream_id: u64,
    attach_epoch: u32,
) !void {
    const Result = struct { stream_id: u64, epoch: u32 };
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .request_id = request_id,
        .result = Result{ .stream_id = stream_id, .epoch = attach_epoch },
    }, .{});
    defer allocator.free(payload);
    try appendFrame(list, allocator, .response, 0, 0, payload);
}

fn appendSnapshot(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    begin_sequence: u64,
    attach_epoch: u32,
    bytes: []const u8,
) !void {
    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = attach_epoch,
        .size = view.wire(),
        .length = bytes.len,
    } });
    try appendFrame(list, allocator, .snapshot_begin, stream_id, begin_sequence, begin_payload);

    var offset: usize = 0;
    while (offset < bytes.len) {
        const length = @min(terminal.Snapshot.chunk_bytes, bytes.len - offset);
        try appendFrame(list, allocator, .snapshot_chunk, stream_id, 0, bytes[offset..][0..length]);
        offset += length;
    }
    try appendFrame(list, allocator, .snapshot_end, stream_id, 0, &.{});
}

fn appendAttachResponseWindowed(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    request_id: u64,
    stream_id: u64,
    attach_epoch: u32,
    window: u32,
) !void {
    const Result = struct { stream_id: u64, epoch: u32, output_window_bytes: u32 };
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .request_id = request_id,
        .result = Result{ .stream_id = stream_id, .epoch = attach_epoch, .output_window_bytes = window },
    }, .{});
    defer allocator.free(payload);
    try appendFrame(list, allocator, .response, 0, 0, payload);
}

fn appendSnapshotFlags(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    begin_sequence: u64,
    attach_epoch: u32,
    declared_length: u64,
    flags: u8,
    bytes: []const u8,
) !void {
    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = attach_epoch,
        .size = view.wire(),
        .length = declared_length,
    } });
    try appendFrameFlags(list, allocator, .snapshot_begin, stream_id, begin_sequence, flags, begin_payload);

    var offset: usize = 0;
    while (offset < bytes.len) {
        const length = @min(terminal.Snapshot.chunk_bytes, bytes.len - offset);
        try appendFrame(list, allocator, .snapshot_chunk, stream_id, 0, bytes[offset..][0..length]);
        offset += length;
    }
    try appendFrame(list, allocator, .snapshot_end, stream_id, 0, &.{});
}

fn appendFrameFlags(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    message_type: protocol.MessageType,
    stream_id: u64,
    sequence: u64,
    flags: u8,
    payload: []const u8,
) !void {
    const length = try protocol.encodedLen(payload.len);
    const bytes = try allocator.alloc(u8, length);
    defer allocator.free(bytes);
    _ = try protocol.encode(bytes, .{
        .message_type = message_type,
        .flags = flags,
        .stream_id = stream_id,
        .sequence = sequence,
        .payload = payload,
    });
    try list.appendSlice(allocator, bytes);
}

fn writtenFrames(
    allocator: std.mem.Allocator,
    bytes: []const u8,
    out: *std.ArrayList(protocol.Frame),
) !void {
    var decoder: protocol.Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(allocator);
    var rest: []const u8 = bytes;
    while (try decoder.next(allocator, &rest)) |frame| try out.append(allocator, frame);
}

fn freeFrames(allocator: std.mem.Allocator, frames: *std.ArrayList(protocol.Frame)) void {
    for (frames.items) |frame| frame.deinit(allocator);
    frames.deinit(allocator);
}

fn lastAck(allocator: std.mem.Allocator, bytes: []const u8) !?binary.OutputAck {
    var frames: std.ArrayList(protocol.Frame) = .empty;
    defer freeFrames(allocator, &frames);
    try writtenFrames(allocator, bytes, &frames);
    var result: ?binary.OutputAck = null;
    for (frames.items) |frame| {
        if (frame.header.message_type != .output_ack) continue;
        result = (try binary.decode(.output_ack, frame.payload)).output_ack;
    }
    return result;
}

fn containsInput(allocator: std.mem.Allocator, bytes: []const u8) !bool {
    var frames: std.ArrayList(protocol.Frame) = .empty;
    defer freeFrames(allocator, &frames);
    try writtenFrames(allocator, bytes, &frames);
    for (frames.items) |frame| {
        if (frame.header.message_type == .input) return true;
    }
    return false;
}

fn appendOutput(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    sequence: u64,
    bytes: []const u8,
) !void {
    try appendFrame(list, allocator, .output, stream_id, sequence, bytes);
}

fn appendResync(list: *std.ArrayList(u8), allocator: std.mem.Allocator, stream_id: u64) !void {
    var payload: [4]u8 = undefined;
    _ = try binary.encode(&payload, .{ .resync = 1 });
    try appendFrame(list, allocator, .resync, stream_id, 0, &payload);
}

fn buildSessionScript(allocator: std.mem.Allocator, snapshot: []const u8, live: []const u8) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try appendWelcome(&list, allocator);
    try appendAttachResponse(&list, allocator, 0, stream, epoch);
    try appendSnapshot(&list, allocator, stream, 0, epoch, snapshot);
    try appendOutput(&list, allocator, stream, 1, live);
    return list.toOwnedSlice(allocator);
}

const NextConnector = struct {
    next: ?*test_support.Memory = null,

    fn open(context: *anyopaque, allocator: std.mem.Allocator) transport.ConnectError!transport.Transport {
        _ = allocator;
        const self: *NextConnector = @ptrCast(@alignCast(context));
        const memory = self.next orelse return error.Socket;
        self.next = null;
        return memory.transport();
    }

    fn connector(self: *NextConnector) connection.Connector {
        return .{ .context = self, .connect = open };
    }
};

const Report = struct {
    mirror_ready: usize = 0,
    gaps: usize = 0,
    input_incomplete: usize = 0,
    disconnected: usize = 0,
    attached: usize = 0,
    exited: usize = 0,

    fn drain(self: *Report, conn: *connection.Connection) void {
        while (conn.takeEvent()) |event| switch (event) {
            .mirror_ready => self.mirror_ready += 1,
            .gap => self.gaps += 1,
            .input_incomplete => self.input_incomplete += 1,
            .disconnected => self.disconnected += 1,
            .attached => self.attached += 1,
            .exited => self.exited += 1,
            else => {},
        };
    }
};

fn pump(conn: *connection.Connection, start: u64, steps: usize, report: *Report) !void {
    var now = start;
    for (0..steps) |_| {
        conn.step(now);
        report.drain(conn);
        now += 1000;
    }
}

fn mirrorText(conn: *connection.Connection, allocator: std.mem.Allocator) ![]u8 {
    const mirror = conn.mirror() orelse return error.NoMirror;
    return mirror.formatText(allocator, .{ .format = .plain_unwrapped, .max_bytes = 1 << 20 });
}

fn boundaryOffsets(allocator: std.mem.Allocator, script: []const u8) ![]usize {
    var offsets: std.ArrayList(usize) = .empty;
    errdefer offsets.deinit(allocator);
    try offsets.append(allocator, 0);

    var decoder: protocol.Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(allocator);
    var rest: []const u8 = script;
    var start: usize = 0;
    while (try decoder.next(allocator, &rest)) |frame| {
        defer frame.deinit(allocator);
        const end = script.len - rest.len;
        if (start + 1 < end) try offsets.append(allocator, start + 1);
        if (end > 1) try offsets.append(allocator, end - 1);
        try offsets.append(allocator, end);
        start = end;
    }
    try offsets.append(allocator, script.len);
    return offsets.toOwnedSlice(allocator);
}

fn formatSnapshotText(allocator: std.mem.Allocator, snapshot: []const u8) ![]u8 {
    const mirror = try terminal.Mirror.restore(allocator, snapshot, .{
        .grid = .{ .columns = view.cols, .rows = view.rows },
        .limits = .{
            .continuation_bytes = limits.parser_continuation_max,
            .scrollback_bytes = limits.scrollback_per_pane_max,
            .image_bytes = limits.image_data_per_pane_max,
        },
        .max_encoded_bytes = snapshot.len,
        .max_working_bytes = 32 * 1024 * 1024,
    });
    defer mirror.deinit();
    while (true) {
        const step = try mirror.restoreNext();
        if (step == .finished) break;
    }
    return mirror.formatText(allocator, .{ .format = .plain_unwrapped, .max_bytes = 1 << 20 });
}

const FrameSpan = struct {
    start: usize,
    end: usize,
    message_type: protocol.MessageType,
};

fn frameSpans(allocator: std.mem.Allocator, script: []const u8) ![]FrameSpan {
    var spans: std.ArrayList(FrameSpan) = .empty;
    errdefer spans.deinit(allocator);

    var decoder: protocol.Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(allocator);
    var rest: []const u8 = script;
    var start: usize = 0;
    while (try decoder.next(allocator, &rest)) |frame| {
        defer frame.deinit(allocator);
        const end = script.len - rest.len;
        try spans.append(allocator, .{
            .start = start,
            .end = end,
            .message_type = frame.header.message_type,
        });
        start = end;
    }
    return spans.toOwnedSlice(allocator);
}

fn isFrameBoundary(spans: []const FrameSpan, offset: usize, script_len: usize) bool {
    if (offset == 0 or offset == script_len) return true;
    for (spans) |span| {
        if (span.start == offset or span.end == offset) return true;
    }
    return false;
}

fn isSnapshotOffset(spans: []const FrameSpan, offset: usize) bool {
    for (spans) |span| {
        switch (span.message_type) {
            .snapshot_begin, .snapshot_chunk, .snapshot_end => {},
            else => continue,
        }
        if (offset > span.start and offset < span.end) return true;
    }
    return false;
}

const InputSummary = struct {
    frames: usize = 0,
    old: bool = false,
    next: bool = false,
};

fn summarizeInput(
    allocator: std.mem.Allocator,
    bytes: []const u8,
    old_input: []const u8,
    next_input: []const u8,
) !InputSummary {
    var summary: InputSummary = .{};
    var decoder: protocol.Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(allocator);
    var rest: []const u8 = bytes;
    while (try decoder.next(allocator, &rest)) |frame| {
        defer frame.deinit(allocator);
        if (frame.header.message_type != .input) continue;
        summary.frames += 1;
        if (std.mem.eql(u8, frame.payload, old_input)) summary.old = true;
        if (std.mem.eql(u8, frame.payload, next_input)) summary.next = true;
    }
    return summary;
}

const DisconnectStats = struct {
    mid_frame: usize = 0,
    mid_snapshot: usize = 0,
    input_drops: usize = 0,
    recovered: usize = 0,
};

test "1,000 seeded random disconnects recover the screen and never replay input" {
    const snapshot = try makeSnapshot(testing.allocator, "build starting\r\n");
    defer testing.allocator.free(snapshot);
    const script = try buildSessionScript(testing.allocator, snapshot, "build complete\r\n");
    defer testing.allocator.free(script);
    const spans = try frameSpans(testing.allocator, script);
    defer testing.allocator.free(spans);

    const old_input = "make -j8\n";
    const next_input = "echo after\n";

    var prng = std.Random.DefaultPrng.init(0x1708_1ead_5eed);
    const random = prng.random();

    const runs: usize = 1000;
    var stats: DisconnectStats = .{};

    for (0..runs) |_| {
        const input_mode = random.uintLessThan(u8, 4) == 0;

        const first = try test_support.Memory.init(testing.allocator);
        defer first.deinit();
        const recovery = try test_support.Memory.init(testing.allocator);
        defer recovery.deinit();
        try recovery.push(script);
        recovery.setEof(false);

        var next: NextConnector = .{ .next = recovery };
        var conn = try connection.Connection.initAt(testing.allocator, .{
            .machine = machine,
            .attach = .{ .pane_id = pane, .view_size = view },
        }, first.transport(), next.connector(), 1000);
        defer conn.deinit();

        var report: Report = .{};
        var pump_at: u64 = 1000;

        if (input_mode) {
            try first.push(script);
            first.setEof(false);
            try pump(&conn, pump_at, 3, &report);
            try testing.expectEqual(@as(usize, 1), report.mirror_ready);
            try testing.expectEqual(connection.State.ready, conn.state);

            first.clearWritten();
            const frame_length = try protocol.encodedLen(old_input.len);
            first.write_fail_after = random.uintLessThan(usize, frame_length);
            try conn.sendInput(old_input);
            pump_at = 4000;
            try pump(&conn, pump_at, 2, &report);
            try testing.expectEqual(@as(usize, 1), report.input_incomplete);
            stats.input_drops += 1;
            pump_at = 8000;
        } else {
            const cut = random.uintLessThan(usize, script.len + 1);
            try first.push(script[0..cut]);
            first.setEof(true);
            if (!isFrameBoundary(spans, cut, script.len)) stats.mid_frame += 1;
            if (isSnapshotOffset(spans, cut)) stats.mid_snapshot += 1;
            try pump(&conn, pump_at, 8, &report);
        }

        try testing.expectEqual(@as(usize, 1), report.disconnected);
        try testing.expectEqual(connection.State.ready, conn.state);
        try testing.expect(report.mirror_ready >= 1);

        const text = try mirrorText(&conn, testing.allocator);
        defer testing.allocator.free(text);
        try testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "build complete"));
        try testing.expect(std.mem.indexOf(u8, text, "build starting") != null);
        stats.recovered += 1;

        const after_reconnect = try summarizeInput(
            testing.allocator,
            recovery.written(),
            old_input,
            next_input,
        );
        try testing.expect(!after_reconnect.old);

        if (input_mode) {
            try conn.sendInput(next_input);
            try pump(&conn, pump_at + 4000, 2, &report);
            const after_input = try summarizeInput(
                testing.allocator,
                recovery.written(),
                old_input,
                next_input,
            );
            try testing.expectEqual(@as(usize, 1), after_input.frames);
            try testing.expect(after_input.next);
            try testing.expect(!after_input.old);
        } else {
            try testing.expectEqual(@as(usize, 0), after_reconnect.frames);
        }
    }

    try testing.expectEqual(runs, stats.recovered);
    try testing.expect(stats.mid_frame > 0);
    try testing.expect(stats.mid_snapshot > 0);
    try testing.expect(stats.input_drops > runs / 8);
    try testing.expect(stats.input_drops < runs / 2);
}

test "handshake, attach, snapshot and live output produce a consistent mirror" {
    const snapshot = try makeSnapshot(testing.allocator, "hello\r\n");
    defer testing.allocator.free(snapshot);
    const script = try buildSessionScript(testing.allocator, snapshot, "world\r\n");
    defer testing.allocator.free(script);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 3, &report);
    try testing.expect(report.mirror_ready >= 1);
    try testing.expectEqual(@as(usize, 1), report.attached);
    try testing.expectEqual(@as(usize, 0), report.gaps);

    const text = try mirrorText(&conn, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "hello") != null);
    try testing.expect(std.mem.indexOf(u8, text, "world") != null);

    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"method\":\"pane.attach\"") != null);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "client_kind") != null);
}

test "a sequence gap reattaches and replaces the mirror instead of patching it" {
    const old_snapshot = try makeSnapshot(testing.allocator, "old\r\n");
    defer testing.allocator.free(old_snapshot);
    const new_snapshot = try makeSnapshot(testing.allocator, "new\r\n");
    defer testing.allocator.free(new_snapshot);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendWelcome(&script, testing.allocator);
    try appendAttachResponse(&script, testing.allocator, 0, stream, epoch);
    try appendSnapshot(&script, testing.allocator, stream, 0, epoch, old_snapshot);
    try appendOutput(&script, testing.allocator, stream, 1, "old-live\r\n");
    try appendOutput(&script, testing.allocator, stream, 3, "skipped\r\n");

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 1, &report);
    try testing.expectEqual(@as(usize, 1), report.gaps);
    try testing.expect(conn.session.needsAttach());

    const old_text = try mirrorText(&conn, testing.allocator);
    defer testing.allocator.free(old_text);
    try testing.expect(std.mem.indexOf(u8, old_text, "old") != null);
    const generation = conn.session.generation;

    peer.clearWritten();
    try pump(&conn, 3000, 2, &report);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"method\":\"pane.attach\"") != null);
    try testing.expectEqual(generation, conn.session.generation);

    var second: std.ArrayList(u8) = .empty;
    defer second.deinit(testing.allocator);
    try appendAttachResponse(&second, testing.allocator, 1, 5, 8);
    try appendOutput(&second, testing.allocator, stream, 4, "stale-old-stream\r\n");
    try appendSnapshot(&second, testing.allocator, 5, 10, 8, new_snapshot);
    try appendOutput(&second, testing.allocator, 5, 11, "new-live\r\n");
    try peer.push(second.items);

    try pump(&conn, 4000, 2, &report);
    try testing.expect(report.mirror_ready >= 2);
    const new_text = try mirrorText(&conn, testing.allocator);
    defer testing.allocator.free(new_text);
    try testing.expect(std.mem.indexOf(u8, new_text, "new") != null);
    try testing.expect(std.mem.indexOf(u8, new_text, "old") == null);
    try testing.expect(std.mem.indexOf(u8, new_text, "skipped") == null);
    try testing.expect(std.mem.indexOf(u8, new_text, "stale") == null);
}

test "RESYNC ends the subscription and asks for a fresh attach" {
    const snapshot = try makeSnapshot(testing.allocator, "base\r\n");
    defer testing.allocator.free(snapshot);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendWelcome(&script, testing.allocator);
    try appendAttachResponse(&script, testing.allocator, 0, stream, epoch);
    try appendSnapshot(&script, testing.allocator, stream, 0, epoch, snapshot);
    try appendResync(&script, testing.allocator, stream);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 1, &report);
    try testing.expectEqual(@as(usize, 1), report.gaps);
    try testing.expect(conn.session.needsAttach());

    peer.clearWritten();
    try pump(&conn, 3000, 2, &report);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"method\":\"pane.attach\"") != null);
}

test "a windowed attach acknowledges contiguous output and counts only output bytes" {
    const snapshot = try makeSnapshot(testing.allocator, "hello\r\n");
    defer testing.allocator.free(snapshot);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendWelcome(&script, testing.allocator);
    try appendAttachResponseWindowed(&script, testing.allocator, 0, stream, epoch, 65536);
    try appendSnapshot(&script, testing.allocator, stream, 0, epoch, snapshot);
    try appendOutput(&script, testing.allocator, stream, 1, "abc");
    try appendOutput(&script, testing.allocator, stream, 2, "de");

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 3, &report);
    try testing.expect(report.mirror_ready >= 1);

    const ack = (try lastAck(testing.allocator, peer.written())).?;
    try testing.expectEqual(@as(u64, 2), ack.highest_sequence_applied);
    try testing.expectEqual(@as(u64, 5), ack.total_output_bytes_consumed);

    // The attach opts in with the requested window and compression.
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"subscription\":{") != null);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"initial_window_bytes\":4194304") != null);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"compression\":true") != null);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"screen_only\":false") != null);
}

test "the ack headroom is exactly one cumulative acknowledgement frame" {
    var payload: [16]u8 = undefined;
    const encoded = try protocol.binary.encode(&payload, .{ .output_ack = .{
        .highest_sequence_applied = 7,
        .total_output_bytes_consumed = 4096,
    } });
    try testing.expectEqual(connection.ack_frame_len, try protocol.encodedLen(encoded.len));
}

test "a deferred acknowledgement is retried once the transport writes again" {
    const snapshot = try makeSnapshot(testing.allocator, "ready\r\n");
    defer testing.allocator.free(snapshot);
    // The live output exactly exhausts the requested output window, so the
    // daemon has no credit left and sends nothing until it is acknowledged.
    const output_len = 65536 - "abc".len;
    const output = try testing.allocator.alloc(u8, output_len);
    defer testing.allocator.free(output);
    @memset(output, 'a');

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendWelcome(&script, testing.allocator);
    try appendAttachResponseWindowed(&script, testing.allocator, 0, stream, epoch, 65536);
    try appendSnapshot(&script, testing.allocator, stream, 0, epoch, snapshot);
    try appendOutput(&script, testing.allocator, stream, 1, "abc");

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
        .max_outgoing_bytes = 1024,
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 3, &report);
    try testing.expectEqual(@as(usize, 1), report.attached);
    const first_ack = (try lastAck(testing.allocator, peer.written())).?;
    try testing.expectEqual(@as(u64, 1), first_ack.highest_sequence_applied);
    try testing.expectEqual(@as(u64, 3), first_ack.total_output_bytes_consumed);

    // Fill the outgoing queue with one input frame, then stop accepting
    // writes so the acknowledgement cannot be queued yet.
    peer.clearWritten();
    peer.write_chunk = 0;
    const input = try testing.allocator.alloc(u8, 999);
    defer testing.allocator.free(input);
    @memset(input, 'k');
    try conn.sendInput(input);

    var live: std.ArrayList(u8) = .empty;
    defer live.deinit(testing.allocator);
    try appendOutput(&live, testing.allocator, stream, 2, output);
    try peer.push(live.items);
    try pump(&conn, 2000, 1, &report);
    try testing.expectEqual(@as(usize, 0), report.disconnected);

    // The link accepts writes again but the daemon sends no further frame.
    // The ack must go out from the client alone, or the stream stays paused.
    peer.write_chunk = std.math.maxInt(usize);
    try pump(&conn, 3000, 2, &report);
    try testing.expectEqual(@as(usize, 0), report.disconnected);

    const received = try lastAck(testing.allocator, peer.written());
    try testing.expect(received != null);
    if (received) |ack| {
        try testing.expectEqual(@as(u64, 2), ack.highest_sequence_applied);
        try testing.expectEqual(@as(u64, 3 + output_len), ack.total_output_bytes_consumed);
    }
}

fn appendSnapshotBegin(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    begin_sequence: u64,
    attach_epoch: u32,
    bytes: []const u8,
) !void {
    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = attach_epoch,
        .size = view.wire(),
        .length = bytes.len,
    } });
    try appendFrame(list, allocator, .snapshot_begin, stream_id, begin_sequence, begin_payload);
}

fn appendSnapshotRest(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    bytes: []const u8,
) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const length = @min(terminal.Snapshot.chunk_bytes, bytes.len - offset);
        try appendFrame(list, allocator, .snapshot_chunk, stream_id, 0, bytes[offset..][0..length]);
        offset += length;
    }
    try appendFrame(list, allocator, .snapshot_end, stream_id, 0, &.{});
}

fn requestColsForMethod(allocator: std.mem.Allocator, bytes: []const u8, method: protocol.control.Method) ![]u16 {
    var columns: std.ArrayList(u16) = .empty;
    errdefer columns.deinit(allocator);
    var frames: std.ArrayList(protocol.Frame) = .empty;
    defer freeFrames(allocator, &frames);
    try writtenFrames(allocator, bytes, &frames);
    for (frames.items) |frame| {
        if (frame.header.message_type != .request) continue;
        const request = try protocol.control.decodeRequest(allocator, protocol.handshake.version_max, frame);
        defer request.deinit();
        const call = switch (request.outcome) {
            .call => |call| call,
            .rejected => continue,
        };
        if (call.method != method) continue;
        const size = call.params.get("view_size") orelse return error.InvalidResult;
        if (size != .object) return error.InvalidResult;
        const cols = switch (size.object.get("cols") orelse return error.InvalidResult) {
            .integer => |value| if (value >= 0 and value <= std.math.maxInt(u16))
                @as(u16, @intCast(value))
            else
                return error.InvalidResult,
            .number_string => |text| std.fmt.parseInt(u16, text, 10) catch return error.InvalidResult,
            else => return error.InvalidResult,
        };
        try columns.append(allocator, cols);
    }
    return columns.toOwnedSlice(allocator);
}

fn attachRequestCols(allocator: std.mem.Allocator, bytes: []const u8) ![]u16 {
    return requestColsForMethod(allocator, bytes, .@"pane.attach");
}

fn resizeRequestCols(allocator: std.mem.Allocator, bytes: []const u8) ![]u16 {
    return requestColsForMethod(allocator, bytes, .@"pane.resize");
}

fn appendEmptyResponse(list: *std.ArrayList(u8), allocator: std.mem.Allocator, request_id: u64) !void {
    const payload = try std.fmt.allocPrint(allocator, "{{\"request_id\":{d},\"result\":{{}}}}", .{request_id});
    defer allocator.free(payload);
    try appendFrame(list, allocator, .response, 0, 0, payload);
}

fn appendErrorResponse(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    request_id: u64,
    code: []const u8,
    message: []const u8,
) !void {
    const payload = try std.fmt.allocPrint(
        allocator,
        "{{\"request_id\":{d},\"error\":{{\"code\":\"{s}\",\"message\":\"{s}\"}}}}",
        .{ request_id, code, message },
    );
    defer allocator.free(payload);
    try appendFrame(list, allocator, .response, 0, 0, payload);
}

fn appendResizeFrame(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    sequence: u64,
    size: attach.ViewSize,
) !void {
    var payload: [protocol.binary.Size.wire_len]u8 = undefined;
    const encoded = try protocol.binary.encode(&payload, .{ .resize = size.wire() });
    try appendFrame(list, allocator, .resize, stream_id, sequence, encoded);
}

test "a size change during an attach waits for the response and applies the latest size" {
    const view_41: attach.ViewSize = .{ .cols = 41, .rows = 12, .cell_w = 8, .cell_h = 16 };
    const view_42: attach.ViewSize = .{ .cols = 42, .rows = 12, .cell_w = 8, .cell_h = 16 };
    const snapshot = try makeSnapshot(testing.allocator, "first\r\n");
    defer testing.allocator.free(snapshot);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try appendWelcome(&peer.incoming, testing.allocator);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 1, &report);
    const initial_requested = try attachRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(initial_requested);
    try testing.expectEqualSlices(u16, &.{view.cols}, initial_requested);

    // Two layout passes arrive while the first request is still unanswered.
    // They must not replace the pending request or disconnect on its reply.
    peer.clearWritten();
    try conn.setAttach(.{ .pane_id = pane, .view_size = view_41 }, 2000);
    try conn.setAttach(.{ .pane_id = pane, .view_size = view_42 }, 2000);
    try testing.expectEqual(@as(usize, 0), peer.written().len);

    var first: std.ArrayList(u8) = .empty;
    defer first.deinit(testing.allocator);
    try appendAttachResponse(&first, testing.allocator, 0, stream, epoch);
    try appendSnapshot(&first, testing.allocator, stream, 0, epoch, snapshot);
    try peer.push(first.items);
    try pump(&conn, 3000, 1, &report);
    try testing.expectEqual(@as(usize, 0), report.disconnected);
    try testing.expectEqual(@as(usize, 0), report.gaps);

    const follow_up_attach = try attachRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(follow_up_attach);
    try testing.expectEqual(@as(usize, 0), follow_up_attach.len);
    const follow_up = try resizeRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(follow_up);
    try testing.expectEqualSlices(u16, &.{view_42.cols}, follow_up);

    var second: std.ArrayList(u8) = .empty;
    defer second.deinit(testing.allocator);
    try appendEmptyResponse(&second, testing.allocator, 1);
    try appendResizeFrame(&second, testing.allocator, stream, 1, view_42);
    try peer.push(second.items);
    try pump(&conn, 4000, 2, &report);
    try testing.expectEqual(@as(usize, 0), report.disconnected);
    try testing.expectEqual(@as(usize, 0), report.gaps);
    try testing.expectEqual(@as(usize, 1), report.attached);
    try testing.expectEqual(connection.State.ready, conn.state);
    try testing.expectEqual(view_42.cols, conn.session.view_size.cols);
    try testing.expectEqual(view_42.cols, conn.attached_size.cols);
}

test "a size change during a snapshot does not discard it" {
    const view_42: attach.ViewSize = .{ .cols = 42, .rows = 12, .cell_w = 8, .cell_h = 16 };
    const snapshot = try makeSnapshot(testing.allocator, "first\r\n");
    defer testing.allocator.free(snapshot);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try appendWelcome(&peer.incoming, testing.allocator);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 1, &report);
    peer.clearWritten();

    var opening: std.ArrayList(u8) = .empty;
    defer opening.deinit(testing.allocator);
    try appendAttachResponse(&opening, testing.allocator, 0, stream, epoch);
    try appendSnapshotBegin(&opening, testing.allocator, stream, 0, epoch, snapshot);
    try peer.push(opening.items);
    try pump(&conn, 2000, 1, &report);
    try testing.expectEqual(session.State.snapshotting, conn.session.state);

    // A layout pass during a snapshot must not throw it away; the newest size
    // follows via pane.resize after the screen is restored.
    try conn.setAttach(.{ .pane_id = pane, .view_size = view_42 }, 3000);
    try testing.expectEqual(@as(usize, 0), peer.written().len);

    var rest: std.ArrayList(u8) = .empty;
    defer rest.deinit(testing.allocator);
    try appendSnapshotRest(&rest, testing.allocator, stream, snapshot);
    try peer.push(rest.items);
    try pump(&conn, 4000, 1, &report);
    try testing.expectEqual(@as(usize, 0), report.disconnected);
    const reattaches = try attachRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(reattaches);
    try testing.expectEqual(@as(usize, 0), reattaches.len);
    const requested = try resizeRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(requested);
    try testing.expectEqualSlices(u16, &.{view_42.cols}, requested);
}

test "a live resize keeps the stream and falls back to reattach if unsupported" {
    const view_50: attach.ViewSize = .{ .cols = 50, .rows = 14, .cell_w = 8, .cell_h = 16 };
    const view_60: attach.ViewSize = .{ .cols = 60, .rows = 16, .cell_w = 8, .cell_h = 16 };
    const view_70: attach.ViewSize = .{ .cols = 70, .rows = 18, .cell_w = 8, .cell_h = 16 };
    const snapshot = try makeSnapshot(testing.allocator, "live\r\n");
    defer testing.allocator.free(snapshot);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendWelcome(&script, testing.allocator);
    try appendAttachResponse(&script, testing.allocator, 0, stream, epoch);
    try appendSnapshot(&script, testing.allocator, stream, 0, epoch, snapshot);
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 3, &report);
    try testing.expect(conn.session.isLive());
    peer.clearWritten();

    // Two drags while the first resize is in flight coalesce to one follow-up.
    try conn.setAttach(.{ .pane_id = pane, .view_size = view_50 }, 2000);
    try conn.setAttach(.{ .pane_id = pane, .view_size = view_60 }, 2000);
    try pump(&conn, 2000, 1, &report);
    const first_resizes = try resizeRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(first_resizes);
    try testing.expectEqualSlices(u16, &.{view_50.cols}, first_resizes);

    peer.clearWritten();
    var reply: std.ArrayList(u8) = .empty;
    defer reply.deinit(testing.allocator);
    try appendEmptyResponse(&reply, testing.allocator, 1);
    try appendResizeFrame(&reply, testing.allocator, stream, 1, view_50);
    try appendOutput(&reply, testing.allocator, stream, 2, "kept\r\n");
    try peer.push(reply.items);
    try pump(&conn, 2100, 2, &report);
    const second_resizes = try resizeRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(second_resizes);
    try testing.expectEqualSlices(u16, &.{view_60.cols}, second_resizes);
    try testing.expectEqual(@as(usize, 1), report.attached);
    const text = try mirrorText(&conn, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "kept") != null);

    // An older daemon answering unsupported triggers one fallback reattach.
    peer.clearWritten();
    var unsupported_reply: std.ArrayList(u8) = .empty;
    defer unsupported_reply.deinit(testing.allocator);
    try appendErrorResponse(&unsupported_reply, testing.allocator, 2, "unsupported", "Not implemented.");
    try peer.push(unsupported_reply.items);
    try pump(&conn, 2200, 2, &report);
    const fallback_attaches = try attachRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(fallback_attaches);
    try testing.expectEqualSlices(u16, &.{view_60.cols}, fallback_attaches);
    try testing.expect(!conn.resize_supported);

    // Once disabled, later size changes skip pane.resize.
    try conn.setAttach(.{ .pane_id = pane, .view_size = view_70 }, 2300);
    const skipped_resizes = try resizeRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(skipped_resizes);
    try testing.expectEqual(@as(usize, 0), skipped_resizes.len);
}

test "a pane change during an attach ignores the old reply and attaches the new pane" {
    const other_pane: u128 = pane + 1;
    const snapshot = try makeSnapshot(testing.allocator, "first\r\n");
    defer testing.allocator.free(snapshot);
    const second_snapshot = try makeSnapshot(testing.allocator, "second\r\n");
    defer testing.allocator.free(second_snapshot);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try appendWelcome(&peer.incoming, testing.allocator);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 1, &report);
    const initial_requested = try attachRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(initial_requested);
    try testing.expectEqualSlices(u16, &.{view.cols}, initial_requested);

    peer.clearWritten();
    try conn.setAttach(.{ .pane_id = other_pane, .view_size = view }, 2000);
    try testing.expectEqual(@as(usize, 0), peer.written().len);

    var stale: std.ArrayList(u8) = .empty;
    defer stale.deinit(testing.allocator);
    try appendAttachResponse(&stale, testing.allocator, 0, stream, epoch);
    try appendSnapshot(&stale, testing.allocator, stream, 0, epoch, snapshot);
    try peer.push(stale.items);
    try pump(&conn, 3000, 1, &report);
    try testing.expectEqual(@as(usize, 0), report.attached);
    try testing.expectEqual(@as(usize, 0), report.disconnected);
    try testing.expectEqual(other_pane, conn.session.pane_id);

    const follow_up = try attachRequestCols(testing.allocator, peer.written());
    defer testing.allocator.free(follow_up);
    try testing.expectEqualSlices(u16, &.{view.cols}, follow_up);

    var fresh: std.ArrayList(u8) = .empty;
    defer fresh.deinit(testing.allocator);
    try appendAttachResponse(&fresh, testing.allocator, 1, 5, 8);
    try appendSnapshot(&fresh, testing.allocator, 5, 20, 8, second_snapshot);
    try peer.push(fresh.items);
    try pump(&conn, 4000, 2, &report);
    try testing.expectEqual(@as(usize, 1), report.attached);
    try testing.expectEqual(@as(usize, 0), report.disconnected);
}

test "a gap catches up with the READY prefix and fetches history only on demand" {
    const snapshot = try makeSnapshot(testing.allocator, "history\r\nlive\r\n");
    defer testing.allocator.free(snapshot);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendWelcome(&script, testing.allocator);
    try appendAttachResponseWindowed(&script, testing.allocator, 0, stream, epoch, 65536);
    try appendSnapshot(&script, testing.allocator, stream, 0, epoch, snapshot);
    try appendOutput(&script, testing.allocator, stream, 1, "live\r\n");
    try appendOutput(&script, testing.allocator, stream, 3, "skipped\r\n");

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 1, &report);
    try testing.expectEqual(@as(usize, 1), report.gaps);

    peer.clearWritten();
    try pump(&conn, 2000, 2, &report);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"screen_only\":true") != null);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"initial_window_bytes\":65536") != null);

    var catch_up: std.ArrayList(u8) = .empty;
    defer catch_up.deinit(testing.allocator);
    try appendAttachResponseWindowed(&catch_up, testing.allocator, 1, 5, 8, 65536);
    try appendSnapshotFlags(&catch_up, testing.allocator, 5, 10, 8, snapshot.len, protocol.snapshot_prefix_only, snapshot);
    try peer.push(catch_up.items);

    try pump(&conn, 3000, 2, &report);
    try testing.expect(report.mirror_ready >= 2);
    try testing.expect(conn.isScreenOnly());

    try conn.requestHistory();
    peer.clearWritten();
    try pump(&conn, 4000, 2, &report);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"screen_only\":false") != null);

    var full: std.ArrayList(u8) = .empty;
    defer full.deinit(testing.allocator);
    try appendAttachResponseWindowed(&full, testing.allocator, 2, 7, 9, 65536);
    try appendSnapshot(&full, testing.allocator, 7, 20, 9, snapshot);
    try peer.push(full.items);

    try pump(&conn, 5000, 2, &report);
    try testing.expect(report.mirror_ready >= 3);
    try testing.expect(!conn.isScreenOnly());
}

test "a compressed snapshot restores after decompression" {
    var plain: [4096]u8 = undefined;
    const pattern = "compressed history screen bytes; compressed history screen bytes\r\n";
    for (&plain, 0..) |*byte, index| byte.* = pattern[index % pattern.len];
    const snapshot = try makeSnapshot(testing.allocator, &plain);
    defer testing.allocator.free(snapshot);

    const compressed = try protocol.compression.compress(
        testing.allocator,
        snapshot,
        protocol.compression.compressedBound(snapshot.len),
    );
    defer testing.allocator.free(compressed);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendWelcome(&script, testing.allocator);
    try appendAttachResponseWindowed(&script, testing.allocator, 0, stream, epoch, 65536);
    try appendSnapshotFlags(
        &script,
        testing.allocator,
        stream,
        0,
        epoch,
        snapshot.len,
        protocol.snapshot_compressed,
        compressed,
    );

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 2, &report);
    try testing.expect(report.mirror_ready >= 1);
    try testing.expect(!conn.isScreenOnly());

    const text = try mirrorText(&conn, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "compressed history") != null);
}

test "an incomplete input frame is reported and never replayed" {
    const snapshot = try makeSnapshot(testing.allocator, "ready\r\n");
    defer testing.allocator.free(snapshot);
    const script = try buildSessionScript(testing.allocator, snapshot, "");
    defer testing.allocator.free(script);

    const first = try test_support.Memory.init(testing.allocator);
    defer first.deinit();
    try first.push(script);
    first.setEof(false);

    const second_script = try buildSessionScript(testing.allocator, snapshot, "");
    defer testing.allocator.free(second_script);
    const second = try test_support.Memory.init(testing.allocator);
    defer second.deinit();
    try second.push(second_script);
    second.setEof(false);

    var next: NextConnector = .{ .next = second };
    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, first.transport(), next.connector(), 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 2, &report);
    try testing.expect(report.mirror_ready >= 1);

    first.clearWritten();
    first.write_fail_after = first.outgoing.items.len + 4;
    try conn.sendInput("secret");
    try pump(&conn, 2000, 2, &report);
    try testing.expectEqual(@as(usize, 1), report.input_incomplete);

    try pump(&conn, 3000, 2, &report);
    try testing.expect(std.mem.indexOf(u8, second.written(), "secret") == null);

    var decoder: protocol.Decoder = .init(limits.frame_payload_max);
    defer decoder.deinit(testing.allocator);
    var rest: []const u8 = second.written();
    while (try decoder.next(testing.allocator, &rest)) |frame| {
        defer frame.deinit(testing.allocator);
        try testing.expect(frame.header.message_type != .input);
    }
}

test "a link drop at any input byte never repeats the input" {
    const snapshot = try makeSnapshot(testing.allocator, "ready\r\n");
    defer testing.allocator.free(snapshot);
    const script = try buildSessionScript(testing.allocator, snapshot, "");
    defer testing.allocator.free(script);
    const next_script = try buildSessionScript(testing.allocator, snapshot, "");
    defer testing.allocator.free(next_script);

    const input = "secret";
    const frame_length = try protocol.encodedLen(input.len);

    var offset: usize = 0;
    while (offset < frame_length) : (offset += 1) {
        const first = try test_support.Memory.init(testing.allocator);
        defer first.deinit();
        try first.push(script);
        first.setEof(false);

        const second = try test_support.Memory.init(testing.allocator);
        defer second.deinit();
        try second.push(next_script);
        second.setEof(false);

        var next: NextConnector = .{ .next = second };
        var conn = try connection.Connection.initAt(testing.allocator, .{
            .machine = machine,
            .attach = .{ .pane_id = pane, .view_size = view },
        }, first.transport(), next.connector(), 1000);
        defer conn.deinit();

        var report: Report = .{};
        try pump(&conn, 1000, 2, &report);
        try testing.expect(report.mirror_ready >= 1);

        first.clearWritten();
        first.write_fail_after = offset;
        try conn.sendInput(input);
        try pump(&conn, 2000, 2, &report);
        try testing.expectEqual(@as(usize, 1), report.input_incomplete);

        try pump(&conn, 4000, 3, &report);
        try testing.expect(!try containsInput(testing.allocator, second.written()));
    }
}

test "killing the peer at every byte boundary leaves the client consistent" {
    const snapshot = try makeSnapshot(testing.allocator, "boundary\r\n");
    defer testing.allocator.free(snapshot);
    const script = try buildSessionScript(testing.allocator, snapshot, "tail\r\n");
    defer testing.allocator.free(script);

    const expected = try makeSnapshot(testing.allocator, "boundary\r\ntail\r\n");
    defer testing.allocator.free(expected);
    const expected_text = try formatSnapshotText(testing.allocator, expected);
    defer testing.allocator.free(expected_text);

    const splits = try boundaryOffsets(testing.allocator, script);
    defer testing.allocator.free(splits);

    for (splits) |split| {
        const first = try test_support.Memory.init(testing.allocator);
        defer first.deinit();
        try first.push(script[0..split]);
        first.setEof(true);

        const second = try test_support.Memory.init(testing.allocator);
        defer second.deinit();
        try second.push(script);
        second.setEof(false);

        var next: NextConnector = .{ .next = second };
        var conn = try connection.Connection.initAt(testing.allocator, .{
            .machine = machine,
            .attach = .{ .pane_id = pane, .view_size = view },
        }, first.transport(), next.connector(), 1000);
        defer conn.deinit();

        var report: Report = .{};
        try pump(&conn, 1000, 5, &report);
        try testing.expect(report.mirror_ready >= 1);
        try testing.expect(conn.session.isLive());

        const text = try mirrorText(&conn, testing.allocator);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected_text, text);
    }
}

test "a wrong engine still connects for control but never attaches" {
    const payload = try protocol.handshake.encodeWelcome(testing.allocator, &.{
        .daemon_id = @splat(4),
        .engine_build_id = "different-engine",
        .limits = .{},
    });
    defer testing.allocator.free(payload);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendFrame(&script, testing.allocator, .welcome, 0, 0, payload);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 2, &report);
    try testing.expectEqual(@as(usize, 0), report.attached);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "pane.attach") == null);
    try testing.expect(conn.session.needsAttach());
}

test "the client rejects a daemon selecting an unsupported version" {
    const payload = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .version = 1,
        .daemon_id = "00000000000000000000000000000009",
        .engine_build_id = connection.engine_build_id,
        .limits = protocol.handshake.Limits{},
    }, .{});
    defer testing.allocator.free(payload);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try appendFrame(&script, testing.allocator, .welcome, 0, 0, payload);

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    try pump(&conn, 1000, 2, &report);
    try testing.expectEqual(connection.State.closed, conn.state);
    try testing.expectEqual(@as(usize, 1), report.disconnected);
}

const FailConnector = struct {
    fn open(_: *anyopaque, _: std.mem.Allocator) transport.ConnectError!transport.Transport {
        return error.Socket;
    }

    fn connector() connection.Connector {
        return .{ .context = undefined, .connect = open };
    }
};

test "network return keeps each machine on its own retry phase" {
    var first = try connection.Connection.initAt(testing.allocator, .{
        .machine = 0x10000000000000000000000000000001,
    }, null, FailConnector.connector(), 0);
    defer first.deinit();
    var second = try connection.Connection.initAt(testing.allocator, .{
        .machine = 0x20000000000000000000000000000002,
    }, null, FailConnector.connector(), 0);
    defer second.deinit();

    first.step(0);
    second.step(0);
    first.networkRestored(10_000);
    second.networkRestored(10_000);

    const first_at = first.nextWake(10_000).?;
    const second_at = second.nextWake(10_000).?;
    try testing.expect(first_at >= 10_000 + 250);
    try testing.expect(first_at < 10_000 + 250 + connection.default_reconnect_stagger_ms);
    try testing.expect(second_at >= 10_000 + 250);
    try testing.expect(second_at < 10_000 + 250 + connection.default_reconnect_stagger_ms);
    try testing.expect(first_at != second_at);
}

test "session allocations are all released on every failure path" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseSessionAllocations, .{});
}

fn exerciseSessionAllocations(allocator: std.mem.Allocator) !void {
    const snapshot = try makeSnapshot(testing.allocator, "allocation\r\n");
    defer testing.allocator.free(snapshot);

    var session_state: session.Session = .init(allocator, .{ .pane_id = pane, .view_size = view });
    defer session_state.deinit();
    session_state.beginAttach(stream, epoch);

    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = epoch,
        .size = view.wire(),
        .length = snapshot.len,
    } });
    _ = session_state.onSnapshotBegin(stream, 0, 0, begin_payload);
    _ = try session_state.onSnapshotChunk(stream, snapshot);
    _ = try session_state.onSnapshotEnd(stream);
}
