//! Milestone A: a build keeps its exact screen and history when the attached
//! viewer is killed at a random point and reattached.
//!
//! One process owns the authoritative terminal and a small build process. A
//! second process is the viewer: it receives a stream of real protocol frames
//! (`SNAPSHOT_BEGIN`, chunks, `SNAPSHOT_END`, `OUTPUT`, `RESIZE`) and keeps a
//! `terminal.Mirror` copy. The parent SIGKILLs that viewer at a random point,
//! starts a new one, and sends a fresh snapshot at the current sequence. The
//! final canonical text of the mirror must equal the authority's.
//!
//! The viewer process is deliberately the same shape P6.4's attach frontend
//! uses: protocol decode plus a mirror terminal, no program bytes to the outer
//! terminal and no side effects. P6.4 itself is not on `main` yet, so this
//! harness carries its own frontend instead of spawning `davinci attach`.
//!
//! Run through `tests/integration/milestone-a`, which builds this file with
//! the pinned engine and runs it. Default is 1,000 runs.

const std = @import("std");
const c = std.c;
const terminal = @import("terminal");
const protocol = @import("protocol");

const columns: u16 = 100;
const rows: u16 = 30;
const max_snapshot_bytes: usize = 16 * 1024 * 1024;
const max_text_bytes: usize = 4 * 1024 * 1024;
const initial_size: terminal.Size = .{ .grid = .{ .columns = columns, .rows = rows } };
const limits: terminal.Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 10 * 1024 * 1024,
    .image_bytes = 64 * 1024 * 1024,
};
const stream_id: u64 = 1;
/// Snapshot frames are deliberately smaller than the protocol's 64 KiB chunk
/// so a viewer can be killed mid-snapshot even for a small history.
const snapshot_frame_bytes: usize = 256;

const build_script: [:0]const u8 =
    \\i=1
    \\while [ "$i" -le 140 ]; do
    \\  printf '\033[32m[%3d/140]\033[0m Building object build/unit-%03d.o\n' "$i" "$i"
    \\  if [ $((i % 17)) -eq 0 ]; then
    \\    printf 'warning: unit %d has an unused \303\251 symbol \342\234\223\n' "$i"
    \\  fi
    \\  i=$((i+1))
    \\done
    \\printf 'Build complete: 140 units\n'
;

const no_replies = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

pub fn main(init: std.process.Init.Minimal) u8 {
    const args = init.args.vector;
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), "--cli")) {
        return runCli();
    }

    var runs: usize = 1000;
    var seed: u64 = 0x9e3779b97f4a7c15;
    var index: usize = 1;
    while (index < args.len) : (index += 1) {
        const arg = std.mem.span(args[index]);
        if (std.mem.eql(u8, arg, "--runs")) {
            index += 1;
            if (index >= args.len) return usage();
            runs = std.fmt.parseInt(usize, std.mem.span(args[index]), 10) catch return usage();
        } else if (std.mem.eql(u8, arg, "--seed")) {
            index += 1;
            if (index >= args.len) return usage();
            seed = std.fmt.parseInt(u64, std.mem.span(args[index]), 10) catch return usage();
        } else {
            return usage();
        }
    }
    if (runs == 0) return usage();

    runHarness(std.heap.page_allocator, args[0], runs, seed) catch |err| {
        std.debug.print("milestone-a: failed: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

fn usage() u8 {
    std.debug.print("usage: milestone-a [--runs N] [--seed S]\n", .{});
    return 2;
}

fn ignoreSigpipe() !void {
    const action: c.Sigaction = .{
        .handler = .{ .handler = c.SIG.IGN },
        .mask = 0,
        .flags = 0,
    };
    if (c.sigaction(c.SIG.PIPE, &action, null) != 0) return error.Signal;
}

const Stats = struct {
    mid_snapshot_kills: usize = 0,
    reattaches: usize = 0,
    resizes: usize = 0,
};

fn runHarness(allocator: std.mem.Allocator, self: [*:0]const u8, runs: usize, seed: u64) !void {
    try ignoreSigpipe();
    var stats: Stats = .{};
    var run: usize = 0;
    while (run < runs) : (run += 1) {
        runOne(allocator, self, seed +% run, &stats) catch |err| {
            std.debug.print("milestone-a: run {d} (seed {d}) failed: {s}\n", .{ run, seed +% run, @errorName(err) });
            return err;
        };
        if ((run + 1) % 100 == 0) {
            std.debug.print("milestone-a: {d}/{d} runs\n", .{ run + 1, runs });
        }
    }
    if (runs >= 100 and (stats.mid_snapshot_kills == 0 or stats.reattaches < runs / 2 or stats.resizes == 0)) {
        return error.Coverage;
    }
    std.debug.print("milestone-a: {d} runs matched screen and history ({d} mid-snapshot kills, {d} reattaches, {d} resizes)\n", .{
        runs,
        stats.mid_snapshot_kills,
        stats.reattaches,
        stats.resizes,
    });
}

const Cli = struct {
    pid: c.pid_t,
    to_cli: c.fd_t,
    from_cli: c.fd_t,

    fn deinit(self: *Cli) void {
        _ = c.close(self.to_cli);
        _ = c.close(self.from_cli);
        killAndReap(self.pid);
        self.* = undefined;
    }
};

fn runOne(allocator: std.mem.Allocator, self: [*:0]const u8, seed: u64, stats: *Stats) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();

    const authority = try terminal.Authority.init(allocator, initial_size, limits, .{
        .context = undefined,
        .reply = no_replies.reply,
        .effect = no_replies.effect,
    });
    defer authority.deinit();

    const build = try runBuild(allocator);
    defer allocator.free(build);

    const pieces = try splitRandom(allocator, build, random);
    defer allocator.free(pieces);

    const frame_buffer = try allocator.alloc(u8, protocol.limits.frame_payload_max + protocol.header_len);
    defer allocator.free(frame_buffer);

    var sequence: u64 = 0;
    var current_size: terminal.Size = initial_size;
    var cli = try spawnCli(self);
    errdefer cli.deinit();

    // Sometimes die in the middle of the first snapshot. A fresh process and a
    // fresh snapshot must not inherit anything from the dead transfer.
    var snapshot = try authority.encodeSnapshot(allocator, max_snapshot_bytes);
    const initial_frames = snapshotFrameCount(&snapshot);
    const killed_mid_snapshot = random.boolean() and initial_frames > 1;
    if (killed_mid_snapshot) {
        const sent = random.intRangeAtMost(usize, 1, initial_frames - 1);
        sendSnapshot(&cli, frame_buffer, &snapshot, sequence, current_size, sent) catch {};
        stats.mid_snapshot_kills += 1;
        killAndReap(cli.pid);
        _ = c.close(cli.to_cli);
        _ = c.close(cli.from_cli);
        cli = try spawnCli(self);
        snapshot.deinit();
        snapshot = try authority.encodeSnapshot(allocator, max_snapshot_bytes);
    }
    try sendSnapshot(&cli, frame_buffer, &snapshot, sequence, current_size, initial_frames);
    snapshot.deinit();

    const resize_at = random.uintLessThan(usize, pieces.len + 1);
    const kill_after = random.intRangeAtMost(usize, 0, pieces.len);
    var resized = false;

    // Killing immediately after the snapshot is one of the random points; the
    // loop below cannot see `kill_after == 0` because it tests after output.
    if (kill_after == 0) {
        stats.reattaches += 1;
        killAndReap(cli.pid);
        _ = c.close(cli.to_cli);
        _ = c.close(cli.from_cli);
        cli = try spawnCli(self);
        var fresh = try authority.encodeSnapshot(allocator, max_snapshot_bytes);
        defer fresh.deinit();
        try sendSnapshot(&cli, frame_buffer, &fresh, sequence, current_size, snapshotFrameCount(&fresh));
    }

    var index: usize = 0;
    while (index < pieces.len) : (index += 1) {
        if (!resized and index == resize_at) {
            resized = true;
            const size = if (random.boolean())
                terminal.Size{ .grid = .{ .columns = 84, .rows = 24 } }
            else
                terminal.Size{ .grid = .{ .columns = 120, .rows = 40 } };
            try authority.resize(size);
            current_size = size;
            sequence += 1;
            try sendResize(&cli, frame_buffer, sequence, size);
            stats.resizes += 1;
        }

        try authority.write(pieces[index]);
        sequence += 1;
        try sendOutput(&cli, frame_buffer, sequence, pieces[index]);

        if (index + 1 == kill_after) {
            stats.reattaches += 1;
            killAndReap(cli.pid);
            _ = c.close(cli.to_cli);
            _ = c.close(cli.from_cli);
            cli = try spawnCli(self);

            var fresh = try authority.encodeSnapshot(allocator, max_snapshot_bytes);
            defer fresh.deinit();
            try sendSnapshot(&cli, frame_buffer, &fresh, sequence, current_size, snapshotFrameCount(&fresh));
        }
    }
    if (!resized and resize_at >= pieces.len) {
        const size = terminal.Size{ .grid = .{ .columns = 84, .rows = 24 } };
        try authority.resize(size);
        current_size = size;
        sequence += 1;
        try sendResize(&cli, frame_buffer, sequence, size);
        stats.resizes += 1;
    }

    const mirror_text = try readMirror(&cli, allocator, frame_buffer);
    defer allocator.free(mirror_text);

    const authority_text = try authority.formatText(allocator, .{
        .format = .plain,
        .max_bytes = max_text_bytes,
    });
    defer allocator.free(authority_text);

    const status = try waitChild(cli.pid);
    _ = c.close(cli.to_cli);
    _ = c.close(cli.from_cli);
    cli.pid = -1;
    if (status != 0) return error.ViewerFailed;

    if (!std.mem.eql(u8, authority_text, mirror_text)) {
        return error.TextMismatch;
    }
}

fn splitRandom(allocator: std.mem.Allocator, bytes: []const u8, random: std.Random) ![]const []const u8 {
    var pieces: std.ArrayList([]const u8) = .empty;
    errdefer pieces.deinit(allocator);
    var offset: usize = 0;
    while (offset < bytes.len) {
        const length = @min(bytes.len - offset, random.intRangeAtMost(usize, 1, 96));
        try pieces.append(allocator, bytes[offset..][0..length]);
        offset += length;
    }
    return pieces.toOwnedSlice(allocator);
}

fn spawnCli(self: [*:0]const u8) !Cli {
    var to_cli: [2]c.fd_t = undefined;
    var from_cli: [2]c.fd_t = undefined;
    if (c.pipe(&to_cli) != 0) return error.Pipe;
    errdefer {
        _ = c.close(to_cli[0]);
        _ = c.close(to_cli[1]);
    }
    if (c.pipe(&from_cli) != 0) return error.Pipe;
    errdefer {
        _ = c.close(from_cli[0]);
        _ = c.close(from_cli[1]);
    }

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.Spawn;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    try spawnAction(c.posix_spawn_file_actions_adddup2(&actions, to_cli[0], 0));
    try spawnAction(c.posix_spawn_file_actions_adddup2(&actions, from_cli[1], 1));
    try spawnAction(c.posix_spawn_file_actions_addclose(&actions, to_cli[1]));
    try spawnAction(c.posix_spawn_file_actions_addclose(&actions, from_cli[0]));
    try spawnAction(c.posix_spawn_file_actions_addclose(&actions, to_cli[0]));
    try spawnAction(c.posix_spawn_file_actions_addclose(&actions, from_cli[1]));

    const argv = [_:null]?[*:0]const u8{ self, "--cli" };
    var attr: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attr) != 0) return error.Spawn;
    defer _ = c.posix_spawnattr_destroy(&attr);

    var pid: c.pid_t = undefined;
    const rc = c.posix_spawn(&pid, self, &actions, &attr, &argv, &.{null});
    if (rc != 0) return error.Spawn;

    _ = c.close(to_cli[0]);
    _ = c.close(from_cli[1]);
    return .{ .pid = pid, .to_cli = to_cli[1], .from_cli = from_cli[0] };
}

fn spawnAction(rc: c_int) !void {
    if (rc != 0) return error.Spawn;
}

fn runBuild(allocator: std.mem.Allocator) ![]u8 {
    var pipe: [2]c.fd_t = undefined;
    if (c.pipe(&pipe) != 0) return error.Pipe;

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.Spawn;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    try spawnAction(c.posix_spawn_file_actions_adddup2(&actions, pipe[1], 1));
    try spawnAction(c.posix_spawn_file_actions_addclose(&actions, pipe[0]));
    try spawnAction(c.posix_spawn_file_actions_addclose(&actions, pipe[1]));

    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", build_script };
    var attr: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attr) != 0) return error.Spawn;
    defer _ = c.posix_spawnattr_destroy(&attr);
    const env = [_:null]?[*:0]const u8{ "PATH=/usr/bin:/bin", "LANG=C" };

    var pid: c.pid_t = undefined;
    const rc = c.posix_spawn(&pid, "/bin/sh", &actions, &attr, &argv, &env);
    _ = c.close(pipe[1]);
    errdefer _ = c.close(pipe[0]);
    if (rc != 0) return error.Spawn;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var buffer: [4096]u8 = undefined;
    while (true) {
        const count = c.read(pipe[0], &buffer, buffer.len);
        if (count == 0) break;
        if (count < 0) {
            if (c.errno(count) == .INTR) continue;
            return error.Read;
        }
        try out.appendSlice(allocator, buffer[0..@intCast(count)]);
    }
    _ = c.close(pipe[0]);

    if (try waitChild(pid) != 0) return error.BuildFailed;
    return out.toOwnedSlice(allocator);
}

fn sendSnapshot(cli: *Cli, buffer: []u8, encoded: *const terminal.Snapshot.Encoded, sequence: u64, size: terminal.Size, chunks: usize) !void {
    var begin_payload: [20]u8 = undefined;
    const begin = try protocol.binary.encode(&begin_payload, .{ .snapshot_begin = .{
        .epoch = 1,
        .size = .{ .cols = size.grid.columns, .rows = size.grid.rows, .cell_w = 0, .cell_h = 0 },
        .length = encoded.len,
    } });
    // The begin payload reports the current grid. The caller sets the same
    // grid on the authority, so a resized pane snapshots at its real size.
    const bytes = try protocol.encode(buffer, .{
        .message_type = .snapshot_begin,
        .stream_id = stream_id,
        .sequence = sequence,
        .payload = begin,
    });
    try writeAll(cli.to_cli, bytes);

    var offset: usize = 0;
    var index: usize = 0;
    while (offset < encoded.len and index < chunks) : (index += 1) {
        const length = @min(snapshot_frame_bytes, encoded.len - offset);
        const chunk = try encodedSlice(encoded, offset, length);
        const frame = try protocol.encode(buffer, .{
            .message_type = .snapshot_chunk,
            .stream_id = stream_id,
            .sequence = sequence,
            .payload = chunk,
        });
        try writeAll(cli.to_cli, frame);
        offset += length;
    }

    const end = try protocol.encode(buffer, .{
        .message_type = .snapshot_end,
        .stream_id = stream_id,
        .sequence = sequence,
    });
    try writeAll(cli.to_cli, end);
}

fn snapshotFrameCount(encoded: *const terminal.Snapshot.Encoded) usize {
    return (encoded.len + snapshot_frame_bytes - 1) / snapshot_frame_bytes;
}

fn encodedSlice(encoded: *const terminal.Snapshot.Encoded, offset: usize, length: usize) ![]const u8 {
    const index = offset / terminal.Snapshot.chunk_bytes;
    const within = offset % terminal.Snapshot.chunk_bytes;
    if (index >= encoded.chunkCount()) return error.ShortSnapshot;
    const chunk = encoded.chunk(index);
    if (within + length > chunk.len) return error.ShortSnapshot;
    return chunk[within..][0..length];
}

fn sendOutput(cli: *Cli, buffer: []u8, sequence: u64, bytes: []const u8) !void {
    const frame = try protocol.encode(buffer, .{
        .message_type = .output,
        .stream_id = stream_id,
        .sequence = sequence,
        .payload = bytes,
    });
    try writeAll(cli.to_cli, frame);
}

fn sendResize(cli: *Cli, buffer: []u8, sequence: u64, size: terminal.Size) !void {
    var payload: [8]u8 = undefined;
    const encoded = try protocol.binary.encode(&payload, .{ .resize = .{
        .cols = size.grid.columns,
        .rows = size.grid.rows,
        .cell_w = 0,
        .cell_h = 0,
    } });
    const frame = try protocol.encode(buffer, .{
        .message_type = .resize,
        .stream_id = stream_id,
        .sequence = sequence,
        .payload = encoded,
    });
    try writeAll(cli.to_cli, frame);
}

fn readMirror(cli: *Cli, allocator: std.mem.Allocator, buffer: []u8) ![]u8 {
    const request = try protocol.encode(buffer, .{
        .message_type = .request,
        .payload = "{\"request_id\":1,\"method\":\"pane.read\",\"params\":{}}",
    });
    try writeAll(cli.to_cli, request);

    var length_bytes: [8]u8 = undefined;
    try readExact(cli.from_cli, &length_bytes);
    const length = std.mem.readInt(u64, &length_bytes, .little);
    if (length > max_text_bytes) return error.TextTooLong;
    const text = try allocator.alloc(u8, @intCast(length));
    errdefer allocator.free(text);
    try readExact(cli.from_cli, text);
    return text;
}

fn writeAll(fd: c.fd_t, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const count = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (count > 0) {
            offset += @intCast(count);
            continue;
        }
        if (count < 0 and c.errno(count) == .INTR) continue;
        return error.Write;
    }
}

fn readExact(fd: c.fd_t, buffer: []u8) !void {
    var offset: usize = 0;
    while (offset < buffer.len) {
        const count = c.read(fd, buffer[offset..].ptr, buffer.len - offset);
        if (count > 0) {
            offset += @intCast(count);
            continue;
        }
        if (count < 0 and c.errno(count) == .INTR) continue;
        return error.Read;
    }
}

fn waitChild(pid: c.pid_t) !u8 {
    var status: c_int = 0;
    while (true) {
        const result = c.waitpid(pid, &status, 0);
        if (result == pid) break;
        if (result < 0 and c.errno(result) == .INTR) continue;
        return error.Wait;
    }
    const raw: u32 = @bitCast(status);
    if (c.W.IFEXITED(raw)) return @intCast(c.W.EXITSTATUS(raw));
    return 0xff;
}

fn killAndReap(pid: c.pid_t) void {
    if (pid <= 0) return;
    _ = c.kill(pid, c.SIG.KILL);
    _ = waitChild(pid) catch {};
}

fn runCli() u8 {
    return runViewer() catch |err| {
        std.debug.print("milestone-a viewer: {s}\n", .{@errorName(err)});
        return 1;
    };
}

fn runViewer() !u8 {
    const allocator = std.heap.page_allocator;
    var decoder = protocol.Decoder.init(protocol.limits.frame_payload_max);
    defer decoder.deinit(allocator);

    var input: [16 * 1024]u8 = undefined;
    var filled: usize = 0;
    var mirror: ?*terminal.Mirror = null;
    defer if (mirror) |value| value.deinit();
    var snapshot: ?[]u8 = null;
    defer if (snapshot) |value| allocator.free(value);
    var snapshot_length: usize = 0;
    var snapshot_filled: usize = 0;
    var have_snapshot = false;
    var next_sequence: u64 = 0;
    var snapshot_size: terminal.Size = initial_size;

    while (true) {
        if (filled == input.len) return error.InputTooLong;
        const count = c.read(0, input[filled..].ptr, input.len - filled);
        if (count == 0) return error.Disconnected;
        if (count < 0) {
            if (c.errno(count) == .INTR) continue;
            return error.Read;
        }
        filled += @intCast(count);

        var rest: []const u8 = input[0..filled];
        while (true) {
            const maybe_frame = try decoder.next(allocator, &rest);
            const frame = maybe_frame orelse break;
            defer frame.deinit(allocator);
            switch (frame.header.message_type) {
                .snapshot_begin => {
                    if (mirror) |value| value.deinit();
                    mirror = null;
                    if (snapshot) |value| allocator.free(value);
                    snapshot = null;
                    const begin = (try protocol.binary.decode(.snapshot_begin, frame.payload)).snapshot_begin;
                    if (begin.length > max_snapshot_bytes) return error.SnapshotTooLarge;
                    snapshot_length = @intCast(begin.length);
                    snapshot_size = .{ .grid = .{ .columns = begin.size.cols, .rows = begin.size.rows } };
                    snapshot_filled = 0;
                    snapshot = if (snapshot_length == 0) null else try allocator.alloc(u8, snapshot_length);
                    have_snapshot = false;
                    next_sequence = frame.header.sequence + 1;
                },
                .snapshot_chunk => {
                    const storage = snapshot orelse return error.UnexpectedChunk;
                    if (frame.payload.len > snapshot_length - snapshot_filled) return error.ChunkOverflow;
                    @memcpy(storage[snapshot_filled..][0..frame.payload.len], frame.payload);
                    snapshot_filled += frame.payload.len;
                },
                .snapshot_end => {
                    const storage = snapshot orelse return error.UnexpectedEnd;
                    if (snapshot_filled != snapshot_length) return error.ShortSnapshot;
                    const restored = try terminal.Mirror.restore(allocator, storage, .{
                        .grid = snapshot_size.grid,
                        .limits = limits,
                        .max_encoded_bytes = storage.len,
                        .max_working_bytes = 64 * 1024 * 1024,
                    });
                    while (try restored.restoreNext() != .finished) {}
                    mirror = restored;
                    have_snapshot = true;
                },
                .output => {
                    if (!have_snapshot) return error.OutputBeforeSnapshot;
                    if (frame.header.sequence != next_sequence) return error.SequenceGap;
                    try mirror.?.write(frame.payload);
                    next_sequence += 1;
                },
                .resize => {
                    if (!have_snapshot) return error.ResizeBeforeSnapshot;
                    if (frame.header.sequence != next_sequence) return error.SequenceGap;
                    const size = (try protocol.binary.decode(.resize, frame.payload)).resize;
                    try mirror.?.resize(.{ .grid = .{ .columns = size.cols, .rows = size.rows } });
                    next_sequence += 1;
                },
                .request => {
                    const value = mirror orelse return error.NoSnapshot;
                    const text = try value.formatText(allocator, .{
                        .format = .plain,
                        .max_bytes = max_text_bytes,
                    });
                    defer allocator.free(text);
                    var length: [8]u8 = undefined;
                    std.mem.writeInt(u64, &length, text.len, .little);
                    try writeAll(1, &length);
                    try writeAll(1, text);
                    return 0;
                },
                else => return error.UnexpectedFrame,
            }
        }

        const keep = rest.len;
        std.mem.copyForwards(u8, input[0..keep], input[filled - keep ..][0..keep]);
        filled = keep;
    }
}
