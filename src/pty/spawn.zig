//! Starts a child in a new session with a fresh PTY on its standard streams.
//!
//! Uses posix_spawn, never fork: the daemon may run threads, and fork in a
//! threaded process can deadlock the child before exec.

const std = @import("std");
const c = std.c;
const sys = @import("sys.zig");
const pty_mod = @import("pty.zig");

const Pty = pty_mod.Pty;
const Size = pty_mod.Size;
const Diagnostic = pty_mod.Diagnostic;
const record = pty_mod.record;

pub const Options = struct {
    /// Executable to run. Defaults to `argv[0]`. Relative paths resolve
    /// against the child's working directory without a PATH search.
    path: ?[:0]const u8 = null,
    /// Must not be empty. `argv[0]` may differ from `path`, as for a login
    /// shell started as `-zsh`.
    argv: []const [:0]const u8,
    /// The complete environment. Nothing is inherited from the daemon.
    env: []const [:0]const u8,
    /// Working directory for the child. Null keeps the daemon's.
    cwd: ?[:0]const u8 = null,
    size: Size,
};

/// A running child and the PTY attached to its standard streams.
///
/// The caller owns both: it must reap `pid` with waitpid(2) and call
/// `pty.close()` exactly once.
pub const Child = struct {
    pid: c.pid_t,
    pty: Pty,
};

pub const Error = pty_mod.OpenError || error{
    InvalidArgument,
    OutOfMemory,
    SpawnInit,
    FileActions,
    Spawn,
};

/// Opens a PTY of `options.size` and runs `options.argv` on it.
///
/// The child is a session leader with the slave as fd 0, 1 and 2 and its
/// source of terminal I/O, an empty signal mask, default signal dispositions
/// and no other descriptors. On error nothing is left open and no child
/// exists. `gpa` is used only for the duration of the call.
pub fn spawn(gpa: std.mem.Allocator, options: Options, diag: ?*Diagnostic) Error!Child {
    if (options.argv.len == 0) return error.InvalidArgument;
    const path = options.path orelse options.argv[0];

    // posix_spawn takes NULL-terminated arrays of C strings.
    const argv = try cStringArray(gpa, options.argv);
    defer gpa.free(argv);
    const envp = try cStringArray(gpa, options.env);
    defer gpa.free(envp);

    const opened = try Pty.openWithSlave(options.size, diag);
    var pty = opened.pty;
    errdefer pty.close();
    defer _ = c.close(opened.slave);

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
    if (configureActions(&actions, pty.slavePath(), options.cwd)) |errno| {
        record(diag, .file_actions, errno);
        return error.FileActions;
    }

    var pid: c.pid_t = undefined;
    const rc = c.posix_spawn(&pid, path, &actions, &attr, argv.ptr, envp.ptr);
    if (rc != 0) {
        // posix_spawn returns the error number. A missing executable and a
        // missing cwd both report ENOENT; no child exists in either case.
        record(diag, .spawn, @fromBackingInt(@intCast(rc)));
        return error.Spawn;
    }

    return .{ .pid = pid, .pty = pty };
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
) ?c.E {
    // Darwin requires TIOCSCTTY from the session leader for job control.
    // Opening the slave here only wires up the child's standard streams.
    const open_flags: c.O = .{ .ACCMODE = .RDWR };
    var rc = c.posix_spawn_file_actions_addopen(actions, 0, slave_path.ptr, @bitCast(open_flags), 0);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    rc = c.posix_spawn_file_actions_adddup2(actions, 0, 1);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    rc = c.posix_spawn_file_actions_adddup2(actions, 0, 2);
    if (rc != 0) return @fromBackingInt(@intCast(rc));
    if (cwd) |dir| {
        rc = c.posix_spawn_file_actions_addchdir_np(actions, dir.ptr);
        if (rc != 0) return @fromBackingInt(@intCast(rc));
    }
    return null;
}

fn cStringArray(gpa: std.mem.Allocator, items: []const [:0]const u8) error{OutOfMemory}![:null]?[*:0]const u8 {
    const array = try gpa.allocSentinel(?[*:0]const u8, items.len, null);
    for (items, array) |item, *slot| slot.* = item.ptr;
    return array;
}
