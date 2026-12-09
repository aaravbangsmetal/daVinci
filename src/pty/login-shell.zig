//! Prepares a login shell from the daemon's account and inherited environment.

const std = @import("std");
const c = std.c;
const spawn_mod = @import("spawn.zig");
const pty = @import("pty.zig");
const launcher = @import("launcher.zig");
const login_session = @import("login-session.zig");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    /// Environment inherited by the daemon at startup. Never take this
    /// vector from a client request.
    inherited_env: []const [:0]const u8,
    pane: []const u8,
    socket: []const u8,
    /// Null starts in the account's home directory.
    cwd: ?[:0]const u8 = null,
    size: pty.Size,
};

const Account = struct {
    name: [:0]const u8,
    home: [:0]const u8,
    shell: [:0]const u8,
};

/// Resolve the daemon user's account and launch its login shell. On a
/// preparation error the PTY has yet to open and diag is untouched.
pub fn spawn(
    gpa: Allocator,
    options: Options,
    diag: ?*pty.Diagnostic,
) (spawn_mod.Error || error{ AccountLookup, AccountNotFound })!spawn_mod.Child {
    return spawnWithLauncher(gpa, null, options, diag);
}

/// Same as `spawn` with an explicit launcher image. Tests use the built
/// davincid binary; production resolves its own image.
pub fn spawnWithLauncher(
    gpa: Allocator,
    launcher_path: ?[*:0]const u8,
    options: Options,
    diag: ?*pty.Diagnostic,
) (spawn_mod.Error || error{ AccountLookup, AccountNotFound })!spawn_mod.Child {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const allocator = arena.allocator();
    const account = try lookupAccount(allocator, c.getuid());
    var prepared = if (loginAvailable())
        try prepare(allocator, account, options)
    else blk: {
        // No login record is possible, but a pane must still open.
        std.log.warn("pty: /usr/bin/login is unavailable; starting the shell directly", .{});
        break :blk try prepareDirect(allocator, account, options);
    };
    // The daemon publishes the shell's last output before it reports exit.
    prepared.hold_slave = true;
    if (launcher_path) |path| return spawn_mod.spawnWithLauncher(gpa, path, prepared, diag);
    return spawn_mod.spawn(gpa, prepared, diag);
}

fn loginAvailable() bool {
    return c.access(login_session.login_path, c.X_OK) == 0;
}

fn lookupAccount(
    allocator: Allocator,
    uid: c.uid_t,
) error{ AccountLookup, AccountNotFound, OutOfMemory }!Account {
    var initial_buffer: [4096]u8 = undefined;
    var buffer: []u8 = &initial_buffer;
    var record: c.passwd = undefined;
    var result: ?*c.passwd = null;

    // Directory Services records can be larger than the common case.
    while (true) {
        const rc = c.getpwuid_r(uid, &record, buffer.ptr, buffer.len, &result);
        if (rc == 0) break;
        if (rc != @backingInt(c.E.RANGE) or buffer.len == 64 * 1024)
            return error.AccountLookup;
        buffer = try allocator.alloc(u8, buffer.len * 2);
    }

    const account = result orelse return error.AccountNotFound;
    const name = account.name orelse return error.AccountLookup;
    const home = account.dir orelse return error.AccountLookup;
    const shell = account.shell orelse "";
    return .{
        .name = try allocator.dupeSentinel(u8, std.mem.span(name), 0),
        .home = try allocator.dupeSentinel(u8, std.mem.span(home), 0),
        .shell = if (shell[0] == 0) "/bin/sh" else try allocator.dupeSentinel(u8, std.mem.span(shell), 0),
    };
}

/// Start the account shell through `login(1)` so macOS prints its login
/// record, keeps utmpx and reads `.hushlogin`. The launcher runs a supervisor
/// that starts `login` and reports the shell's status, because `login` always
/// exits zero.
///
/// `-l` keeps the requested working directory: `login` would otherwise chdir
/// to the account home. It also leaves argv[0] without a leading hyphen, so
/// the wrapper adds that itself when it starts the shell.
fn prepare(
    allocator: Allocator,
    account: Account,
    options: Options,
) (Allocator.Error || error{InvalidArgument})!spawn_mod.Options {
    var base = try prepareBase(allocator, account, options, .login);
    base.path = null;
    base.rerun_launcher = true;
    return base;
}

/// Start the account shell directly, as before, when `login` is missing.
fn prepareDirect(
    allocator: Allocator,
    account: Account,
    options: Options,
) (Allocator.Error || error{InvalidArgument})!spawn_mod.Options {
    return prepareBase(allocator, account, options, .direct);
}

const Mode = enum { login, direct };

/// All generated strings and vectors live in the caller's arena. Inherited
/// entries are borrowed until the existing launcher encodes the environment.
fn prepareBase(
    allocator: Allocator,
    account: Account,
    options: Options,
    mode: Mode,
) (Allocator.Error || error{InvalidArgument})!spawn_mod.Options {
    const shell_name = std.fs.path.basename(account.shell);
    if (account.shell.len == 0 or account.shell[0] != '/' or shell_name.len == 0 or
        account.home.len == 0 or account.home[0] != '/' or account.name.len == 0 or
        std.mem.indexOfScalar(u8, options.pane, 0) != null or
        std.mem.indexOfScalar(u8, options.socket, 0) != null)
        return error.InvalidArgument;

    const argv = try allocator.alloc([:0]const u8, switch (mode) {
        .direct => 1,
        .login => 5,
    });
    switch (mode) {
        .direct => argv[0] = try allocator.printSentinel("-{s}", .{shell_name}, 0),
        .login => {
            argv[0] = "davincid";
            argv[1] = launcher.argument;
            argv[2] = login_session.supervisor_marker;
            argv[3] = account.name;
            argv[4] = account.shell;
        },
    }

    var env: std.ArrayList([:0]const u8) = .empty;
    try env.appendSlice(allocator, &.{
        "TERM=xterm-256color",
        "COLORTERM=truecolor",
        "TERM_PROGRAM=daVinci",
        try envEntry(allocator, "DAVINCI_PANE", options.pane),
        try envEntry(allocator, "DAVINCI_SOCKET", options.socket),
        try envEntry(allocator, "SHELL", account.shell),
    });
    const defaults = .{
        .{ "HOME", account.home },
        .{ "USER", account.name },
        .{ "LOGNAME", account.name },
        .{ "PATH", "/usr/bin:/bin:/usr/sbin:/sbin" },
        .{ "LANG", "en_US.UTF-8" },
    };
    var inherited_defaults = @as([defaults.len]bool, @splat(false));
    for (options.inherited_env) |entry| {
        const end = std.mem.indexOfScalar(u8, entry, '=') orelse continue;
        if (end == 0) continue;
        const key = entry[0..end];
        if (strip(key)) continue;
        inline for (defaults, 0..) |default, i| {
            if (std.mem.eql(u8, key, default[0])) inherited_defaults[i] = true;
        }
        try env.append(allocator, entry);
    }
    inline for (defaults, inherited_defaults) |default, inherited| {
        if (!inherited) try env.append(allocator, try envEntry(allocator, default[0], default[1]));
    }
    return .{
        .path = account.shell,
        .argv = argv,
        .env = env.items,
        .cwd = options.cwd orelse account.home,
        .size = options.size,
    };
}

fn envEntry(allocator: Allocator, key: []const u8, value: []const u8) Allocator.Error![:0]const u8 {
    return allocator.printSentinel("{s}={s}", .{ key, value }, 0);
}

fn strip(key: []const u8) bool {
    // A pane gets its own metadata. Launchd/XPC and Core Foundation use
    // private variables to describe the daemon's launch context.
    for ([_][]const u8{
        "DAVINCI_",      "XPC_", "__XPC_", "LAUNCHD_", "__LAUNCHD_", "__CF",
        "TERM_PROGRAM_",
    }) |prefix| {
        if (std.mem.startsWith(u8, key, prefix)) return true;
    }
    for ([_][]const u8{ "TERM", "COLORTERM", "TERM_PROGRAM", "SHELL", "LaunchInstanceID", "SECURITYSESSIONID" }) |name| {
        if (std.mem.eql(u8, key, name)) return true;
    }
    return false;
}

const testing = std.testing;
const test_options: Options = .{
    .inherited_env = &.{},
    .pane = "test-pane",
    .socket = "/tmp/davinci-test.sock",
    .size = .{ .cols = 80, .rows = 24 },
};
const test_account: Account = .{
    .name = "davinci-test",
    .home = "/tmp/davinci-test",
    .shell = "/bin/zsh",
};

test "login shell: start through login with the account and the requested cwd" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var options = test_options;
    options.cwd = "/tmp";
    options.inherited_env = &.{
        "LANG=fr_CA.UTF-8",
        "LC_CTYPE=C",
        "PATH=/custom/bin:/bin",
        "SSH_AUTH_SOCK=/tmp/test-agent=socket",
        "DAVINCI_PROFILE=dev",
        "DAVINCI_PANE=stale",
        "DAVINCI_SOCKET=stale",
        "TERM=dumb",
        "COLORTERM=stale",
        "TERM_PROGRAM=other",
        "TERM_PROGRAM_VERSION=stale",
        "SHELL=/bin/false",
        "XPC_SERVICE_NAME=daemon",
        "__CF_USER_TEXT_ENCODING=internal",
        "LAUNCHD_SOCKET=internal",
        "LaunchInstanceID=internal",
        "SECURITYSESSIONID=internal",
    };
    const launch = try prepare(arena.allocator(), test_account, options);
    try testing.expect(launch.path == null);
    try testing.expect(launch.rerun_launcher);
    try testing.expectEqualStrings("/tmp", launch.cwd.?);
    try testing.expectEqual(@as(usize, 5), launch.argv.len);
    try testing.expectEqualStrings("davincid", launch.argv[0]);
    try testing.expectEqualStrings(launcher.argument, launch.argv[1]);
    try testing.expectEqualStrings(login_session.supervisor_marker, launch.argv[2]);
    try testing.expectEqualStrings("davinci-test", launch.argv[3]);
    try testing.expectEqualStrings("/bin/zsh", launch.argv[4]);

    const expected = [_][]const u8{
        "TERM=xterm-256color",
        "COLORTERM=truecolor",
        "TERM_PROGRAM=daVinci",
        "DAVINCI_PANE=test-pane",
        "DAVINCI_SOCKET=/tmp/davinci-test.sock",
        "SHELL=/bin/zsh",
        "LANG=fr_CA.UTF-8",
        "LC_CTYPE=C",
        "PATH=/custom/bin:/bin",
        "SSH_AUTH_SOCK=/tmp/test-agent=socket",
        "HOME=/tmp/davinci-test",
        "USER=davinci-test",
        "LOGNAME=davinci-test",
    };
    try testing.expectEqual(expected.len, launch.env.len);
    for (expected, launch.env) |entry, actual| try testing.expectEqualStrings(entry, actual);

    // A default home keeps the account's directory instead of the process's.
    var no_cwd = test_options;
    no_cwd.cwd = null;
    const home_launch = try prepare(arena.allocator(), test_account, no_cwd);
    try testing.expectEqualStrings("/tmp/davinci-test", home_launch.cwd.?);
}

test "login shell: the fallback starts the shell directly" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const launch = try prepareDirect(arena.allocator(), test_account, test_options);
    try testing.expectEqualStrings("/bin/zsh", launch.path.?);
    try testing.expect(!launch.rerun_launcher);
    try testing.expectEqual(@as(usize, 1), launch.argv.len);
    try testing.expectEqualStrings("-zsh", launch.argv[0]);
    try testing.expectEqualStrings("/tmp/davinci-test", launch.cwd.?);
}

test "login shell: no quiet flag is ever passed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const launch = try prepare(arena.allocator(), test_account, test_options);
    for (launch.argv) |argument| try testing.expectEqual(std.mem.indexOf(u8, argument, "-q"), null);
}

test "login shell: reject invalid account paths and embedded terminators" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    var account = test_account;
    account.shell = "zsh";
    try testing.expectError(error.InvalidArgument, prepare(arena.allocator(), account, test_options));
    try testing.expectError(error.InvalidArgument, prepareDirect(arena.allocator(), account, test_options));

    var options = test_options;
    options.socket = "/tmp/socket\x00suffix";
    try testing.expectError(error.InvalidArgument, prepare(arena.allocator(), test_account, options));
}

test "login shell: preparation frees allocations on failure" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            _ = try prepare(arena.allocator(), test_account, test_options);
        }
    }.run, .{});

    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            _ = try prepareDirect(arena.allocator(), test_account, test_options);
        }
    }.run, .{});
}

test "login shell: current account resolves to a spawn request" {
    var options = test_options;
    // Fail at the chdir action, before running any of the account's scripts.
    options.cwd = "/dev/null";
    var diag: pty.Diagnostic = undefined;
    try testing.expectError(error.Spawn, spawn(testing.allocator, options, &diag));
    try testing.expectEqual(pty.Step.spawn, diag.step);
    try testing.expectEqual(c.E.NOTDIR, diag.errno);
}

test "login shell: zsh uses login startup and gets PATH and UTF-8 in a PTY" {
    try checkShell("/bin/zsh", ".zprofile",
        \\[[ -o login && -o interactive ]] && command -v stty >/dev/null &&
        \\  locale charmap | grep -qx UTF-8
        \\exit $?
    , null);
}

test "login shell: bash uses login startup and gets PATH and UTF-8 in a PTY" {
    try checkShell("/bin/bash", ".bash_profile",
        \\shopt -q login_shell && [[ $- == *i* ]] && command -v stty >/dev/null &&
        \\  locale charmap | grep -qx UTF-8
        \\exit $?
    , null);
}

test "login shell: fish uses login startup and gets PATH and UTF-8 in a PTY" {
    // Fish is optional on macOS. The verification host can supply an isolated
    // upstream executable by absolute path.
    const executable = c.getenv("DAVINCI_TEST_FISH") orelse return error.SkipZigTest;
    // Fish ignores exit during config.fish. Run the assertions immediately
    // after startup and require the marker set by the isolated config.
    try checkShell(std.mem.span(executable), ".config/fish/config.fish", "set -g davinci_test_started 1\n",
        \\test "$davinci_test_started" = 1; and status is-login; and status is-interactive
        \\and command -q stty; and locale charmap | grep -qx UTF-8
    );
}

fn checkShell(shell: [:0]const u8, profile: []const u8, contents: []const u8, command: ?[:0]const u8) !void {
    const harness = @import("spawn-test.zig");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    if (std.fs.path.dirname(profile)) |dir| try tmp.dir.createDirPath(testing.io, dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = profile, .data = contents });

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var path_buffer: [c.PATH_MAX]u8 = undefined;
    const path_len = try tmp.dir.realPath(testing.io, &path_buffer);
    const home = try allocator.dupeSentinel(u8, path_buffer[0..path_len], 0);
    var options = try prepareDirect(allocator, .{ .name = test_account.name, .home = home, .shell = shell }, test_options);
    var argv: [4][:0]const u8 = undefined;
    if (command) |script| {
        argv = .{ options.argv[0], "-i", "-c", script };
        options.argv = &argv;
    }
    var output: [4096]u8 = undefined;
    const run = try harness.runToExit(options, &output);
    try harness.expectExitedZero(run.status);
}

// ------------------------------------------------------------ login session

const LastLog = extern struct {
    tv: c.timeval,
    line: [32]u8,
    host: [256]u8,
};

extern "c" fn getlastlogxbyname(name: [*:0]const u8, entry: *LastLog) ?*LastLog;

const Session = struct {
    status: u32,
    output: []u8,
};

/// Starts a real login session for the account and drives it with `commands`.
fn runSession(
    allocator: Allocator,
    cwd: ?[:0]const u8,
    env: []const [:0]const u8,
    commands: []const u8,
    buffer: []u8,
) !Session {
    const harness = @import("spawn-test.zig");
    const test_launcher: [:0]const u8 = @import("pty_test_options").launcher_path ++ "";
    var child = try spawnWithLauncher(allocator, test_launcher.ptr, .{
        .inherited_env = env,
        .pane = "login-test-pane",
        .socket = "/tmp/davinci-login-test.sock",
        .cwd = cwd,
        .size = test_options.size,
    }, null);
    defer child.pty.close();
    defer if (child.slave) |slave| {
        _ = c.close(slave);
    };

    var input: [1024]u8 = undefined;
    const length = @min(commands.len, input.len - 1);
    @memcpy(input[0..length], commands[0..length]);
    // A multiline Zig literal has no newline after its last line.
    input[length] = '\n';
    var written: usize = 0;
    while (written < length + 1) {
        const n = c.write(child.pty.master, input[written..].ptr, length + 1 - written);
        if (n < 0) {
            if (c.errno(n) == .INTR) continue;
            return error.Write;
        }
        if (n == 0) return error.Write;
        written += @intCast(n);
    }

    const output = harness.readAll(child.pty.master, buffer) catch |err| {
        _ = c.kill(child.pid, .KILL);
        _ = harness.reapWithin(child.pid);
        return err;
    };
    const status = harness.reapWithin(child.pid) orelse return error.Timeout;
    return .{ .status = status, .output = output };
}

fn loginShellIntegration(comptime commands: []const u8, expect_status: u8) !void {
    if (!loginAvailable()) {
        std.debug.print("login shell: /usr/bin/login is unavailable\n", .{});
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const account = try lookupAccount(allocator, c.getuid());
    const name = std.fs.path.basename(account.shell);
    if (!std.mem.eql(u8, name, "zsh")) {
        std.debug.print("login shell: the account shell is not zsh; the integration test needs a quiet shell\n", .{});
        return error.SkipZigTest;
    }

    var home_buffer: [c.PATH_MAX:0]u8 = undefined;
    const hush = std.fmt.bufPrintSentinel(home_buffer[0..home_buffer.len], "{s}/.hushlogin", .{account.home}, 0) catch
        return error.PathTooLong;
    if (c.access(hush.ptr, c.F_OK) == 0) {
        std.debug.print("login shell: the account home has .hushlogin\n", .{});
        return error.SkipZigTest;
    }

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".zshrc", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".zprofile", .data = "" });
    var zdot_buffer: [c.PATH_MAX]u8 = undefined;
    const zdot_len = try tmp.dir.realPath(testing.io, &zdot_buffer);
    const zdot = try allocator.dupeSentinel(u8, zdot_buffer[0..zdot_len], 0);

    var cwd_tmp = testing.tmpDir(.{});
    defer cwd_tmp.cleanup();
    var cwd_buffer: [c.PATH_MAX]u8 = undefined;
    const cwd_len = try cwd_tmp.dir.realPath(testing.io, &cwd_buffer);
    const cwd = try allocator.dupeSentinel(u8, cwd_buffer[0..cwd_len], 0);

    const env = [_][:0]const u8{
        "LANG=en_US.UTF-8",
        "LOGIN_TEST_VALUE=custom-value",
        try allocator.printSentinel("ZDOTDIR={s}", .{zdot}, 0),
    };

    // A fresh account has no last-login entry and a refused login never
    // writes one. Warm up once, then require the record before asserting the
    // banner. This never turns a refusal into a pass.
    var buffer: [16 * 1024]u8 = undefined;
    const warm = try runSession(allocator, cwd, &env, "exit 0\n", &buffer);
    if (!c.W.IFEXITED(warm.status) or c.W.EXITSTATUS(warm.status) != 0) {
        std.debug.print("login shell: login(1) refused the session; skipping\n", .{});
        return error.SkipZigTest;
    }
    var lastlog: LastLog = undefined;
    if (getlastlogxbyname(account.name.ptr, &lastlog) == null or lastlog.line[0] == 0) {
        std.debug.print("login shell: login(1) wrote no last-login record; skipping\n", .{});
        return error.SkipZigTest;
    }

    const session = try runSession(allocator, cwd, &env, commands, &buffer);
    try testing.expect(c.W.IFEXITED(session.status));
    try testing.expectEqual(expect_status, c.W.EXITSTATUS(session.status));
    try testing.expect(std.mem.indexOf(u8, session.output, "Last login:") != null);
    try testing.expect(std.mem.indexOf(u8, session.output, "PANE=login-test-pane") != null);
    try testing.expect(std.mem.indexOf(u8, session.output, "SOCKET=/tmp/davinci-login-test.sock") != null);
    try testing.expect(std.mem.indexOf(u8, session.output, "VALUE=custom-value") != null);
    try testing.expect(std.mem.indexOf(u8, session.output, "TERM=xterm-256color") != null);
    try testing.expect(std.mem.indexOf(u8, session.output, "COLORTERM=truecolor") != null);
    try testing.expect(std.mem.indexOf(u8, session.output, "TERM_PROGRAM=daVinci") != null);
    try testing.expect(std.mem.indexOf(u8, session.output, "LOGIN=yes") != null);
    // The shell echoes the typed command first, which also contains "PWD=".
    const pwd_marker = "\nPWD=";
    if (std.mem.indexOf(u8, session.output, pwd_marker)) |start| {
        const actual = std.mem.sliceTo(session.output[start + pwd_marker.len ..], '\n');
        try testing.expectEqualStrings(cwd, actual);
    } else return error.MissingCwd;
}

test "login shell: a default pane prints the login record, keeps the cwd and exits with the shell status" {
    try loginShellIntegration(
        \\echo PANE=$DAVINCI_PANE
        \\echo SOCKET=$DAVINCI_SOCKET
        \\echo VALUE=$LOGIN_TEST_VALUE
        \\echo TERM=$TERM
        \\echo COLORTERM=$COLORTERM
        \\echo TERM_PROGRAM=$TERM_PROGRAM
        \\[[ -o login ]] && echo LOGIN=yes || echo LOGIN=no
        \\echo PWD=$(pwd -P)
        \\exit 7
    , 7);
}

test "login shell: .hushlogin suppresses the login record" {
    if (!loginAvailable()) {
        std.debug.print("login shell: /usr/bin/login is unavailable\n", .{});
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const account = try lookupAccount(allocator, c.getuid());
    var hush_buffer: [c.PATH_MAX:0]u8 = undefined;
    const hush = std.fmt.bufPrintSentinel(hush_buffer[0..hush_buffer.len], "{s}/.hushlogin", .{account.home}, 0) catch
        return error.PathTooLong;
    if (c.access(hush.ptr, c.F_OK) != 0) {
        // login(1) reads .hushlogin from the passwd home, not $HOME. Writing
        // the owner's home from a test would change their machine, so this
        // case only runs where the account already has the file.
        std.debug.print("login shell: the account home has no .hushlogin; not creating one\n", .{});
        return error.SkipZigTest;
    }
    var buffer: [8 * 1024]u8 = undefined;
    const session = try runSession(allocator, null, &.{}, "exit 0\n", &buffer);
    try testing.expect(std.mem.indexOf(u8, session.output, "Last login:") == null);
}
