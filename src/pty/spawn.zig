//! Starts a child in a new session with a fresh PTY on its standard streams.
//!
//! Uses posix_spawn, never fork: the daemon may run threads, and fork in a
//! threaded process can deadlock the child before exec.

const std = @import("std");
const c = std.c;
const sys = @import("sys.zig");
const pty_mod = @import("pty.zig");
const launcher = @import("launcher.zig");
const child_exit = @import("child-exit.zig");

const Pty = pty_mod.Pty;
const Size = pty_mod.Size;
const Diagnostic = pty_mod.Diagnostic;
const record = pty_mod.record;
const lastErrno = pty_mod.lastErrno;

pub const Options = struct {
    /// Executable to run. Defaults to `argv[0]`. Relative paths resolve
    /// against the child's working directory without a PATH search.
    path: ?[:0]const u8 = null,
    /// Run another private mode of the launcher image in this session and
    /// terminal instead of `path`. `argv[0]` names the new image.
    rerun_launcher: bool = false,
    /// Must not be empty. `argv[0]` may differ from `path`, as for a login
    /// shell started as `-zsh`.
    argv: []const [:0]const u8,
    /// The complete environment. Nothing is inherited from the daemon.
    env: []const [:0]const u8,
    /// Working directory for the child. Null keeps the daemon's.
    cwd: ?[:0]const u8 = null,
    size: Size,
    /// Keep a slave descriptor open in the returned child. Darwin flushes
    /// unread slave output when the last slave descriptor closes, so a daemon
    /// that must publish a child's final output holds a reference across the
    /// exit and drains before closing it.
    hold_slave: bool = false,
};

/// A running child and its controlling PTY.
///
/// The caller owns the master and the sole right to reap the direct child,
/// even if it already exited. Transfer both together to the event loop.
pub const Child = struct {
    pid: c.pid_t,
    pty: Pty,
    /// Present when `Options.hold_slave` was requested. The adopter keeps it
    /// open across the child's exit and closes it after the final drain.
    slave: ?c.fd_t = null,

    /// Clean up a spawned child that could not be adopted.
    pub fn abort(self: *Child) void {
        if (self.slave) |slave| _ = c.close(slave);
        self.pty.close();
        child_exit.abort(self.pid);
        self.* = undefined;
    }
};

pub const Error = pty_mod.OpenError || error{
    InvalidArgument,
    EnvironmentTooLarge,
    OutOfMemory,
    LauncherPath,
    LaunchChannel,
    SpawnInit,
    FileActions,
    Spawn,
    ControllingTty,
    Exec,
};

/// Opens a PTY of `options.size` and runs `options.argv` on it.
///
/// The child is a session leader with the slave as its controlling terminal
/// and fd 0, 1 and 2. It starts with an empty signal mask, default signal
/// dispositions and no other descriptors. On error all descriptors are
/// closed and any child created by this call is reaped.
pub fn spawn(gpa: std.mem.Allocator, options: Options, diag: ?*Diagnostic) Error!Child {
    var image_path: [c.PATH_MAX]u8 = undefined;
    var length: u32 = image_path.len;
    if (c._NSGetExecutablePath(&image_path, &length) != 0) {
        record(diag, .launcher_path, .NAMETOOLONG);
        return error.LauncherPath;
    }
    const path: [*:0]const u8 = @ptrCast(&image_path);
    return spawnWithLauncher(gpa, path, options, diag);
}

pub fn spawnWithLauncher(
    gpa: std.mem.Allocator,
    launcher_path: [*:0]const u8,
    options: Options,
    diag: ?*Diagnostic,
) Error!Child {
    if (options.argv.len == 0) return error.InvalidArgument;

    // A relative launcher path must be resolved before the child changes cwd.
    var absolute_path: [c.PATH_MAX]u8 = undefined;
    const image = if (launcher_path[0] == '/')
        launcher_path
    else
        c.realpath(launcher_path, &absolute_path) orelse {
            record(diag, .launcher_path, lastErrno());
            return error.LauncherPath;
        };
    const path: [*:0]const u8 = if (options.rerun_launcher)
        image
    else if (options.path) |wanted| wanted.ptr else options.argv[0].ptr;

    const argv = try gpa.allocSentinel(?[*:0]const u8, options.argv.len + 3, null);
    defer gpa.free(argv);
    argv[0] = "davincid";
    argv[1] = launcher.argument;
    argv[2] = path;
    for (options.argv, argv[3..]) |item, *slot| slot.* = item.ptr;
    const environment = try launcher.encodeEnvironment(gpa, options.env);
    defer gpa.free(environment);

    const opened = try Pty.openWithSlave(options.size, diag);
    var pty = opened.pty;
    errdefer pty.close();
    var setup_slave: ?c.fd_t = opened.slave;
    defer if (setup_slave) |slave| {
        _ = c.close(slave);
    };

    var channel = try openChannel(diag);
    defer _ = c.close(channel[0]);
    defer if (channel[1] != -1) {
        _ = c.close(channel[1]);
    };

    var attr: c.posix_spawnattr_t = undefined;
    const attr_rc = c.posix_spawnattr_init(&attr);
    if (attr_rc != 0) {
        record(diag, .spawn_init, @fromBackingInt(@intCast(attr_rc)));
        return error.SpawnInit;
    }
    defer _ = c.posix_spawnattr_destroy(&attr);
    if (configureAttr(&attr)) |errno| {
        record(diag, .spawn_init, errno);
        return error.SpawnInit;
    }

    var actions: c.posix_spawn_file_actions_t = undefined;
    const actions_rc = c.posix_spawn_file_actions_init(&actions);
    if (actions_rc != 0) {
        record(diag, .file_actions, @fromBackingInt(@intCast(actions_rc)));
        return error.FileActions;
    }
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    if (configureActions(&actions, pty.slavePath(), options.cwd, channel[1])) |errno| {
        record(diag, .file_actions, errno);
        return error.FileActions;
    }

    var pid: c.pid_t = undefined;
    const empty_env = [_:null]?[*:0]const u8{};
    const rc = c.posix_spawn(&pid, image, &actions, &attr, argv.ptr, &empty_env);
    if (rc != 0) {
        // posix_spawn reports the error number directly, including bad cwd.
        record(diag, .spawn, @fromBackingInt(@intCast(rc)));
        return error.Spawn;
    }

    // The launcher already owns the slave and is waiting for its environment.
    // A daemon that needs the child's final output asks to hold our copy:
    // Darwin flushes unread slave output when the last slave descriptor
    // closes, so the adopter drains before releasing it.
    var held_slave: ?c.fd_t = null;
    errdefer {
        if (held_slave) |held| _ = c.close(held);
    }
    if (options.hold_slave) {
        held_slave = opened.slave;
    } else {
        _ = c.close(opened.slave);
    }
    setup_slave = null;

    _ = c.close(channel[1]);
    channel[1] = -1;
    if (launcher.exchange(channel[0], environment)) |failure| {
        record(diag, failure.step, failure.errno);
        pty.close();
        child_exit.abort(pid);
        return switch (failure.step) {
            .controlling_tty => error.ControllingTty,
            .exec => error.Exec,
            else => error.LaunchChannel,
        };
    }

    return .{ .pid = pid, .pty = pty, .slave = held_slave };
}

fn openChannel(diag: ?*Diagnostic) error{LaunchChannel}![2]c.fd_t {
    var sockets: [2]c.fd_t = undefined;
    if (c.socketpair(c.AF.LOCAL, c.SOCK.STREAM, 0, &sockets) != 0) {
        record(diag, .launch_channel, lastErrno());
        return error.LaunchChannel;
    }
    errdefer {
        _ = c.close(sockets[0]);
        _ = c.close(sockets[1]);
    }
    const cloexec: c_int = c.FD_CLOEXEC;
    if (c.fcntl(sockets[0], c.F.SETFD, cloexec) == -1 or
        c.fcntl(sockets[1], c.F.SETFD, cloexec) == -1)
    {
        record(diag, .launch_channel, lastErrno());
        return error.LaunchChannel;
    }

    // The file actions replace fd 0–3. Keep their source outside that range
    // even when the daemon entered with some standard descriptors closed.
    if (sockets[1] <= launcher.fd) {
        const moved = c.fcntl(sockets[1], c.F.DUPFD_CLOEXEC, launcher.fd + 1);
        if (moved == -1) {
            record(diag, .launch_channel, lastErrno());
            return error.LaunchChannel;
        }
        _ = c.close(sockets[1]);
        sockets[1] = moved;
    }
    return sockets;
}

fn configureAttr(attr: *c.posix_spawnattr_t) ?c.E {
    // SETSID: isolate the child in its own session for terminal job control.
    // CLOEXEC_DEFAULT: only descriptors named by file actions survive.
    // SETSIGDEF + SETSIGMASK: the daemon's handlers, ignored signals and
    // blocked mask must not leak into a user's shell.
    const flags: c.POSIX_SPAWN = .{
        .SETSID = true,
        .CLOEXEC_DEFAULT = true,
        .SETSIGDEF = true,
        .SETSIGMASK = true,
    };
    var rc = c.posix_spawnattr_setflags(attr, flags);
    if (rc != 0) return @fromBackingInt(@intCast(rc));

    var empty: c.sigset_t = undefined;
    _ = c.sigemptyset(&empty);
    rc = sys.posix_spawnattr_setsigmask(attr, &empty);
    if (rc != 0) return @fromBackingInt(@intCast(rc));

    var all: c.sigset_t = undefined;
    _ = c.sigfillset(&all);
    rc = sys.posix_spawnattr_setsigdefault(attr, &all);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    return null;
}

fn configureActions(
    actions: *c.posix_spawn_file_actions_t,
    slave_path: [:0]const u8,
    cwd: ?[:0]const u8,
    channel: c.fd_t,
) ?c.E {
    // Darwin requires TIOCSCTTY from the session leader for job control.
    // Opening the slave here only wires up the child's standard streams.
    const open_flags: c.O = .{ .ACCMODE = .RDWR, .NOCTTY = true };
    var rc = c.posix_spawn_file_actions_addopen(actions, 0, slave_path.ptr, @bitCast(open_flags), 0);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    rc = c.posix_spawn_file_actions_adddup2(actions, 0, 1);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    rc = c.posix_spawn_file_actions_adddup2(actions, 0, 2);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    rc = c.posix_spawn_file_actions_adddup2(actions, channel, launcher.fd);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    rc = c.posix_spawn_file_actions_addclose(actions, channel);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    if (cwd) |dir| {
        rc = c.posix_spawn_file_actions_addchdir_np(actions, dir.ptr);
        if (rc != 0) return @fromBackingInt(@intCast(rc));
    }
    return null;
}
