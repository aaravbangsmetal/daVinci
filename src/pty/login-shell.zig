//! Prepares a login shell from the daemon's account and inherited environment.

const std = @import("std");
const c = std.c;
const spawn_mod = @import("spawn.zig");
const pty = @import("pty.zig");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    /// Environment inherited by the daemon at startup.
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

pub fn spawn(
    gpa: Allocator,
    options: Options,
    diag: ?*pty.Diagnostic,
) (spawn_mod.Error || error{ AccountLookup, AccountNotFound })!spawn_mod.Child {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const allocator = arena.allocator();
    const account = try lookupAccount(allocator, c.getuid());
    return spawn_mod.spawn(gpa, try prepare(allocator, account, options, &.{}), diag);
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
        .name = try allocator.dupeZ(u8, std.mem.span(name)),
        .home = try allocator.dupeZ(u8, std.mem.span(home)),
        .shell = if (shell[0] == 0) "/bin/sh" else try allocator.dupeZ(u8, std.mem.span(shell)),
    };
}

/// All generated strings and vectors live in the caller's arena. Inherited
/// entries are borrowed until the existing launcher encodes the environment.
fn prepare(
    allocator: Allocator,
    account: Account,
    options: Options,
    args: []const [:0]const u8,
) (Allocator.Error || error{InvalidArgument})!spawn_mod.Options {
    const shell_name = std.fs.path.basename(account.shell);
    if (account.shell.len == 0 or account.shell[0] != '/' or shell_name.len == 0 or
        account.home.len == 0 or account.home[0] != '/' or account.name.len == 0 or
        std.mem.indexOfScalar(u8, options.pane, 0) != null or
        std.mem.indexOfScalar(u8, options.socket, 0) != null)
        return error.InvalidArgument;

    const argv = try allocator.alloc([:0]const u8, 1 + args.len);
    argv[0] = try std.fmt.allocPrintSentinel(allocator, "-{s}", .{shell_name}, 0);
    @memcpy(argv[1..], args);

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
    return std.fmt.allocPrintSentinel(allocator, "{s}={s}", .{ key, value }, 0);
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
