//! On-demand fallback metadata for a daemon-owned PTY.

const std = @import("std");
const c = std.c;
const Pty = @import("pty.zig").Pty;

/// An owned snapshot. Null fields are unknown. Name and cwd are untrusted
/// OS bytes and their slices borrow from this value.
pub const Facts = struct {
    pgid: ?c.pid_t = null,
    name_bytes: [name_capacity]u8 = @splat(0),
    cwd_bytes: [c.PATH_MAX]u8 = @splat(0),
    executable_bytes: [c.PATH_MAX]u8 = @splat(0),

    pub fn name(facts: *const Facts) ?[]const u8 {
        return text(&facts.name_bytes);
    }

    pub fn cwd(facts: *const Facts) ?[]const u8 {
        return text(&facts.cwd_bytes);
    }

    pub fn executable(facts: *const Facts) ?[]const u8 {
        return text(&facts.executable_bytes);
    }

    /// Borrows a live PTY for this call. Only the group leader supplies
    /// metadata, so a surviving pipeline can have a PGID but unknown
    /// name and cwd after its leader has exited.
    pub fn read(pty: *const Pty) Facts {
        return readWith(pty.master, pty.slavePath(), Darwin{});
    }
};

pub fn readWith(master: c.fd_t, slave_path: [:0]const u8, source: anytype) Facts {
    const pgid = source.foregroundGroup(master);
    if (pgid <= 0) return .{};

    const metadata = readLeader(pgid, slave_path, source);
    if (source.foregroundGroup(master) != pgid) return .{};
    return metadata orelse .{ .pgid = pgid };
}

fn readLeader(pgid: c.pid_t, slave_path: [:0]const u8, source: anytype) ?Facts {
    const tty_dev = source.ttyDevice(slave_path) orelse return null;
    const before = source.leaderInfo(pgid) orelse return null;
    if (!before.matches(pgid, tty_dev)) return null;

    const cwd = source.leaderCwd(pgid);
    const Source = switch (@typeInfo(@TypeOf(source))) {
        .pointer => |pointer| pointer.child,
        else => @TypeOf(source),
    };
    // Test fakes may omit the executable lookup; they then report none.
    const executable: ?[c.PATH_MAX]u8 = if (@hasDecl(Source, "leaderPath"))
        source.leaderPath(pgid)
    else
        null;

    // proc_pidinfo calls are separate samples. Reject an exiting or reused
    // PID and an observable exec or foreground change during the lookup.
    const after = source.leaderInfo(pgid) orelse return null;
    if (!after.matches(pgid, tty_dev) or
        before.start_sec != after.start_sec or before.start_usec != after.start_usec or
        !std.mem.eql(u8, &before.name, &after.name) or
        !std.mem.eql(u8, &before.comm, &after.comm)) return null;

    var facts: Facts = .{ .pgid = pgid };
    if (text(&after.name) orelse text(&after.comm)) |name| {
        @memcpy(facts.name_bytes[0..name.len], name);
    }
    if (cwd) |path| {
        if (path[0] == '/' and text(&path) != null) facts.cwd_bytes = path;
    }
    if (executable) |path| {
        if (path[0] == '/' and text(&path) != null) facts.executable_bytes = path;
    }
    return facts;
}

fn text(bytes: []const u8) ?[]const u8 {
    const len = std.mem.indexOfScalar(u8, bytes, 0) orelse return null;
    return if (len == 0) null else bytes[0..len];
}

// Darwin's <sys/proc_info.h>. Unused fields occupy their SDK ABI slots.
const proc_pidtbsdinfo = 3;
const proc_pidvnodepathinfo = 9;
const proc_flag_inexit = 4;
const szomb = 5; // <sys/proc.h>
const comm_capacity = 16; // MAXCOMLEN
const name_capacity = 2 * comm_capacity;

pub const BsdInfo = extern struct {
    flags: u32,
    status: u32,
    xstatus: u32,
    pid: u32,
    unused_parent_and_credentials: [8]u32,
    comm: [comm_capacity]u8,
    name: [name_capacity]u8,
    nfiles: u32,
    pgid: u32,
    pjobc: u32,
    tty_dev: u32,
    tty_pgid: u32,
    nice: i32,
    start_sec: u64,
    start_usec: u64,

    fn matches(info: BsdInfo, pgid: c.pid_t, tty_dev: u32) bool {
        return info.pid == pgid and info.pgid == pgid and
            info.tty_pgid == pgid and info.tty_dev == tty_dev and
            info.status != szomb and info.flags & proc_flag_inexit == 0;
    }
};

const VnodeInfoPath = extern struct {
    // Unused struct vnode_info (stat, vnode type, padding and fsid), LP64.
    vnode_info: [152]u8 align(8),
    path: [c.PATH_MAX]u8,
};

const VnodePathInfo = extern struct {
    cwd: VnodeInfoPath,
    root: VnodeInfoPath,
};

extern "c" fn tcgetpgrp(fd: c.fd_t) c.pid_t;
extern "c" fn proc_pidpath(pid: c_int, buffer: *anyopaque, size: u32) c_int;
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;

const Darwin = struct {
    fn foregroundGroup(_: Darwin, master: c.fd_t) c.pid_t {
        return tcgetpgrp(master);
    }

    fn ttyDevice(_: Darwin, slave_path: [:0]const u8) ?u32 {
        var info: c.Stat = undefined;
        if (c.stat(slave_path, &info) != 0) return null;
        return @bitCast(info.rdev);
    }

    fn leaderInfo(_: Darwin, pid: c.pid_t) ?BsdInfo {
        var info: BsdInfo = undefined;
        if (proc_pidinfo(pid, proc_pidtbsdinfo, 0, &info, @sizeOf(BsdInfo)) != @sizeOf(BsdInfo)) return null;
        return info;
    }

    fn leaderCwd(_: Darwin, pid: c.pid_t) ?[c.PATH_MAX]u8 {
        var info: VnodePathInfo = undefined;
        if (proc_pidinfo(pid, proc_pidvnodepathinfo, 0, &info, @sizeOf(VnodePathInfo)) != @sizeOf(VnodePathInfo)) return null;
        return info.cwd.path;
    }

    pub fn leaderPath(_: Darwin, pid: c.pid_t) ?[c.PATH_MAX]u8 {
        // proc_pidpath rejects buffers smaller than PROC_PIDPATHINFO_MAXSIZE.
        var buffer: [4 * c.PATH_MAX]u8 = @splat(0);
        const length = proc_pidpath(pid, &buffer, buffer.len);
        if (length <= 0) return null;
        const used: usize = @intCast(length);
        // A path that cannot keep its terminator in PATH_MAX is unknown.
        if (used >= c.PATH_MAX) return null;
        var path: [c.PATH_MAX]u8 = @splat(0);
        @memcpy(path[0..used], buffer[0..used]);
        return path;
    }
};
