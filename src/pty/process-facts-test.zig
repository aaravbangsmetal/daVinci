const std = @import("std");
const c = std.c;
const testing = std.testing;
const process_facts = @import("process-facts.zig");
const Facts = process_facts.Facts;
const BsdInfo = process_facts.BsdInfo;
const spawn = @import("spawn.zig");

extern "c" fn getpgrp() c.pid_t;

const group: c.pid_t = 123;
const tty_dev: u32 = 456;
const leader: BsdInfo = leaderInfo: {
    var info = std.mem.zeroes(BsdInfo);
    info.pid = group;
    info.pgid = group;
    info.tty_pgid = group;
    info.tty_dev = tty_dev;
    info.start_sec = 1;
    @memcpy(info.name[0..5], "sleep");
    @memcpy(info.comm[0..5], "sleep");
    break :leaderInfo info;
};

const Source = struct {
    groups: [2]c.pid_t = @splat(group),
    reports: [2]?BsdInfo = @splat(leader),
    /// The KERN_PROC samples, used only when proc_pidinfo is refused.
    sysctl_reports: [2]?BsdInfo = .{ null, null },
    device: ?u32 = tty_dev,
    path: ?[c.PATH_MAX]u8 = pathBytes("/bin"),
    group_calls: usize = 0,
    info_calls: usize = 0,
    sysctl_calls: usize = 0,

    pub fn foregroundGroup(source: *Source, _: c.fd_t) c.pid_t {
        defer source.group_calls += 1;
        return source.groups[source.group_calls];
    }

    pub fn ttyDevice(source: *Source, _: [:0]const u8) ?u32 {
        return source.device;
    }

    pub fn leaderInfo(source: *Source, _: c.pid_t) ?BsdInfo {
        defer source.info_calls += 1;
        return source.reports[source.info_calls];
    }

    pub fn leaderInfoSysctl(source: *Source, _: c.pid_t) ?BsdInfo {
        defer source.sysctl_calls += 1;
        return source.sysctl_reports[source.sysctl_calls];
    }

    pub fn leaderCwd(source: *Source, _: c.pid_t) ?[c.PATH_MAX]u8 {
        return source.path;
    }

    fn read(source: *Source) Facts {
        return process_facts.readWith(-1, "", source);
    }
};

fn pathBytes(path: []const u8) [c.PATH_MAX]u8 {
    var bytes: [c.PATH_MAX]u8 = @splat(0);
    @memcpy(bytes[0..path.len], path);
    return bytes;
}

fn expectUnknown(facts: *const Facts, expected_group: ?c.pid_t) !void {
    try testing.expectEqual(expected_group, facts.pgid);
    try testing.expect(facts.name() == null);
    try testing.expect(facts.cwd() == null);
}

test "process facts: inspect a real PTY leader and forget it on exit" {
    const launcher_path: [:0]const u8 = @import("pty_test_options").launcher_path ++ "";
    var child = try spawn.spawnWithLauncher(testing.allocator, launcher_path, .{
        .argv = &.{ "/bin/sleep", "30" },
        .env = &.{},
        .cwd = "/private/tmp",
        .size = .{ .cols = 80, .rows = 24 },
    }, null);
    defer if (child.pty.master >= 0) child.pty.close();
    var reaped = false;
    defer if (!reaped) {
        _ = stopChild(child.pid);
    };

    const live = Facts.read(&child.pty);
    try testing.expectEqual(@as(?c.pid_t, child.pid), live.pgid);
    try testing.expect(std.mem.eql(u8, "sleep", live.name() orelse return error.MissingName));
    try testing.expect(std.mem.eql(u8, "/private/tmp", live.cwd() orelse return error.MissingCwd));
    const executable = live.executable() orelse return error.MissingExecutable;
    try testing.expect(std.mem.startsWith(u8, executable, "/"));
    try testing.expect(std.mem.endsWith(u8, executable, "/sleep"));

    reaped = stopChild(child.pid) == child.pid;
    try testing.expect(reaped);
    const exited = Facts.read(&child.pty);
    try testing.expect(exited.name() == null);
    try testing.expect(exited.cwd() == null);
    try testing.expect(exited.executable() == null);

    child.pty.close();
    const closed = Facts.read(&child.pty);
    try expectUnknown(&closed, null);
}

fn stopChild(pid: c.pid_t) c.pid_t {
    _ = c.kill(pid, .KILL);
    while (true) {
        const result = c.waitpid(pid, null, 0);
        if (result != -1 or c.errno(result) != .INTR) return result;
    }
}

test "process facts: a set-user-ID program is read through KERN_PROC" {
    if (c.access("/usr/bin/top", c.X_OK) != 0) return error.SkipZigTest;
    const launcher_path: [:0]const u8 = @import("pty_test_options").launcher_path ++ "";
    var child = try spawn.spawnWithLauncher(testing.allocator, launcher_path, .{
        .argv = &.{ "/usr/bin/top", "-l", "2", "-s", "1" },
        .env = &.{"TERM=xterm-256color"},
        .cwd = "/private/tmp",
        .size = .{ .cols = 80, .rows = 24 },
    }, null);
    defer if (child.pty.master >= 0) child.pty.close();
    var reaped = false;
    defer if (!reaped) {
        _ = stopChild(child.pid);
    };

    // top settles after the first sample; poll so a loaded host cannot race
    // the test.
    var found = false;
    for (0..300) |_| {
        const live = Facts.read(&child.pty);
        if (live.name()) |name| {
            if (std.mem.eql(u8, name, "top")) {
                found = true;
                break;
            }
        }
        var pause: c.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
        _ = c.nanosleep(&pause, null);
    }
    try testing.expect(found);
    reaped = stopChild(child.pid) == child.pid;
}

test "process facts: denied or missing process information stays unknown" {
    var no_device: Source = .{ .device = null };
    const unavailable = no_device.read();
    try expectUnknown(&unavailable, group);
    try testing.expectEqual(@as(usize, 0), no_device.info_calls);

    var no_leader: Source = .{ .reports = .{ null, null } };
    const unknown = no_leader.read();
    try expectUnknown(&unknown, group);

    var no_cwd: Source = .{ .path = null };
    const named = no_cwd.read();
    try testing.expectEqual(@as(?c.pid_t, group), named.pgid);
    try testing.expectEqualStrings("sleep", named.name() orelse return error.MissingName);
    try testing.expect(named.cwd() == null);
}

test "process facts: discard metadata when the group leader changes or exits" {
    var reused = leader;
    reused.start_usec += 1;
    var wrong_terminal = leader;
    wrong_terminal.tty_dev += 1;
    var exited = leader;
    exited.flags = 4; // PROC_FLAG_INEXIT
    var zombie = leader;
    zombie.status = 5; // SZOMB
    var execed = leader;
    execed.name[0] = 'x';

    for ([_]?BsdInfo{ null, reused, wrong_terminal, exited, zombie, execed }) |after| {
        var source: Source = .{ .reports = .{ leader, after } };
        const facts = source.read();
        try expectUnknown(&facts, group);
    }
}

test "process facts: reject a process outside the foreground PTY group" {
    var moved = leader;
    moved.pgid += 1;
    var source: Source = .{ .reports = .{ moved, null } };
    const facts = source.read();
    try expectUnknown(&facts, group);
    try testing.expectEqual(@as(usize, 1), source.info_calls);
}

test "process facts: reject a foreground change even if both leader samples match" {
    for ([_]c.pid_t{ group + 1, 0, -1 }) |next_group| {
        var source: Source = .{ .groups = .{ group, next_group } };
        const facts = source.read();
        try expectUnknown(&facts, null);
    }
}

test "process facts: fall back to KERN_PROC when proc_pidinfo is refused" {
    var source: Source = .{ .reports = .{ null, null }, .sysctl_reports = .{ leader, leader } };
    const facts = source.read();
    try testing.expectEqual(@as(?c.pid_t, group), facts.pgid);
    try testing.expectEqualStrings("sleep", facts.name() orelse return error.MissingName);
    try testing.expectEqualStrings("/bin", facts.cwd() orelse return error.MissingCwd);
    try testing.expectEqual(@as(usize, 2), source.sysctl_calls);
}

test "process facts: the KERN_PROC fallback keeps the before and after race check" {
    var reused = leader;
    reused.start_usec += 1;
    var wrong_terminal = leader;
    wrong_terminal.tty_dev += 1;
    var exited = leader;
    exited.flags = 4; // PROC_FLAG_INEXIT
    var zombie = leader;
    zombie.status = 5; // SZOMB

    for ([_]?BsdInfo{ null, reused, wrong_terminal, exited, zombie }) |after| {
        var source: Source = .{ .reports = .{ null, null }, .sysctl_reports = .{ leader, after } };
        const facts = source.read();
        try expectUnknown(&facts, group);
    }
}

test "process facts: KERN_PROC reads the real process identity" {
    const info = process_facts.sysctlLeaderInfo(c.getpid()) orelse return error.SysctlRefused;
    try testing.expectEqual(@as(u32, @intCast(c.getpid())), info.pid);
    try testing.expectEqual(@as(u32, @intCast(getpgrp())), info.pgid);
    try testing.expect(info.start_sec != 0);
}

test "process facts: use a terminated short name and omit malformed paths" {
    var short_name = leader;
    short_name.name = @splat('x');
    for ([_][c.PATH_MAX]u8{ pathBytes(""), pathBytes("relative"), @splat('/') }) |path| {
        var source: Source = .{ .reports = @splat(short_name), .path = path };
        const facts = source.read();
        try testing.expectEqualStrings("sleep", facts.name() orelse return error.MissingName);
        try testing.expect(facts.cwd() == null);
    }
}
