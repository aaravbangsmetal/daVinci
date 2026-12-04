//! Run one command on several machines over SSH.
//!
//! The CLI treats a machine like a target, not a shell: each target gets one
//! SSH invocation of `davinci run --here`, so the remote daemon owns the child
//! process. Targets run at most `jobs` at a time. A failure is reported for
//! that target and never retried.

const std = @import("std");
const c = std.c;
const remote = @import("remote.zig");

pub const default_jobs: u8 = 4;
pub const max_targets: u8 = 64;
const capture_limit = 2 * 1024 * 1024;
const poll_slice_ms = 100;
const cancel_grace_ms = 2000;

pub const Options = struct {
    ssh_path: [:0]const u8 = "/usr/bin/ssh",
    remote_program: []const u8 = "davinci",
    jobs: u8 = default_jobs,
    timeout_ms: u32,
    json: bool = false,
    /// Tests supply a deterministic target runner instead of spawning SSH.
    runner: ?HostRunner = null,
};

pub const HostOutcome = struct {
    output: []const u8,
    exit_code: u8 = 255,
    cancelled: bool = false,
    truncated: bool = false,

    pub fn deinit(self: HostOutcome, allocator: std.mem.Allocator) void {
        allocator.free(self.output);
    }
};

pub const HostRunner = struct {
    context: *anyopaque,
    runFn: *const fn (
        context: *anyopaque,
        allocator: std.mem.Allocator,
        host: []const u8,
        command: []const []const u8,
        timeout_ms: u32,
        cancel: *std.atomic.Value(bool),
    ) HostOutcome,
};

var interrupted = std.atomic.Value(bool).init(false);

pub fn run(
    allocator: std.mem.Allocator,
    options: Options,
    hosts: []const u8,
    command: []const []const u8,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) u8 {
    interrupted.store(false, .seq_cst);
    var previous: [2]c.Sigaction = undefined;
    const action: c.Sigaction = .{
        .handler = .{ .handler = handleSignal },
        .mask = 0,
        .flags = 0,
    };
    var installed: usize = 0;
    for ([_]c.SIG{ .INT, .TERM }) |signal| {
        if (c.sigaction(signal, &action, &previous[installed]) != 0) break;
        installed += 1;
    }
    defer {
        for ([_]c.SIG{ .INT, .TERM }, 0..) |signal, index| {
            if (index < installed) _ = c.sigaction(signal, &previous[index], null);
        }
    }
    return runCore(allocator, options, hosts, command, out, err, &interrupted);
}

fn handleSignal(_: c.SIG) callconv(.c) void {
    interrupted.store(true, .seq_cst);
}

pub fn runCore(
    allocator: std.mem.Allocator,
    options: Options,
    hosts_text: []const u8,
    command: []const []const u8,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    cancel: *std.atomic.Value(bool),
) u8 {
    const hosts = splitHosts(allocator, hosts_text) catch {
        err.print("davinci: out of memory\n", .{}) catch {};
        return 1;
    };
    defer allocator.free(hosts);
    if (hosts.len == 0) {
        err.print("davinci: run needs --on <hosts>\n", .{}) catch {};
        return 2;
    }

    const outcomes = allocator.alloc(?HostOutcome, hosts.len) catch {
        err.print("davinci: out of memory\n", .{}) catch {};
        return 1;
    };
    defer {
        for (outcomes) |maybe| {
            if (maybe) |value| value.deinit(allocator);
        }
        allocator.free(outcomes);
    }
    @memset(outcomes, null);

    if (!options.json) {
        out.print("targets: {s}\n", .{hosts_text}) catch {};
    }

    var shared = Worker{
        .allocator = allocator,
        .options = options,
        .hosts = hosts,
        .command = command,
        .outcomes = outcomes,
        .cancel = cancel,
    };
    const worker_count = @min(@as(usize, options.jobs), hosts.len);
    const threads = allocator.alloc(std.Thread, worker_count) catch {
        err.print("davinci: out of memory\n", .{}) catch {};
        return 1;
    };
    defer allocator.free(threads);

    var started: usize = 0;
    while (started < worker_count) : (started += 1) {
        threads[started] = std.Thread.spawn(.{}, workerMain, .{&shared}) catch break;
    }
    for (threads[0..started]) |thread| thread.join();

    // If a thread could not start, drain the rest on this thread. Cancellation
    // still stops new work.
    while (!cancel.load(.acquire)) {
        const index = shared.next.fetchAdd(1, .monotonic);
        if (index >= hosts.len) break;
        if (outcomes[index] == null) {
            outcomes[index] = runHost(
                allocator,
                options,
                hosts[index],
                command,
                cancel,
            );
        }
    }

    var failed: usize = 0;
    var cancelled: usize = 0;
    for (outcomes) |*maybe| {
        if (maybe.* == null) {
            maybe.* = .{ .output = tryEmpty(allocator), .cancelled = true };
        }
        const outcome = maybe.*.?;
        if (outcome.cancelled) {
            cancelled += 1;
        } else if (outcome.exit_code != 0) {
            failed += 1;
        }
    }

    if (options.json) {
        writeJson(allocator, out, hosts, outcomes);
    } else {
        for (outcomes, hosts) |maybe, host| {
            const outcome = maybe.?;
            out.print("==> {s} <==\n", .{host}) catch {};
            if (outcome.cancelled) {
                out.print("{s}: cancelled\n", .{host}) catch {};
                continue;
            }
            if (outcome.output.len != 0) {
                out.writeAll(outcome.output) catch {};
                if (outcome.output[outcome.output.len - 1] != '\n') {
                    out.writeAll("\n") catch {};
                }
            }
            if (outcome.truncated) {
                out.print("{s}: output truncated\n", .{host}) catch {};
            }
            out.print("{s}: exit {d}\n", .{ host, outcome.exit_code }) catch {};
        }
    }

    if (cancelled != 0) {
        err.print(
            "davinci: cancelled; {d} of {d} targets did not finish\n",
            .{ cancelled, hosts.len },
        ) catch {};
        return 1;
    }
    if (failed != 0) {
        err.print("davinci: {d} of {d} targets failed\n", .{ failed, hosts.len }) catch {};
        return 1;
    }
    return 0;
}

const Worker = struct {
    allocator: std.mem.Allocator,
    options: Options,
    hosts: []const []const u8,
    command: []const []const u8,
    outcomes: []?HostOutcome,
    next: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    cancel: *std.atomic.Value(bool),
};

fn workerMain(worker: *Worker) void {
    while (true) {
        if (worker.cancel.load(.acquire)) return;
        const index = worker.next.fetchAdd(1, .monotonic);
        if (index >= worker.hosts.len) return;
        if (worker.cancel.load(.acquire)) return;
        worker.outcomes[index] = runHost(
            worker.allocator,
            worker.options,
            worker.hosts[index],
            worker.command,
            worker.cancel,
        );
    }
}

fn runHost(
    allocator: std.mem.Allocator,
    options: Options,
    host: []const u8,
    command: []const []const u8,
    cancel: *std.atomic.Value(bool),
) HostOutcome {
    if (options.runner) |runner| {
        return runner.runFn(runner.context, allocator, host, command, options.timeout_ms, cancel);
    }
    return sshRun(allocator, options, host, command, cancel);
}

fn sshRun(
    allocator: std.mem.Allocator,
    options: Options,
    host: []const u8,
    command: []const []const u8,
    cancel: *std.atomic.Value(bool),
) HostOutcome {
    if (cancel.load(.acquire)) return .{ .output = &.{}, .cancelled = true };

    const timeout_text = std.fmt.allocPrint(allocator, "{d}", .{options.timeout_ms}) catch
        return messageOutcome(allocator, "out of memory");
    defer allocator.free(timeout_text);

    var remote_argv: std.ArrayList([]const u8) = .empty;
    defer remote_argv.deinit(allocator);
    remote_argv.appendSlice(allocator, &.{
        "davinci",
        "run",
        "--here",
        "--timeout",
        timeout_text,
        "--",
    }) catch return messageOutcome(allocator, "out of memory");
    remote_argv.appendSlice(allocator, command) catch
        return messageOutcome(allocator, "out of memory");

    const command_z = remote.buildCommand(
        allocator,
        options.remote_program,
        remote_argv.items,
        host,
    ) catch return messageOutcome(allocator, "out of memory");
    defer allocator.free(command_z);
    const host_z = allocator.dupeSentinel(u8, host, 0) catch
        return messageOutcome(allocator, "out of memory");
    defer allocator.free(host_z);

    var fds: [2]c.fd_t = undefined;
    if (c.pipe(&fds) != 0) return messageOutcome(allocator, "could not create a pipe");
    const read_fd = fds[0];
    const write_fd = fds[1];
    var parent_write_open = true;
    defer {
        if (parent_write_open) _ = c.close(write_fd);
    }
    defer _ = c.close(read_fd);
    _ = c.fcntl(read_fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
    _ = c.fcntl(write_fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
    _ = c.fcntl(read_fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true })));

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0)
        return messageOutcome(allocator, "could not prepare ssh");
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    if (c.posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", 0, 0) != 0 or
        c.posix_spawn_file_actions_adddup2(&actions, write_fd, 1) != 0 or
        c.posix_spawn_file_actions_adddup2(&actions, write_fd, 2) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, read_fd) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, write_fd) != 0)
        return messageOutcome(allocator, "could not prepare ssh");

    var spawn_argv = [_:null]?[*:0]const u8{
        options.ssh_path.ptr,
        host_z.ptr,
        command_z.ptr,
    };
    var pid: c.pid_t = undefined;
    if (c.posix_spawn(&pid, options.ssh_path.ptr, &actions, null, &spawn_argv, @ptrCast(c.environ)) != 0)
        return messageOutcome(allocator, "could not start ssh");

    _ = c.close(write_fd);
    parent_write_open = false;

    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(allocator);
    var truncated = false;
    var child_done = false;
    var child_status: u8 = 255;
    var killed = false;
    var killed_at: i64 = 0;

    while (true) {
        if (cancel.load(.acquire) and !killed) {
            _ = c.kill(pid, .TERM);
            killed = true;
            killed_at = nowMs();
        }

        var poll_fds = [_]std.posix.pollfd{.{
            .fd = read_fd,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const ready = std.posix.poll(&poll_fds, poll_slice_ms) catch 0;
        if (ready > 0 and poll_fds[0].revents != 0) {
            while (true) {
                var buffer: [8192]u8 = undefined;
                const count = c.read(read_fd, &buffer, buffer.len);
                switch (c.errno(count)) {
                    .SUCCESS => {
                        const length: usize = @intCast(count);
                        if (length == 0) break;
                        const room = capture_limit - output.items.len;
                        if (length > room) {
                            output.appendSlice(allocator, buffer[0..room]) catch {};
                            truncated = true;
                        } else {
                            output.appendSlice(allocator, buffer[0..length]) catch {};
                        }
                        if (truncated) {
                            // Keep draining so the child never blocks on a full pipe.
                            continue;
                        }
                    },
                    .AGAIN => break,
                    .INTR => continue,
                    else => break,
                }
            }
        }

        if (!child_done) {
            var raw: c_int = 0;
            const waited = c.waitpid(pid, &raw, c.W.NOHANG);
            if (waited == pid) {
                child_done = true;
                const status: u32 = @bitCast(raw);
                if (c.W.IFEXITED(status)) {
                    child_status = c.W.EXITSTATUS(status);
                } else if (c.W.IFSIGNALED(status)) {
                    child_status = @intCast(@min(255, 128 + @as(u32, @intCast(@backingInt(c.W.TERMSIG(status))))));
                }
            } else if (waited < 0 and c.errno(waited) != .INTR) {
                child_done = true;
            }
        }

        if (killed and !child_done and
            nowMs() - killed_at >= cancel_grace_ms)
        {
            _ = c.kill(pid, .KILL);
            killed_at = nowMs() + 60 * 1000;
        }
        if (child_done) {
            // Drain the final bytes after the last poll.
            continueReading(read_fd, allocator, &output, &truncated);
            break;
        }
    }

    return .{
        .output = output.toOwnedSlice(allocator) catch &.{},
        .exit_code = child_status,
        .cancelled = killed,
        .truncated = truncated,
    };
}

fn continueReading(
    read_fd: c.fd_t,
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    truncated: *bool,
) void {
    while (true) {
        var buffer: [8192]u8 = undefined;
        const count = c.read(read_fd, &buffer, buffer.len);
        switch (c.errno(count)) {
            .SUCCESS => {
                const length: usize = @intCast(count);
                if (length == 0) return;
                const room = capture_limit - output.items.len;
                if (length > room) {
                    output.appendSlice(allocator, buffer[0..room]) catch {};
                    truncated.* = true;
                } else {
                    output.appendSlice(allocator, buffer[0..length]) catch {};
                }
            },
            .AGAIN => return,
            .INTR => continue,
            else => return,
        }
    }
}

fn messageOutcome(allocator: std.mem.Allocator, text: []const u8) HostOutcome {
    return .{
        .output = allocator.dupe(u8, text) catch &.{},
        .exit_code = 255,
    };
}

fn nowMs() i64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(i64, @intCast(time.sec)) * std.time.ms_per_s +
        @divTrunc(@as(i64, @intCast(time.nsec)), std.time.ns_per_ms);
}

fn tryEmpty(allocator: std.mem.Allocator) []const u8 {
    return allocator.alloc(u8, 0) catch &.{};
}

fn splitHosts(
    allocator: std.mem.Allocator,
    text: []const u8,
) std.mem.Allocator.Error![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(allocator);
    var iterator = std.mem.splitScalar(u8, text, ',');
    while (iterator.next()) |host| {
        if (host.len == 0) continue;
        try list.append(allocator, host);
    }
    return list.toOwnedSlice(allocator);
}

fn writeJson(
    allocator: std.mem.Allocator,
    out: *std.Io.Writer,
    hosts: []const []const u8,
    outcomes: []?HostOutcome,
) void {
    _ = allocator;
    out.writeAll("{\"targets\":[") catch {};
    for (outcomes, hosts, 0..) |maybe, host, index| {
        if (index != 0) out.writeAll(",") catch {};
        const outcome = maybe.?;
        out.writeAll("{\"target\":") catch {};
        writeJsonString(out, host);
        out.writeAll(",\"output\":") catch {};
        writeJsonString(out, outcome.output);
        out.writeAll(",\"exit_code\":") catch {};
        if (outcome.cancelled) {
            out.writeAll("null") catch {};
        } else {
            out.print("{d}", .{outcome.exit_code}) catch {};
        }
        out.print(
            ",\"cancelled\":{s},\"truncated\":{s}}}",
            .{
                if (outcome.cancelled) "true" else "false",
                if (outcome.truncated) "true" else "false",
            },
        ) catch {};
    }
    out.writeAll("]}\n") catch {};
}

/// JSON strings must be valid UTF-8 even when a remote process wrote bytes
/// that are not. Invalid bytes become U+FFFD.
fn writeJsonString(out: *std.Io.Writer, bytes: []const u8) void {
    out.writeAll("\"") catch {};
    var index: usize = 0;
    while (index < bytes.len) {
        const byte = bytes[index];
        switch (byte) {
            '"' => out.writeAll("\\\"") catch {},
            '\\' => out.writeAll("\\\\") catch {},
            '\n' => out.writeAll("\\n") catch {},
            '\r' => out.writeAll("\\r") catch {},
            '\t' => out.writeAll("\\t") catch {},
            0x08 => out.writeAll("\\b") catch {},
            0x0c => out.writeAll("\\f") catch {},
            0...0x07, 0x0b, 0x0e...0x1f => out.print("\\u{x:0>4}", .{byte}) catch {},
            0x20...0x21, 0x23...0x5b, 0x5d...0x7f => out.writeByte(byte) catch {},
            else => {
                const length = std.unicode.utf8ByteSequenceLength(byte) catch {
                    out.writeAll("\u{FFFD}") catch {};
                    index += 1;
                    continue;
                };
                if (index + length > bytes.len or
                    !std.unicode.utf8ValidateSlice(bytes[index .. index + length]))
                {
                    out.writeAll("\u{FFFD}") catch {};
                    index += 1;
                    continue;
                }
                out.writeAll(bytes[index .. index + length]) catch {};
                index += length;
                continue;
            },
        }
        index += 1;
    }
    out.writeAll("\"") catch {};
}

const testing = std.testing;

test "splitHosts preserves order and drops empty segments" {
    const hosts = try splitHosts(testing.allocator, "a,b,,c");
    defer testing.allocator.free(hosts);
    try testing.expectEqual(@as(usize, 3), hosts.len);
    try testing.expectEqualStrings("a", hosts[0]);
    try testing.expectEqualStrings("b", hosts[1]);
    try testing.expectEqualStrings("c", hosts[2]);
}

test "json escapes control bytes and invalid utf8" {
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    writeJsonString(&buffer.writer, "ok\n\"x\"\xff");
    try testing.expectEqualStrings("\"ok\\n\\\"x\\\"\u{FFFD}\"", buffer.written());
}

test "partial failure is reported and the overall code reflects it" {
    const Fake = struct {
        fn run(
            _: *anyopaque,
            allocator: std.mem.Allocator,
            host: []const u8,
            _: []const []const u8,
            _: u32,
            _: *std.atomic.Value(bool),
        ) HostOutcome {
            const text = std.fmt.allocPrint(allocator, "{s} out", .{host}) catch &.{};
            return .{
                .output = text,
                .exit_code = if (std.mem.eql(u8, host, "b")) 7 else 0,
            };
        }
    };
    var marker: u8 = 0;
    var cancel = std.atomic.Value(bool).init(false);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    const code = runCore(
        testing.allocator,
        .{
            .timeout_ms = 1000,
            .runner = .{ .context = &marker, .runFn = Fake.run },
        },
        "a,b,c",
        &.{"true"},
        &out.writer,
        &err.writer,
        &cancel,
    );
    try testing.expectEqual(@as(u8, 1), code);
    try testing.expect(std.mem.indexOf(u8, out.written(), "targets: a,b,c") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "b: exit 7") != null);
    try testing.expect(std.mem.indexOf(u8, err.written(), "1 of 3 targets failed") != null);
}

test "all success exits zero" {
    const Fake = struct {
        fn run(
            _: *anyopaque,
            allocator: std.mem.Allocator,
            _: []const u8,
            _: []const []const u8,
            _: u32,
            _: *std.atomic.Value(bool),
        ) HostOutcome {
            _ = allocator;
            return .{ .output = &.{}, .exit_code = 0 };
        }
    };
    var marker: u8 = 0;
    var cancel = std.atomic.Value(bool).init(false);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    const code = runCore(
        testing.allocator,
        .{
            .timeout_ms = 1000,
            .runner = .{ .context = &marker, .runFn = Fake.run },
        },
        "a,b",
        &.{"true"},
        &out.writer,
        &err.writer,
        &cancel,
    );
    try testing.expectEqual(@as(u8, 0), code);
    try testing.expectEqualStrings("", err.written());
}

test "cancellation stops new targets and reports them" {
    const Fake = struct {
        fn run(
            context: *anyopaque,
            allocator: std.mem.Allocator,
            _: []const u8,
            _: []const []const u8,
            _: u32,
            cancel: *std.atomic.Value(bool),
        ) HostOutcome {
            _ = context;
            _ = allocator;
            cancel.store(true, .seq_cst);
            return .{ .output = &.{}, .exit_code = 0 };
        }
    };
    var marker: u8 = 0;
    var cancel = std.atomic.Value(bool).init(false);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    const code = runCore(
        testing.allocator,
        .{
            .timeout_ms = 1000,
            .jobs = 1,
            .runner = .{ .context = &marker, .runFn = Fake.run },
        },
        "a,b,c",
        &.{"true"},
        &out.writer,
        &err.writer,
        &cancel,
    );
    try testing.expectEqual(@as(u8, 1), code);
    try testing.expect(std.mem.indexOf(u8, out.written(), "a: exit 0") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "b: cancelled") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "c: cancelled") != null);
    try testing.expect(std.mem.indexOf(u8, err.written(), "cancelled") != null);
}

test "sshRun captures stdout and stderr and forwards the exit code" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(base);
    const script_path = try std.fmt.allocPrintSentinel(
        testing.allocator,
        "{s}/ssh.sh",
        .{base},
        0,
    );
    defer testing.allocator.free(script_path);
    {
        const file = try tmp.dir.createFile(testing.io, "ssh.sh", .{
            .permissions = .fromMode(0o755),
        });
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, "#!/bin/sh\nprintf 'hello\\n'\nprintf 'warn\\n' >&2\nexit 7\n");
    }
    var cancel = std.atomic.Value(bool).init(false);
    const outcome = sshRun(
        testing.allocator,
        .{ .ssh_path = script_path, .timeout_ms = 1000 },
        "mac",
        &.{
            "true",
        },
        &cancel,
    );
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 7), outcome.exit_code);
    try testing.expect(!outcome.cancelled);
    try testing.expectEqualStrings("hello\nwarn\n", outcome.output);
}

test "a missing ssh executable is reported without a target crash" {
    var cancel = std.atomic.Value(bool).init(false);
    const outcome = sshRun(
        testing.allocator,
        .{ .ssh_path = "/nonexistent/davinci-ssh", .timeout_ms = 1000 },
        "mac",
        &.{"true"},
        &cancel,
    );
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 255), outcome.exit_code);
    try testing.expect(std.mem.indexOf(u8, outcome.output, "could not start ssh") != null);
}

test "an already cancelled target does not spawn" {
    var cancel = std.atomic.Value(bool).init(true);
    const outcome = sshRun(
        testing.allocator,
        .{ .ssh_path = "/nonexistent/davinci-ssh", .timeout_ms = 1000 },
        "mac",
        &.{"true"},
        &cancel,
    );
    defer outcome.deinit(testing.allocator);
    try testing.expect(outcome.cancelled);
    try testing.expectEqualStrings("", outcome.output);
}

test "json output records cancellation and failure" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const hosts = [_][]const u8{ "a", "b" };
    const outcomes = [_]?HostOutcome{
        .{ .output = "ok\n", .exit_code = 0 },
        .{ .output = &.{}, .cancelled = true },
    };
    writeJson(testing.allocator, &out.writer, &hosts, @constCast(&outcomes));
    try testing.expectEqualStrings(
        "{\"targets\":[{\"target\":\"a\",\"output\":\"ok\\n\",\"exit_code\":0,\"cancelled\":false,\"truncated\":false},{\"target\":\"b\",\"output\":\"\",\"exit_code\":null,\"cancelled\":true,\"truncated\":false}]}\n",
        out.written(),
    );
}
