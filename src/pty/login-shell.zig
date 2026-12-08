//! Prepares a login shell from the daemon's account and inherited environment.

const std = @import("std");
const c = std.c;
const spawn_mod = @import("spawn.zig");
const pty = @import("pty.zig");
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
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const allocator = arena.allocator();
    const account = try lookupAccount(allocator, c.getuid());
    var prepared = try prepare(allocator, account, options);
    // The daemon publishes the shell's last output before it reports exit.
    prepared.hold_slave = true;
    return spawn_mod.spawn(gpa, prepared, diag);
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

/// All generated strings and vectors live in the caller's arena. Inherited
/// entries are borrowed until the existing launcher encodes the environment.
fn prepare(
    allocator: Allocator,
    account: Account,
    options: Options,
) (Allocator.Error || error{InvalidArgument})!spawn_mod.Options {
    const shell_name = std.fs.path.basename(account.shell);
    if (account.shell.len == 0 or account.shell[0] != '/' or shell_name.len == 0 or
        account.home.len == 0 or account.home[0] != '/' or account.name.len == 0 or
        std.mem.indexOfScalar(u8, options.pane, 0) != null or
        std.mem.indexOfScalar(u8, options.socket, 0) != null)
        return error.InvalidArgument;

    const argv = try allocator.alloc([:0]const u8, 1);
    argv[0] = try allocator.printSentinel("-{s}", .{shell_name}, 0);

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

test "login shell: respect inherited locale and PATH, replace shell and pane metadata" {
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
    try testing.expectEqualStrings("/bin/zsh", launch.path.?);
    try testing.expectEqualStrings("/tmp", launch.cwd.?);
    try testing.expectEqual(@as(usize, 1), launch.argv.len);
    try testing.expectEqualStrings("-zsh", launch.argv[0]);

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
}

test "login shell: reject invalid account paths and embedded terminators" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    var account = test_account;
    account.shell = "zsh";
    try testing.expectError(error.InvalidArgument, prepare(arena.allocator(), account, test_options));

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
    var options = try prepare(allocator, .{ .name = test_account.name, .home = home, .shell = shell }, test_options);
    var argv: [4][:0]const u8 = undefined;
    if (command) |script| {
        argv = .{ options.argv[0], "-i", "-c", script };
        options.argv = &argv;
    }
    var output: [4096]u8 = undefined;
    const run = try harness.runToExit(options, &output);
    try harness.expectExitedZero(run.status);
}
