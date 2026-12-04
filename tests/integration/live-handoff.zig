//! P14.6: replace the process image in place while a PTY floods and prove
//! that nothing is lost.
//!
//! The harness alternates roles with `execve`, so every handoff keeps one PID,
//! one PTY master and one direct child. Before each `exec` it drains what the
//! PTY has ready, advances a fixed-width record parser, writes the bounded
//! handoff journal to a verified file and keeps any partial record for the
//! next image. The next image validates the journal, marks the inherited
//! descriptor close-on-exec again and continues.
//!
//! Run through `tests/integration/live-handoff`. Default is 1,000 handoffs.

const std = @import("std");
const c = std.c;
const handoff = @import("handoff");
const pty = @import("pty");

const record_len = 1024;
const read_budget = 1024 * 1024;
const columns: u16 = 120;
const rows: u16 = 40;
const safe_exit: u8 = 75;

const Snapshot = struct {
    marker: u64 = 0x68616e646f666631,
    start_pid: i32 = 0,
    flood_pid: i32 = 0,

    fn encode(self: Snapshot) [16]u8 {
        var bytes: [16]u8 = undefined;
        std.mem.writeInt(u64, bytes[0..8], self.marker, .little);
        std.mem.writeInt(i32, bytes[8..12], self.start_pid, .little);
        std.mem.writeInt(i32, bytes[12..16], self.flood_pid, .little);
        return bytes;
    }

    fn decode(bytes: []const u8) ?Snapshot {
        if (bytes.len != 16) return null;
        const marker = std.mem.readInt(u64, bytes[0..8], .little);
        if (marker != 0x68616e646f666631) return null;
        return .{
            .marker = marker,
            .start_pid = std.mem.readInt(i32, bytes[8..12], .little),
            .flood_pid = std.mem.readInt(i32, bytes[12..16], .little),
        };
    }
};

pub fn main(init: std.process.Init.Minimal) u8 {
    const args = init.args.vector;
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), pty.launcher_argument))
        pty.runLauncher(args);
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), "flood")) flood();

    if (args.len < 4) return usage();
    const role = std.mem.span(args[1]);
    const dir_path = std.mem.span(args[2]);
    const remaining = std.fmt.parseInt(u64, std.mem.span(args[3]), 10) catch return usage();
    const expected_generation = if (args.len > 4)
        std.fmt.parseInt(u64, std.mem.span(args[4]), 10) catch return usage()
    else
        0;
    const corrupt_at = if (args.len > 5)
        std.fmt.parseInt(u64, std.mem.span(args[5]), 10) catch return usage()
    else
        0;

    if (std.mem.eql(u8, role, "run")) {
        return run(dir_path, remaining, corrupt_at);
    }
    if (std.mem.eql(u8, role, "next")) {
        return next(dir_path, remaining, expected_generation, corrupt_at);
    }
    return usage();
}

fn usage() u8 {
    std.debug.print("usage: live-handoff run|next <dir> <remaining> [generation] [corrupt-at]\n", .{});
    return 2;
}

fn openDir(path: []const u8) ?c.fd_t {
    return std.posix.openat(std.posix.AT.FDCWD, path, .{
        .ACCMODE = .RDONLY,
        .DIRECTORY = true,
        .CLOEXEC = true,
    }, 0) catch null;
}

fn run(dir_path: []const u8, remaining: u64, corrupt_at: u64) u8 {
    const dir_fd = openDir(dir_path) orelse {
        std.debug.print("live-handoff: could not open the journal directory\n", .{});
        return 2;
    };
    defer _ = c.close(dir_fd);

    const self = selfPath() orelse return 2;
    const size: pty.Size = .{ .cols = columns, .rows = rows };
    var child = pty.spawn(std.heap.page_allocator, .{
        .path = self,
        .argv = &.{ self, "flood" },
        .env = &.{},
        .size = size,
    }, null) catch |err| {
        std.debug.print("live-handoff: could not spawn the flood child ({s})\n", .{@errorName(err)});
        return 2;
    };
    errdefer child.abort();

    const snapshot = Snapshot{ .start_pid = c.getpid(), .flood_pid = child.pid };
    var state: State = .{
        .next_record = 0,
        .carry_len = 0,
        .start_pid = snapshot.start_pid,
        .flood_pid = snapshot.flood_pid,
        .master_fd = child.pty.master,
        .snapshot = snapshot.encode(),
    };
    return advance(self, dir_fd, dir_path, &state, size, remaining, 0, corrupt_at);
}

fn next(dir_path: []const u8, remaining: u64, expected_generation: u64, corrupt_at: u64) u8 {
    const dir_fd = openDir(dir_path) orelse return safe("journal directory unavailable");
    defer _ = c.close(dir_fd);

    const outcome = handoff.load(std.heap.page_allocator, dir_fd, handoff.file_name) catch {
        return safe("journal rejected");
    };
    if (outcome == .missing) return safe("journal missing");

    var decoded = outcome.loaded;
    defer decoded.deinit();
    if (decoded.record.generation != expected_generation) return safe("generation mismatch");
    if (decoded.record.daemon_pid != c.getpid()) return safe("pid changed");
    if (decoded.record.panes.len != 1) return safe("pane count mismatch");

    const pane = decoded.record.panes[0];
    if (!handoff.isTerminal(pane.master_fd)) return safe("descriptor is not a terminal");
    const snapshot = Snapshot.decode(pane.snapshot) orelse return safe("snapshot rejected");
    if (snapshot.start_pid != c.getpid() or snapshot.flood_pid <= 0)
        return safe("snapshot identity mismatch");
    handoff.makeCloseOnExec(pane.master_fd) catch return safe("could not restore close-on-exec");

    const size: pty.Size = .{
        .cols = pane.size.cols,
        .rows = pane.size.rows,
        .x_pixels = pane.size.x_pixel,
        .y_pixels = pane.size.y_pixel,
    };
    if (!size.isValid()) return safe("size rejected");

    var state: State = .{
        .next_record = pane.sequence,
        .carry_len = @intCast(pane.carry.len),
        .start_pid = snapshot.start_pid,
        .flood_pid = snapshot.flood_pid,
        .master_fd = pane.master_fd,
        .snapshot = pane.snapshot[0..16].*,
    };
    @memcpy(state.carry[0..state.carry_len], pane.carry);
    if (state.carry_len > record_len) return safe("carry rejected");

    const self = selfPath() orelse return 2;
    return advance(self, dir_fd, dir_path, &state, size, remaining, expected_generation, corrupt_at);
}

const State = struct {
    next_record: u64,
    carry: [record_len]u8 = undefined,
    carry_len: usize,
    start_pid: c.pid_t,
    flood_pid: c.pid_t,
    master_fd: c.fd_t,
    snapshot: [16]u8,

    fn finish(state: *State) void {
        if (state.flood_pid > 0) {
            _ = c.kill(state.flood_pid, .KILL);
            while (true) {
                const rc = c.waitpid(state.flood_pid, null, 0);
                if (rc == state.flood_pid) break;
                if (rc < 0 and c.errno(rc) == .INTR) continue;
                break;
            }
        }
        _ = c.close(state.master_fd);
    }
};

fn advance(
    self: [:0]const u8,
    dir_fd: c.fd_t,
    dir_path: []const u8,
    state: *State,
    size: pty.Size,
    remaining: u64,
    generation: u64,
    corrupt_at: u64,
) u8 {
    drain(state, remaining == 0) catch |err| {
        std.debug.print("live-handoff: lost or misread output ({s}) at record {d}\n", .{ @errorName(err), state.next_record });
        return 2;
    };

    if (remaining == 0) {
        state.finish();
        handoff.remove(dir_fd, handoff.file_name);
        std.debug.print(
            "live-handoff: {d} handoffs, {d} records, pid {d}\n",
            .{ generation, state.next_record, c.getpid() },
        );
        return 0;
    }

    const next_generation = generation + 1;
    var pane = [_]handoff.Pane{.{
        .id = .{ 'P', '1', '4', '.', '6', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
        .master_fd = state.master_fd,
        .sequence = state.next_record,
        .size = .{
            .cols = size.cols,
            .rows = size.rows,
            .x_pixel = size.x_pixels,
            .y_pixel = size.y_pixels,
        },
        .carry = state.carry[0..state.carry_len],
        .snapshot = state.snapshot[0..],
    }};
    handoff.save(std.heap.page_allocator, dir_fd, .{
        .generation = next_generation,
        .daemon_pid = c.getpid(),
        .panes = &pane,
    }) catch |err| {
        std.debug.print("live-handoff: could not serialize the journal ({s})\n", .{@errorName(err)});
        return 2;
    };

    if (corrupt_at != 0 and next_generation == corrupt_at) {
        state.finish();
        corrupt(dir_fd);
        execSelf(self, dir_path, remaining -| 1, next_generation, corrupt_at);
        return 2;
    }

    handoff.makeInheritable(state.master_fd) catch {
        std.debug.print("live-handoff: could not mark the master inheritable\n", .{});
        return 2;
    };
    execSelf(self, dir_path, remaining - 1, next_generation, corrupt_at);
    return 2;
}

fn drain(state: *State, final: bool) !void {
    var total: usize = 0;
    var buffer: [64 * 1024]u8 = undefined;
    while (total < read_budget) {
        const rc = c.read(state.master_fd, &buffer, buffer.len);
        switch (c.errno(rc)) {
            .SUCCESS => {
                const n: usize = @intCast(rc);
                if (n == 0) {
                    if (final) return;
                    return error.PtyClosed;
                }
                try consume(state, buffer[0..n]);
                total += n;
            },
            .AGAIN => return,
            .INTR => continue,
            else => return error.ReadFailed,
        }
    }
}

fn consume(state: *State, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const take = @min(record_len - state.carry_len, bytes.len - offset);
        @memcpy(state.carry[state.carry_len..][0..take], bytes[offset..][0..take]);
        state.carry_len += take;
        offset += take;
        if (state.carry_len == record_len) {
            for (state.carry, 0..) |byte, slot| {
                if (byte != expectedByte(state.next_record, slot)) return error.OutputLost;
            }
            state.next_record += 1;
            state.carry_len = 0;
        }
    }
}

fn expectedByte(record: u64, slot: usize) u8 {
    // Stay inside a letter range so the terminal's output post-processing
    // cannot rewrite the stream (for example ONLCR expanding a newline).
    const span: u64 = 26;
    const base = (record *% record_len +% slot) % span;
    return 'a' + @as(u8, @truncate(base));
}

fn flood() noreturn {
    var record: [record_len]u8 = undefined;
    var index: u64 = 0;
    while (true) : (index += 1) {
        for (&record, 0..) |*byte, slot| byte.* = expectedByte(index, slot);
        writeAll(1, &record);
    }
}

fn writeAll(fd: c.fd_t, bytes: []const u8) void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const rc = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        switch (c.errno(rc)) {
            .SUCCESS => {
                const n: usize = @intCast(rc);
                if (n == 0) c._exit(1);
                offset += n;
            },
            .INTR => continue,
            else => c._exit(1),
        }
    }
}

fn selfPath() ?[:0]const u8 {
    const static = struct {
        var buffer: [c.PATH_MAX]u8 = undefined;
        var path: [*:0]const u8 = undefined;
    };
    var length: u32 = static.buffer.len;
    if (c._NSGetExecutablePath(&static.buffer, &length) != 0) return null;
    static.path = @ptrCast(&static.buffer);
    return std.mem.span(static.path);
}

fn execSelf(
    self: [:0]const u8,
    dir_path: []const u8,
    remaining: u64,
    generation: u64,
    corrupt_at: u64,
) noreturn {
    var dir_buffer: [std.Io.Dir.max_path_bytes + 1]u8 = undefined;
    if (dir_path.len + 1 > dir_buffer.len) fatal("journal path too long");
    @memcpy(dir_buffer[0..dir_path.len], dir_path);
    dir_buffer[dir_path.len] = 0;
    const dir_z: [*:0]const u8 = @ptrCast(&dir_buffer);

    var remaining_buffer: [32]u8 = undefined;
    const remaining_z = std.fmt.bufPrintSentinel(&remaining_buffer, "{d}", .{remaining}, 0) catch fatal("format");
    var generation_buffer: [32]u8 = undefined;
    const generation_z = std.fmt.bufPrintSentinel(&generation_buffer, "{d}", .{generation}, 0) catch fatal("format");
    var corrupt_buffer: [32]u8 = undefined;
    const corrupt_z = std.fmt.bufPrintSentinel(&corrupt_buffer, "{d}", .{corrupt_at}, 0) catch fatal("format");

    const argv: [6:null]?[*:0]const u8 = .{
        self.ptr,
        "next",
        dir_z,
        remaining_z.ptr,
        generation_z.ptr,
        corrupt_z.ptr,
    };
    _ = c.execve(self.ptr, &argv, @ptrCast(c.environ));
    fatal("exec failed");
}

fn corrupt(dir_fd: c.fd_t) void {
    const fd = std.posix.openat(dir_fd, handoff.file_name, .{
        .ACCMODE = .WRONLY,
        .CLOEXEC = true,
    }, 0) catch return;
    defer _ = c.close(fd);
    _ = c.ftruncate(fd, 8);
}

fn safe(reason: []const u8) u8 {
    std.debug.print("live-handoff: safe fallback ({s})\n", .{reason});
    return safe_exit;
}

fn fatal(message: []const u8) noreturn {
    std.debug.print("live-handoff: {s}\n", .{message});
    c._exit(2);
}
