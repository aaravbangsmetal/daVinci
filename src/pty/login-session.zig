//! Runs a shell through `login(1)` while the daemon still owns the child it
//! reaps.
//!
//! `login(1)` forks the shell as its own child and always exits zero, so the
//! daemon cannot read the shell's status from it. The supervisor is the
//! daemon's direct child: it starts `login`, and the wrapper that `login`
//! starts in the shell's place waits for the shell and sends its status back
//! through a private FIFO. The supervisor then exits with the shell's status.
//! The FIFO lives in a mode-0700 temporary directory and carries four bytes.

const std = @import("std");
const c = std.c;
const launcher = @import("launcher.zig");

pub const supervisor_marker = "--pty-supervise";
pub const wrapper_marker = "--pty-shell";

pub const login_path: [:0]const u8 = "/usr/bin/login";

const status_size = 4;
const wait_slice_ms = 100;
const status_timeout_ms = 5_000;

const StatusKind = enum(u16) { exited = 0, signaled = 1 };

const Outcome = union(enum) {
    exited: u8,
    signaled: c.SIG,
};

pub fn runSupervisor(args: []const [*:0]const u8) noreturn {
    const outcome = supervise(args) catch Outcome{ .exited = 1 };
    switch (outcome) {
        .exited => |code| c._exit(code),
        .signaled => |signal| {
            // Restore the default disposition so the daemon sees the shell's
            // signal rather than a successful exit.
            var action: c.Sigaction = .{ .handler = .{ .handler = c.SIG.DFL }, .mask = 0, .flags = 0 };
            _ = c.sigaction(signal, &action, null);
            _ = c.raise(signal);
            c._exit(128);
        },
    }
}

/// argv after the mode marker: the account name and its shell.
fn supervise(args: []const [*:0]const u8) !Outcome {
    if (args.len < 2) return error.InvalidArgument;
    const user = args[0];
    const shell = args[1];

    var image_buffer: [c.PATH_MAX]u8 = undefined;
    const image = try executablePath(&image_buffer);

    var dir_buffer: [c.PATH_MAX:0]u8 = undefined;
    const directory = try makeTempDirectory(&dir_buffer);
    defer {
        _ = c.rmdir(directory.ptr);
    }
    var fifo_buffer: [c.PATH_MAX]u8 = undefined;
    const fifo = std.fmt.bufPrintSentinel(&fifo_buffer, "{s}/status", .{directory}, 0) catch
        return error.PathTooLong;
    if (mkfifo(fifo.ptr, 0o600) != 0) return error.Fifo;
    defer _ = c.unlink(fifo.ptr);

    // Open the read end before `login` starts: a writer blocks until a reader
    // exists, and `login` waits for the writer.
    const read_fd = c.open(fifo.ptr, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
    if (read_fd < 0) return error.FifoOpen;
    defer _ = c.close(read_fd);

    const argv = [_:null]?[*:0]const u8{
        login_path.ptr,
        "-flpl",
        user,
        image.ptr,
        launcher.argument,
        wrapper_marker,
        fifo.ptr,
        shell,
    };
    var pid: c.pid_t = undefined;
    const envp: [*:null]const ?[*:0]const u8 = @ptrCast(c.environ);
    const spawned = c.posix_spawn(&pid, login_path.ptr, null, null, &argv, envp);
    if (spawned != 0) return error.Spawn;

    var raw: c_int = 0;
    while (true) {
        const waited = c.waitpid(pid, &raw, 0);
        if (waited == pid) break;
        if (waited < 0 and c.errno(waited) == .INTR) continue;
        return error.Wait;
    }
    const login_status: u32 = @bitCast(raw);

    // A zero exit means `login` reached its wait and the wrapper finished, so
    // its four bytes are already in the FIFO. A failure exits before the
    // wrapper exists; take one non-blocking look and report `login` instead.
    const wrapper_finished = c.W.IFEXITED(login_status) and c.W.EXITSTATUS(login_status) == 0;
    var payload: [status_size]u8 = undefined;
    if (readStatus(read_fd, &payload, if (wrapper_finished) status_timeout_ms else 0)) |status| {
        return status;
    }
    if (c.W.IFEXITED(login_status)) return .{ .exited = c.W.EXITSTATUS(login_status) };
    return .{ .exited = 1 };
}

/// argv after the mode marker: the FIFO path and the shell to run.
pub fn runWrapper(args: []const [*:0]const u8) noreturn {
    c._exit(runShell(args) catch 127);
}

fn runShell(args: []const [*:0]const u8) !u8 {
    if (args.len < 2) return error.InvalidArgument;
    const fifo = args[0];
    const shell = args[1];

    const status_fd = c.open(fifo, .{ .ACCMODE = .WRONLY, .CLOEXEC = true });
    if (status_fd < 0) return error.Fifo;
    defer _ = c.close(status_fd);

    // A leading hyphen in argv[0] is the convention every shell reads as a
    // login shell. `login -l` did not add it because it did not start this
    // program as the shell.
    const name = std.fs.path.basename(std.mem.span(shell));
    var argv0_buffer: [c.PATH_MAX]u8 = undefined;
    const argv0 = std.fmt.bufPrintSentinel(&argv0_buffer, "-{s}", .{name}, 0) catch
        return error.PathTooLong;
    const argv = [_:null]?[*:0]const u8{argv0.ptr};

    var pid: c.pid_t = undefined;
    const envp: [*:null]const ?[*:0]const u8 = @ptrCast(c.environ);
    const spawned = c.posix_spawn(&pid, shell, null, null, &argv, envp);
    if (spawned != 0) {
        writeStatus(status_fd, .exited, 127);
        return 127;
    }

    var raw: c_int = 0;
    while (true) {
        const waited = c.waitpid(pid, &raw, 0);
        if (waited == pid) break;
        if (waited < 0 and c.errno(waited) == .INTR) continue;
        writeStatus(status_fd, .exited, 1);
        return 1;
    }
    const status: u32 = @bitCast(raw);
    if (c.W.IFEXITED(status)) {
        const code = c.W.EXITSTATUS(status);
        writeStatus(status_fd, .exited, code);
        return code;
    }
    if (c.W.IFSIGNALED(status)) {
        const signal = c.W.TERMSIG(status);
        writeStatus(status_fd, .signaled, @intCast(@backingInt(signal)));
        return 128;
    }
    writeStatus(status_fd, .exited, 1);
    return 1;
}

fn executablePath(buffer: *[c.PATH_MAX]u8) ![:0]const u8 {
    var size: u32 = buffer.len;
    if (c._NSGetExecutablePath(buffer, &size) != 0) return error.PathTooLong;
    const end = std.mem.indexOfScalar(u8, buffer, 0) orelse return error.PathTooLong;
    return buffer[0..end :0];
}

fn makeTempDirectory(buffer: *[c.PATH_MAX:0]u8) ![:0]const u8 {
    const base = std.mem.span(c.getenv("TMPDIR") orelse "/tmp");
    const trimmed = if (base.len > 1 and base[base.len - 1] == '/') base[0 .. base.len - 1] else base;
    const text = std.fmt.bufPrint(buffer[0..buffer.len], "{s}/davinci-login.XXXXXX", .{trimmed}) catch
        return error.PathTooLong;
    buffer[text.len] = 0;
    const made = mkdtemp(@ptrCast(buffer)) orelse return error.TempDirectory;
    const end = std.mem.indexOfScalar(u8, buffer, 0) orelse return error.TempDirectory;
    return made[0..end :0];
}

fn readStatus(fd: c.fd_t, payload: *[status_size]u8, timeout_ms: usize) ?Outcome {
    var received: usize = 0;
    var waited: usize = 0;
    while (received < payload.len) {
        var fds = [1]c.pollfd{.{ .fd = fd, .events = c.POLL.IN, .revents = 0 }};
        const slice = @min(wait_slice_ms, timeout_ms -| waited);
        const ready = c.poll(&fds, 1, @intCast(slice));
        if (ready == 0) {
            if (waited >= timeout_ms) return null;
            waited += slice;
            continue;
        }
        if (ready < 0) {
            if (c.errno(ready) == .INTR) continue;
            return null;
        }
        const n = c.read(fd, payload[received..].ptr, payload.len - received);
        if (n < 0) {
            const errno = c.errno(n);
            if (errno == .INTR or errno == .AGAIN) continue;
            return null;
        }
        if (n == 0) return null;
        received += @intCast(n);
    }
    const kind = std.mem.readInt(u16, payload[0..2], .little);
    const value = std.mem.readInt(u16, payload[2..4], .little);
    return switch (kind) {
        @backingInt(StatusKind.exited) => .{ .exited = @intCast(value & 0xff) },
        @backingInt(StatusKind.signaled) => .{ .signaled = std.enums.fromInt(c.SIG, value) orelse .TERM },
        else => null,
    };
}

fn writeStatus(fd: c.fd_t, kind: StatusKind, value: u16) void {
    var payload: [status_size]u8 = undefined;
    std.mem.writeInt(u16, payload[0..2], @backingInt(kind), .little);
    std.mem.writeInt(u16, payload[2..4], value, .little);
    var written: usize = 0;
    while (written < payload.len) {
        const n = c.write(fd, payload[written..].ptr, payload.len - written);
        if (n < 0) {
            if (c.errno(n) == .INTR) continue;
            return;
        }
        if (n == 0) return;
        written += @intCast(n);
    }
}

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
extern "c" fn mkfifo(path: [*:0]const u8, mode: c.mode_t) c_int;
