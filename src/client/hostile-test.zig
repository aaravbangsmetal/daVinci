//! P17.7: a remote daemon is untrusted input.
//!
//! Every client decoder and terminal effect reachable from the wire is driven
//! with hostile bytes. The only local results allowed are the documented ones:
//! a bounded mirror, a resynchronization request, a normalized exit status and
//! the connection events in `connection.Event`. Nothing here can open a local
//! URL or file, run a process, read or write the clipboard, or notify without
//! the app asking.

const std = @import("std");
const protocol = @import("protocol");
const terminal = @import("terminal");
const attach = @import("attach.zig");
const connection = @import("connection.zig");
const id = @import("id.zig");
const session = @import("session.zig");
const test_support = @import("test-support.zig");

const testing = std.testing;
const limits = protocol.limits;
const binary = protocol.binary;

const machine: id.MachineId = 0x5031373752454d4f;
const pane: u128 = 0xaaaabbbbccccddddeeeeffff00001111;
const view: attach.ViewSize = .{ .cols = 40, .rows = 12, .cell_w = 8, .cell_h = 16 };
const stream: u64 = 5;
const epoch: u32 = 9;
const seed: u64 = 0x503137372d52454d;

fn appendRandomBytes(list: *std.ArrayList(u8), allocator: std.mem.Allocator, random: std.Random, max: usize) !void {
    var buffer: [512]u8 = undefined;
    const len = random.intRangeAtMost(usize, 0, @min(max, buffer.len));
    random.bytes(buffer[0..len]);
    try list.appendSlice(allocator, buffer[0..len]);
}

/// Writes one frame a daemon would be allowed to send at the frame layer, but
/// with arbitrary payload bytes and often hostile stream and sequence fields.
fn appendHostileFrame(list: *std.ArrayList(u8), allocator: std.mem.Allocator, random: std.Random) !void {
    var payload: [256]u8 = undefined;
    const len = random.intRangeAtMost(usize, 0, payload.len);
    random.bytes(payload[0..len]);

    const message_type = random.enumValue(protocol.MessageType);
    const control = message_type == .request or message_type == .response;
    const stream_zero_seq = message_type == .output_ack or message_type == .clipboard;
    const flags: u8 = if (message_type == .snapshot_begin)
        random.intRangeAtMost(u8, 0, protocol.snapshot_prefix_only | protocol.snapshot_compressed)
    else
        0;
    const stream_id: u64 = if (control)
        0
    else if (stream_zero_seq)
        random.int(u64) | 1
    else
        random.int(u64);
    const sequence: u64 = if (control or stream_zero_seq) 0 else random.int(u64);

    var buffer: [protocol.header_len + 256]u8 = undefined;
    const bytes = protocol.encode(&buffer, .{
        .message_type = message_type,
        .flags = flags,
        .stream_id = stream_id,
        .sequence = sequence,
        .payload = payload[0..len],
    }) catch return;
    try list.appendSlice(allocator, bytes);
}

const Report = struct {
    connected: usize = 0,
    attached: usize = 0,
    mirror_ready: usize = 0,
    gaps: usize = 0,
    exited: usize = 0,
    disconnected: usize = 0,
    closed: usize = 0,

    fn drain(self: *Report, conn: *connection.Connection) void {
        while (conn.takeEvent()) |event| switch (event) {
            .connected => self.connected += 1,
            .attached => self.attached += 1,
            .mirror_ready => self.mirror_ready += 1,
            .gap => self.gaps += 1,
            .exited => self.exited += 1,
            .disconnected => self.disconnected += 1,
            .closed => self.closed += 1,
            else => {},
        };
    }
};

/// A remote daemon can provoke only the client's own bootstrap and pacing
/// messages: HELLO, a pane-attach REQUEST and window acknowledgements. It can
/// never make the connection emit arbitrary frames or local effects.
fn expectOnlyClientControlWrites(allocator: std.mem.Allocator, written: []const u8) !void {
    var decoder = protocol.Decoder.init(limits.frame_payload_max);
    defer decoder.deinit(allocator);

    var input = written;
    while (input.len != 0) {
        const maybe = try decoder.next(allocator, &input);
        const frame = maybe orelse return error.IncompleteClientWrite;
        defer frame.deinit(allocator);
        switch (frame.header.message_type) {
            .hello, .request, .output_ack => {},
            else => return error.UnexpectedClientWrite,
        }
    }
}

fn runConnectionCase(allocator: std.mem.Allocator, random: std.Random, snapshot: []const u8) !void {
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(allocator);

    const scenario = random.enumValue(enum { raw, handshake_raw, ready_frames, attached_frames });
    switch (scenario) {
        .raw => try appendRandomBytes(&script, allocator, random, 512),
        .handshake_raw => {
            try test_support.appendWelcome(&script, allocator);
            try appendRandomBytes(&script, allocator, random, 512);
        },
        .ready_frames => {
            try test_support.appendWelcome(&script, allocator);
            for (0..random.intRangeAtMost(usize, 1, 6)) |_| try appendHostileFrame(&script, allocator, random);
        },
        .attached_frames => {
            try test_support.appendWelcome(&script, allocator);
            try test_support.appendAttachResponse(&script, allocator, 0, stream, epoch);
            try test_support.appendSnapshot(&script, allocator, view, stream, 0, epoch, snapshot);
            try test_support.appendOutput(&script, allocator, stream, 1, "\x07\x1b]0;hostile\x07\x1b]52;c;SGVsbG8=\x07");
            for (0..random.intRangeAtMost(usize, 1, 6)) |_| try appendHostileFrame(&script, allocator, random);
        },
    }

    const peer = try test_support.Memory.init(allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    var conn = try connection.Connection.initAt(allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
        .session_limits = .{
            .max_snapshot_bytes = 1024 * 1024,
            .max_chunk_bytes = 64 * 1024,
            .max_buffered_bytes = 64 * 1024,
            .max_working_bytes = 4 * 1024 * 1024,
        },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    var now: u64 = 1000;
    for (0..16) |_| {
        conn.step(now);
        report.drain(&conn);
        now += 1000;
    }
    peer.setEof(true);
    conn.step(now);
    report.drain(&conn);

    // A hostile stream may close the connection at any point, but it never
    // leaves it in a state the client cannot recover from.
    try testing.expect(conn.state == .closed or conn.state == .ready or conn.state == .handshaking);
    try testing.expect(report.mirror_ready <= 1);
    try testing.expect(report.attached <= 1);
    try expectOnlyClientControlWrites(allocator, peer.written());
}

fn makeSnapshot(allocator: std.mem.Allocator) ![]u8 {
    return test_support.makeSnapshot(allocator, view, "remote\r\n");
}

test "hostile daemon frame streams stay inside the client decoder bounds" {
    const snapshot = try makeSnapshot(testing.allocator);
    defer testing.allocator.free(snapshot);

    var prng = std.Random.DefaultPrng.init(seed);
    for (0..2048) |_| try runConnectionCase(testing.allocator, prng.random(), snapshot);
}

fn exerciseBinaryDecode(random: std.Random) !void {
    const message_type = random.enumValue(protocol.MessageType);
    var payload: [512]u8 = undefined;
    const len = random.intRangeAtMost(usize, 0, payload.len);
    random.bytes(payload[0..len]);
    _ = binary.decode(message_type, payload[0..len]) catch {};
}

fn exerciseHeader(random: std.Random) !void {
    var bytes: [protocol.header_len]u8 = undefined;
    random.bytes(&bytes);
    const max_payload = random.intRangeAtMost(u32, 0, limits.frame_payload_max);
    _ = protocol.decodeHeader(&bytes, max_payload) catch {};
}

/// Starts from a valid message and mutates it, so the fuzzer reaches the
/// schema checks behind the first JSON parse instead of only rejecting junk.
fn mutate(random: std.Random, seed_bytes: []const u8, buffer: []u8) []u8 {
    const len = if (random.boolean())
        seed_bytes.len
    else
        random.intRangeAtMost(usize, 0, seed_bytes.len);
    @memcpy(buffer[0..len], seed_bytes[0..len]);
    for (0..random.intRangeAtMost(usize, 0, 6)) |_| {
        if (len == 0) break;
        buffer[random.uintLessThan(usize, len)] ^= random.int(u8);
    }
    return buffer[0..len];
}

fn exerciseWelcome(allocator: std.mem.Allocator, random: std.Random) !void {
    const seed_json = "{\"version\":0,\"daemon_id\":\"0102030405060708090a0b0c0d0e0f10\"," ++
        "\"engine_build_id\":\"libghostty-vt-1.0.2\",\"limits\":{" ++
        "\"frame_payload_bytes\":1048576,\"clients\":64,\"windows\":64,\"tabs\":512,\"panes\":256," ++
        "\"control_json_depth\":16,\"queued_bytes_per_stream\":4194304,\"queued_bytes_per_client\":16777216," ++
        "\"input_bytes_per_pane\":16777216,\"snapshot_bytes\":67108864," ++
        "\"snapshot_chunk_bytes\":65536,\"image_bytes_per_pane\":67108864}}";
    var payload: [512]u8 = undefined;
    const len = if (random.boolean()) blk: {
        const random_len = random.intRangeAtMost(usize, 0, payload.len);
        random.bytes(payload[0..random_len]);
        break :blk random_len;
    } else blk: {
        break :blk mutate(random, seed_json, &payload).len;
    };
    const frame: protocol.Frame = .{
        .header = .{ .message_type = .welcome, .payload_len = @intCast(len) },
        .payload = payload[0..len],
    };
    if (protocol.handshake.decodeWelcome(allocator, frame)) |welcome| {
        welcome.deinit();
    } else |_| {}
}

fn exerciseResponse(allocator: std.mem.Allocator, random: std.Random) !void {
    const seed_json = "{\"request_id\":0,\"result\":{\"stream_id\":5,\"epoch\":9,\"output_window_bytes\":65536}}";
    var payload: [512]u8 = undefined;
    const len = if (random.boolean()) blk: {
        const random_len = random.intRangeAtMost(usize, 0, payload.len);
        random.bytes(payload[0..random_len]);
        break :blk random_len;
    } else blk: {
        break :blk mutate(random, seed_json, &payload).len;
    };
    const frame: protocol.Frame = .{
        .header = .{ .message_type = .response, .payload_len = @intCast(len) },
        .payload = payload[0..len],
    };
    const pending: protocol.control.PendingRequest = .{
        .request_id = 0,
        .method = .@"pane.attach",
    };
    if (protocol.control.decodeResponse(allocator, protocol.control.v0, frame, pending)) |response| {
        defer response.deinit();
        _ = attach.readResponse(&response) catch {};
    } else |_| {}
}

fn exerciseCompression(allocator: std.mem.Allocator, random: std.Random, compressed_seed: []const u8) !void {
    var payload: [1024]u8 = undefined;
    const len = if (random.boolean()) blk: {
        const random_len = random.intRangeAtMost(usize, 0, payload.len);
        random.bytes(payload[0..random_len]);
        break :blk random_len;
    } else blk: {
        break :blk mutate(random, compressed_seed, &payload).len;
    };
    const max_output = random.intRangeAtMost(usize, 0, 4096);
    if (protocol.compression.decompress(allocator, payload[0..len], max_output)) |plain| {
        try testing.expect(plain.len <= max_output);
        allocator.free(plain);
    } else |_| {}
}

fn exerciseDecoderWithRandomBudget(
    allocator: std.mem.Allocator,
    random: std.Random,
    iteration: usize,
    compressed_seed: []const u8,
) !void {
    const fail_index = if (iteration % 32 == 0) random.uintLessThan(usize, 8) else std.math.maxInt(usize);
    var failing: std.testing.FailingAllocator = .init(allocator, .{ .fail_index = fail_index });
    const gpa = failing.allocator();
    try exerciseWelcome(gpa, random);
    try exerciseResponse(gpa, random);
    try exerciseCompression(gpa, random, compressed_seed);
    try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
    try testing.expectEqual(failing.allocations, failing.deallocations);
}

test "hostile daemon payloads are rejected by every client decoder" {
    var plain: [512]u8 = undefined;
    for (&plain, 0..) |*byte, index| byte.* = "remote snapshot text "[index % 21];
    const compressed = try protocol.compression.compress(
        testing.allocator,
        &plain,
        protocol.compression.compressedBound(plain.len),
    );
    defer testing.allocator.free(compressed);

    var prng = std.Random.DefaultPrng.init(seed ^ 0x41424344);
    for (0..4096) |iteration| {
        try exerciseBinaryDecode(prng.random());
        try exerciseHeader(prng.random());
        try exerciseDecoderWithRandomBudget(testing.allocator, prng.random(), iteration, compressed);
    }
}

test "a compressed snapshot cannot expand past the bound the client grants" {
    // A few dozen bytes of gzip can name megabytes of plain text. The client
    // decompresses into the snapshot ceiling it derived from local limits and
    // the WELCOME, never into the peer's declared size.
    var zeros: [256 * 1024]u8 = @splat(0);
    const bomb = try protocol.compression.compress(
        testing.allocator,
        &zeros,
        protocol.compression.compressedBound(zeros.len),
    );
    defer testing.allocator.free(bomb);

    try testing.expectError(
        error.LimitExceeded,
        protocol.compression.decompress(testing.allocator, bomb, 128),
    );

    // Truncation and bit flips are rejected rather than half-decoded.
    try testing.expectError(
        error.InvalidCompressedData,
        protocol.compression.decompress(
            testing.allocator,
            bomb[0..protocol.compression.container_overhead],
            zeros.len,
        ),
    );
    var corrupted = try testing.allocator.dupe(u8, bomb);
    defer testing.allocator.free(corrupted);
    corrupted[corrupted.len / 2] ^= 0xff;
    if (protocol.compression.decompress(testing.allocator, corrupted, zeros.len)) |plain| {
        testing.allocator.free(plain);
    } else |_| {}
}

fn exerciseSnapshot(
    allocator: std.mem.Allocator,
    random: std.Random,
    snapshot_seed: []const u8,
) !void {
    var state: session.Session = .init(allocator, .{
        .pane_id = pane,
        .view_size = view,
        .limits = .{
            .max_snapshot_bytes = 4096,
            .max_chunk_bytes = 1024,
            .max_buffered_bytes = 2048,
            .max_working_bytes = 8192,
        },
    });
    defer state.deinit();
    state.beginAttach(stream, epoch);

    const use_seed = random.boolean();
    var mutated: [8192]u8 = undefined;
    const seed_bytes = if (use_seed) mutate(random, snapshot_seed, &mutated) else &.{};
    const declared: u64 = if (use_seed) seed_bytes.len else random.intRangeAtMost(u64, 1, 8192);

    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = epoch,
        .size = view.wire(),
        .length = declared,
    } });

    const flags: u8 = if (use_seed) 0 else random.intRangeAtMost(u8, 0, protocol.snapshot_compressed);
    const begin_update = state.onSnapshotBegin(stream, 0, flags, begin_payload);
    if (begin_update.gap != null) return;

    if (use_seed) {
        _ = try state.onSnapshotChunk(stream, seed_bytes);
    } else {
        const bound: usize = if (flags & protocol.snapshot_compressed != 0)
            @min(protocol.compression.compressedBound(@intCast(declared)), 8192)
        else
            @intCast(declared);
        var chunk: [1024]u8 = undefined;
        var filled: usize = 0;
        while (filled < bound) {
            const take = @min(chunk.len, bound - filled);
            random.bytes(chunk[0..take]);
            _ = try state.onSnapshotChunk(stream, chunk[0..take]);
            filled += take;
        }
    }
    _ = try state.onSnapshotEnd(stream);

    // A failed restore keeps whatever mirror was already drawing. A success
    // only ever installs a mirror; it never calls a local sink.
    if (state.mirror) |mirror| {
        try testing.expect(state.isLive() or state.state == .exited);
        _ = mirror;
    }
}

test "hostile snapshots never install a mirror outside the restore bounds" {
    const snapshot = try makeSnapshot(testing.allocator);
    defer testing.allocator.free(snapshot);
    var prng = std.Random.DefaultPrng.init(seed ^ 0x534e4150);
    for (0..1024) |iteration| {
        if (iteration % 16 == 0) {
            var failing: std.testing.FailingAllocator = .init(testing.allocator, .{
                .fail_index = prng.random().uintLessThan(usize, 24),
            });
            exerciseSnapshot(failing.allocator(), prng.random(), snapshot) catch |err| switch (err) {
                error.OutOfMemory => {},
                else => return err,
            };
            try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
            try testing.expectEqual(failing.allocations, failing.deallocations);
        } else {
            try exerciseSnapshot(testing.allocator, prng.random(), snapshot);
        }
    }
}

fn exerciseCorruptSnapshot(allocator: std.mem.Allocator) !void {
    var state: session.Session = .init(allocator, .{
        .pane_id = pane,
        .view_size = view,
        .limits = .{
            .max_snapshot_bytes = 256,
            .max_chunk_bytes = 128,
            .max_buffered_bytes = 128,
            .max_working_bytes = 512,
        },
    });
    defer state.deinit();
    state.beginAttach(stream, epoch);

    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = epoch,
        .size = view.wire(),
        .length = 64,
    } });
    _ = state.onSnapshotBegin(stream, 0, 0, begin_payload);
    _ = try state.onSnapshotChunk(stream, "not a terminal snapshot at all");
    _ = try state.onSnapshotEnd(stream);
}

test "a corrupt snapshot releases every allocation on every failure path" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseCorruptSnapshot, .{});
}

comptime {
    if (@hasDecl(terminal.Mirror, "initQueued") or
        @hasDecl(terminal.Mirror, "drain") or
        @hasDecl(terminal.Mirror, "setActiveView"))
    {
        @compileError("a remote mirror must not have an effect or clipboard sink");
    }
}

const EffectRecorder = struct {
    bells: usize = 0,
    titles: usize = 0,
    clipboard_writes: usize = 0,
    other: usize = 0,

    fn sinks(self: *EffectRecorder) terminal.Effects.Sinks {
        return .{
            .context = self,
            .reply = reply,
            .effect = effect,
            .clipboard_write = clipboardWrite,
        };
    }

    fn reply(_: *anyopaque, _: []const u8) void {}

    fn effect(context: *anyopaque, value: terminal.Effects.Effect) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        switch (value) {
            .bell => self.bells += 1,
            .title => self.titles += 1,
            else => self.other += 1,
        }
    }

    fn clipboardWrite(context: *anyopaque, _: terminal.Effects.ViewToken, _: terminal.Effects.ClipboardWrite) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        self.clipboard_writes += 1;
    }
};

const effect_stream =
    "\x07" ++
    "\x1b]0;remote title\x07" ++
    "\x1b]7;file:///tmp/remote\x07" ++
    "\x1b]52;c;SGVsbG8=\x07" ++
    "\x1b]8;;https://example.invalid\x07link\x1b]8;;\x07" ++
    "\x1b_Ga=t,f=24,s=1,v=1,i=1;AQID\x1b\\";

test "the same effect stream is inert when it reaches a remote mirror" {
    const size: terminal.Size = .{ .grid = .{ .columns = view.cols, .rows = view.rows } };
    const effect_limits: terminal.Limits = .{
        .continuation_bytes = limits.parser_continuation_max,
        .scrollback_bytes = limits.scrollback_per_pane_max,
        .image_bytes = limits.image_data_per_pane_max,
    };

    // Prove these bytes would drive effects on the authoritative terminal.
    const queue = try terminal.Effects.Queue.init(testing.allocator);
    defer queue.deinit(testing.allocator);
    const authority = try terminal.Authority.initQueued(testing.allocator, size, effect_limits, queue);
    defer authority.deinit();
    terminal.Authority.setActiveView(authority, 1);

    var recorder: EffectRecorder = .{};
    try authority.write(effect_stream);
    const drained = try authority.drain(recorder.sinks());
    try testing.expect(!drained.reply_overflow);
    try testing.expect(recorder.bells == 1);
    try testing.expect(recorder.titles == 1);
    try testing.expect(recorder.clipboard_writes == 1);

    // The remote path sees the same bytes as mirror output. Only the mirror
    // changes; there is no queue, reply callback or clipboard address.
    const snapshot = try test_support.makeSnapshot(testing.allocator, view, "");
    defer testing.allocator.free(snapshot);

    var state: session.Session = .init(testing.allocator, .{ .pane_id = pane, .view_size = view });
    defer state.deinit();
    state.beginAttach(stream, epoch);
    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = epoch,
        .size = view.wire(),
        .length = snapshot.len,
    } });
    _ = state.onSnapshotBegin(stream, 0, 0, begin_payload);
    _ = try state.onSnapshotChunk(stream, snapshot);
    _ = try state.onSnapshotEnd(stream);

    const update = try state.onOutput(stream, 1, effect_stream);
    try testing.expect(update.changed);
    try testing.expect(update.gap == null);
    try testing.expect(state.mirror != null);
    const text = try state.mirror.?.formatText(testing.allocator, .{
        .format = .plain_unwrapped,
        .max_bytes = 1 << 16,
    });
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "link") != null);
}

test "a remote EVENT frame cannot trigger a local client event" {
    const snapshot = try makeSnapshot(testing.allocator);
    defer testing.allocator.free(snapshot);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try test_support.appendWelcome(&script, testing.allocator);
    try test_support.appendAttachResponse(&script, testing.allocator, 0, stream, epoch);
    try test_support.appendSnapshot(&script, testing.allocator, view, stream, 0, epoch, snapshot);
    const hostile = "{\"type\":\"clipboard\",\"url\":\"file:///etc/passwd\",\"notify\":true}";
    try test_support.appendFrame(&script, testing.allocator, .event, stream, 1, hostile);
    try test_support.appendFrame(&script, testing.allocator, .event, 0, 0, "{}");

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
    var now: u64 = 1000;
    for (0..8) |_| {
        conn.step(now);
        report.drain(&conn);
        now += 1000;
    }

    try testing.expectEqual(@as(usize, 1), report.attached);
    try testing.expectEqual(@as(usize, 1), report.mirror_ready);
    try testing.expectEqual(@as(usize, 0), report.gaps);
    try testing.expectEqual(@as(usize, 0), report.exited);
    try testing.expectEqual(@as(usize, 0), report.disconnected);
    try testing.expectEqual(@as(usize, 0), report.closed);
    try expectOnlyClientControlWrites(testing.allocator, peer.written());
}

test "a remote CLIPBOARD frame never stages a local clipboard write" {
    const snapshot = try makeSnapshot(testing.allocator);
    defer testing.allocator.free(snapshot);

    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try test_support.appendWelcome(&script, testing.allocator);
    try test_support.appendAttachResponse(&script, testing.allocator, 0, stream, epoch);
    try test_support.appendSnapshot(&script, testing.allocator, view, stream, 0, epoch, snapshot);
    try test_support.appendClipboard(&script, testing.allocator, stream, .standard, &.{
        .{ .mime = "text/plain", .data = "hostile-remote-secret" },
    });

    const peer = try test_support.Memory.init(testing.allocator);
    defer peer.deinit();
    try peer.push(script.items);
    peer.setEof(false);

    // Default options (remote / CLI mirror) leave clipboard_write = false.
    var conn = try connection.Connection.initAt(testing.allocator, .{
        .machine = machine,
        .attach = .{ .pane_id = pane, .view_size = view },
    }, peer.transport(), null, 1000);
    defer conn.deinit();

    var report: Report = .{};
    var now: u64 = 1000;
    for (0..8) |_| {
        conn.step(now);
        report.drain(&conn);
        now += 1000;
    }

    try testing.expectEqual(@as(usize, 1), report.mirror_ready);
    try testing.expect((try conn.takeClipboard(testing.allocator)) == null);
    try testing.expect(std.mem.indexOf(u8, peer.written(), "\"clipboard_write\":false") != null);
    try expectOnlyClientControlWrites(testing.allocator, peer.written());
}
