//! Run a `davinci` command on another machine through the system SSH client.
//!
//! The host is one argument to `/usr/bin/ssh`, never a shell fragment. The
//! remaining arguments are quoted for the remote shell that OpenSSH starts,
//! and `--on <host>` is removed before forwarding. Nothing from stderr is
//! parsed as protocol or output.

const std = @import("std");
const c = std.c;

pub const Options = struct {
    /// The SSH executable. Tests replace it with a local script.
    ssh_path: [:0]const u8 = "/usr/bin/ssh",
    /// The program to invoke in the remote login environment.
    remote_program: []const u8 = "davinci",
};

pub const Error = error{
    Spawn,
    WaitFailed,
} || std.mem.Allocator.Error;

/// Build one remote command string, quoted for a POSIX shell. `argv` includes
/// the local program name; the host is not part of it.
pub fn buildCommand(
    allocator: std.mem.Allocator,
    program: []const u8,
    argv: []const []const u8,
    host: []const u8,
) std.mem.Allocator.Error![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try appendQuoted(&out, allocator, program);

    var in_prefix = true;
    var index: usize = if (argv.len == 0) 0 else 1;
    while (index < argv.len) : (index += 1) {
        const token = argv[index];
        if (in_prefix and std.mem.eql(u8, token, "--on")) {
            if (index + 1 < argv.len and std.mem.eql(u8, argv[index + 1], host)) {
                index += 1;
                continue;
            }
        }
        if (in_prefix and !std.mem.startsWith(u8, token, "-")) in_prefix = false;
        try out.append(allocator, ' ');
        try appendQuoted(&out, allocator, token);
    }
    return out.toOwnedSliceSentinel(allocator, 0);
}

fn appendQuoted(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    bytes: []const u8,
) std.mem.Allocator.Error!void {
    try out.append(allocator, '\'');
    for (bytes) |byte| {
        if (byte == '\'') {
            try out.appendSlice(allocator, "'\\''");
        } else {
            try out.append(allocator, byte);
        }
    }
    try out.append(allocator, '\'');
}

pub fn run(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    host: []const u8,
    options: Options,
    err: *std.Io.Writer,
) u8 {
    const command = buildCommand(allocator, options.remote_program, argv, host) catch {
        err.print("davinci: out of memory\n", .{}) catch {};
        return 1;
    };
    defer allocator.free(command);

    const host_z = allocator.dupeSentinel(u8, host, 0) catch {
        err.print("davinci: out of memory\n", .{}) catch {};
        return 1;
    };
    defer allocator.free(host_z);

    var spawn_argv = [_:null]?[*:0]const u8{
        options.ssh_path.ptr,
        host_z.ptr,
        command.ptr,
    };
    var pid: c.pid_t = undefined;
    const rc = c.posix_spawn(
        &pid,
        options.ssh_path.ptr,
        null,
        null,
        &spawn_argv,
        @ptrCast(c.environ),
    );
    if (rc != 0) {
        err.print("davinci: could not start ssh\n", .{}) catch {};
        return 1;
    }

    var status: c_int = 0;
    while (true) {
        const waited = c.waitpid(pid, &status, 0);
        if (waited == pid) break;
        if (waited < 0) {
            if (c.errno(waited) == .INTR) continue;
            err.print("davinci: could not wait for ssh\n", .{}) catch {};
            return 1;
        }
    }
    const raw: u32 = @bitCast(status);
    if (c.W.IFEXITED(raw)) return c.W.EXITSTATUS(raw);
    if (c.W.IFSIGNALED(raw)) return @intCast(@min(255, 128 + @backingInt(c.W.TERMSIG(raw))));
    return 1;
}

const testing = std.testing;

test "remote command quotes every forwarded argument" {
    const command = try buildCommand(
        testing.allocator,
        "davinci",
        &.{ "davinci", "--on", "you@mac.local", "send", "abcd", "it's ready" },
        "you@mac.local",
    );
    defer testing.allocator.free(command);
    try testing.expectEqualStrings(
        "'davinci' 'send' 'abcd' 'it'\\''s ready'",
        command,
    );
}

test "remote command keeps later --on text as data" {
    const command = try buildCommand(
        testing.allocator,
        "davinci",
        &.{ "davinci", "--on", "mac", "send", "abcd", "--text", "--on" },
        "mac",
    );
    defer testing.allocator.free(command);
    try testing.expectEqualStrings("'davinci' 'send' 'abcd' '--text' '--on'", command);
}

test "a fake ssh receives the host and command and its exit code is forwarded" {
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
    const capture_path = try std.fmt.allocPrint(
        testing.allocator,
        "{s}/args.txt",
        .{base},
    );
    defer testing.allocator.free(capture_path);

    const script = try std.fmt.allocPrint(
        testing.allocator,
        "#!/bin/sh\nprintf '%s\\n' \"$@\" > '{s}'\nexit 7\n",
        .{capture_path},
    );
    defer testing.allocator.free(script);
    {
        const file = try tmp.dir.createFile(testing.io, "ssh.sh", .{
            .permissions = .fromMode(0o755),
        });
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, script);
    }

    var err_writer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err_writer.deinit();
    const code = run(
        testing.allocator,
        &.{ "davinci", "--on", "you@mac.local", "ls", "--json" },
        "you@mac.local",
        .{ .ssh_path = script_path },
        &err_writer.writer,
    );
    try testing.expectEqual(@as(u8, 7), code);

    const captured = try tmp.dir.readFileAlloc(
        testing.io,
        "args.txt",
        testing.allocator,
        .limited(4096),
    );
    defer testing.allocator.free(captured);
    try testing.expectEqualStrings(
        "you@mac.local\n'davinci' 'ls' '--json'\n",
        captured,
    );
}
