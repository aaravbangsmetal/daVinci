//! Covers the fail-closed termination boundary with synthetic process tables
//! and real PTYs. Every real child is reaped; escaped processes are cleaned up.

const std = @import("std");
const c = std.c;
const testing = std.testing;

const pty_mod = @import("pty.zig");
const spawn_mod = @import("spawn.zig");
const termination = @import("termination.zig");
const Session = termination.Session;
const Generation = termination.Generation;
const Phase = termination.Phase;
const Lookup = termination.Lookup;
const TokenLookup = termination.TokenLookup;
const SignalResult = termination.SignalResult;
const Uuid = termination.Uuid;
const ProcessInfo = termination.ProcessInfo;
const BsdInfo = @import("process-facts.zig").BsdInfo;

const launcher_path: [:0]const u8 = @import("pty_test_options").launcher_path ++ "";
const test_env = [_][:0]const u8{ "PATH=/usr/bin:/bin", "LANG=C" };
const default_size: pty_mod.Size = .{ .cols = 80, .rows = 24 };
const uid: c.uid_t = 501;
const uuid_a: Uuid = @splat(0xaa);
const uuid_b: Uuid = @splat(0xbb);
const generation: Generation = 7;
const max_wait_ms = 10_000;
const stopped_status = 4; // SSTOP
const zombie_status = 5; // SZOMB

fn baseSession() Session {
    return .{
        .generation = generation,
        .leader_pid = 100,
        .leader_uuid = uuid_a,
        .uid = uid,
    };
}

fn start(sec: u64) termination.Start {
    return .{ .sec = sec, .usec = 1 };
}

fn foundAt(pid: c.pid_t, owner: c.uid_t, session: c.pid_t, status: u32, sec: u64) Lookup {
    return .{ .found = .{
        .pid = pid,
        .uid = owner,
        .start = start(sec),
        .status = status,
        .session = session,
    } };
}

fn found(pid: c.pid_t, owner: c.uid_t, session: c.pid_t, status: u32) Lookup {
    return foundAt(pid, owner, session, status, 10);
}

fn entry(pid: c.pid_t, first: Lookup, second: Lookup) Fake.Entry {
    return .{ .pid = pid, .first = first, .second = second };
}

const Fake = struct {
    const Entry = struct {
        pid: c.pid_t,
        first: Lookup,
        second: Lookup = undefined,
    };
    const TokenRule = struct {
        pid: c.pid_t,
        result: TokenLookup,
    };
    const SignalRule = struct {
        pid: c.pid_t,
        sig: c.SIG,
        result: SignalResult,
    };
    const Record = struct {
        pid: c.pid_t,
        sig: c.SIG,
    };

    leader_uuid: ?Uuid = uuid_a,
    leader_calls: usize = 0,
    list_fails: bool = false,
    pids: []const c.pid_t = &.{},
    entries: []const Entry = &.{},
    tokens: []const TokenRule = &.{},
    rules: []const SignalRule = &.{},
    caller: c.pid_t = 999,
    calls: [16]u8 = @splat(0),
    signals: [16]Record = undefined,
    signal_count: usize = 0,

    pub fn leaderUuid(self: *Fake, _: c.pid_t) ?Uuid {
        self.leader_calls += 1;
        return self.leader_uuid;
    }

    pub fn list(self: *Fake, buffer: []c.pid_t) ?[]c.pid_t {
        if (self.list_fails) return null;
        @memcpy(buffer[0..self.pids.len], self.pids);
        return buffer[0..self.pids.len];
    }

    pub fn lookup(self: *Fake, pid: c.pid_t) Lookup {
        for (self.entries, 0..) |item, index| {
            if (item.pid != pid) continue;
            const call = self.calls[index];
            self.calls[index] = call + 1;
            return if (call == 0) item.first else item.second;
        }
        return .gone;
    }

    pub fn token(self: *Fake, pid: c.pid_t) TokenLookup {
        for (self.tokens) |rule| {
            if (rule.pid == pid) return rule.result;
        }
        return .{ .found = .{ .val = .{ 0, 0, 0, 0, 0, @intCast(pid), 0, 0 } } };
    }

    pub fn signal(self: *Fake, audit: termination.Token, sig: c.SIG) SignalResult {
        const pid: c.pid_t = @intCast(audit.val[5]);
        self.signals[self.signal_count] = .{ .pid = pid, .sig = sig };
        self.signal_count += 1;
        for (self.rules) |rule| {
            if (rule.pid == pid and rule.sig == sig) return rule.result;
        }
        return .delivered;
    }

    pub fn currentPid(self: *Fake) c.pid_t {
        return self.caller;
    }

    fn sentTo(self: *const Fake, pid: c.pid_t, sig: c.SIG) bool {
        for (self.signals[0..self.signal_count]) |record| {
            if (record.pid == pid and record.sig == sig) return true;
        }
        return false;
    }
};

// ------------------------------------------------------------------ boundary

test "termination: a stale generation is not found and inspects nothing" {
    var fake: Fake = .{};
    const session = baseSession();
    try testing.expectError(error.NotFound, termination.requestWith(&session, generation + 1, .hangup, &fake));
    try testing.expectEqual(@as(usize, 0), fake.leader_calls);
    try testing.expectEqual(@as(usize, 0), fake.signal_count);
}

test "termination: a reused anchor UUID fails closed before listing" {
    var fake: Fake = .{ .leader_uuid = uuid_b };
    const session = baseSession();
    try testing.expectError(error.NotFound, termination.requestWith(&session, generation, .hangup, &fake));
    try testing.expectEqual(@as(usize, 1), fake.leader_calls);
    try testing.expectEqual(@as(usize, 0), fake.signal_count);
}

test "termination: an unreadable process list signals nothing" {
    var fake: Fake = .{ .list_fails = true };
    const session = baseSession();
    try testing.expectError(error.ProcessListFailed, termination.requestWith(&session, generation, .hangup, &fake));
    try testing.expectEqual(@as(usize, 0), fake.signal_count);
}

// -------------------------------------------------------------- ownership

test "termination: only same-UID session members are signaled" {
    const pids = [_]c.pid_t{ 100, 101, 102, 103, 104, 105, 106, 107 };
    const entries = [_]Fake.Entry{
        entry(100, found(100, uid, 100, 2), found(100, uid, 100, 2)),
        entry(101, found(101, uid, 100, 2), found(101, uid, 100, 2)),
        // Different real UID.
        entry(102, found(102, uid + 1, 100, 2), found(102, uid + 1, 100, 2)),
        // A descendant that left the session.
        entry(103, found(103, uid, 999, 2), found(103, uid, 999, 2)),
        // Already a zombie.
        entry(104, found(104, uid, 100, zombie_status), undefined),
        // The audit token cannot be obtained.
        entry(105, found(105, uid, 100, 2), found(105, uid, 100, 2)),
        // The PID is reused between the token and the second look.
        entry(106, found(106, uid, 100, 2), foundAt(106, uid, 100, 2, 11)),
        // Stopped, so it also needs SIGCONT.
        entry(107, found(107, uid, 100, stopped_status), found(107, uid, 100, stopped_status)),
    };
    const tokens = [_]Fake.TokenRule{
        .{ .pid = 105, .result = .refused },
    };
    var fake: Fake = .{
        .pids = &pids,
        .entries = &entries,
        .tokens = &tokens,
    };
    const session = baseSession();
    const report = try termination.requestWith(&session, generation, .hangup, &fake);
    try testing.expectEqual(@as(u32, 3), report.signaled);
    try testing.expectEqual(@as(u32, 1), report.gone);
    try testing.expectEqual(@as(u32, 2), report.refused);
    try testing.expectEqual(@as(u32, 2), report.left_alone);

    try testing.expect(fake.sentTo(100, .HUP));
    try testing.expect(fake.sentTo(101, .HUP));
    try testing.expect(fake.sentTo(107, .HUP));
    try testing.expect(fake.sentTo(107, .CONT));
    try testing.expect(!fake.sentTo(102, .HUP));
    try testing.expect(!fake.sentTo(103, .HUP));
    try testing.expect(!fake.sentTo(104, .HUP));
    try testing.expect(!fake.sentTo(105, .HUP));
    try testing.expect(!fake.sentTo(106, .HUP));
}

test "termination: the kill phase sends only SIGKILL" {
    const pids = [_]c.pid_t{100};
    const entries = [_]Fake.Entry{
        entry(100, found(100, uid, 100, stopped_status), found(100, uid, 100, stopped_status)),
    };
    var fake: Fake = .{ .pids = &pids, .entries = &entries };
    const session = baseSession();
    const report = try termination.requestWith(&session, generation, .kill, &fake);
    try testing.expectEqual(@as(u32, 1), report.signaled);
    try testing.expectEqual(@as(usize, 1), fake.signal_count);
    try testing.expect(fake.sentTo(100, .KILL));
    try testing.expect(!fake.sentTo(100, .CONT));
}

test "termination: the daemon never signals itself or a non-positive PID" {
    const pids = [_]c.pid_t{ -1, 0, 999 };
    const entries = [_]Fake.Entry{
        entry(999, found(999, uid, 100, 2), found(999, uid, 100, 2)),
    };
    var fake: Fake = .{ .pids = &pids, .entries = &entries, .caller = 999 };
    const session = baseSession();
    const report = try termination.requestWith(&session, generation, .hangup, &fake);
    try testing.expectEqual(@as(u32, 1), report.left_alone);
    try testing.expectEqual(@as(usize, 0), fake.signal_count);
}

test "termination: identity changes or disappearances before the signal are refused" {
    const pids = [_]c.pid_t{ 100, 101, 102, 103, 104 };
    const entries = [_]Fake.Entry{
        // Session changed between the two samples.
        entry(100, found(100, uid, 100, 2), found(100, uid, 999, 2)),
        // UID changed between the two samples.
        entry(101, found(101, uid, 100, 2), found(101, uid + 1, 100, 2)),
        // Exited between the two samples.
        entry(102, found(102, uid, 100, 2), .gone),
        // Exited before the token was acquired.
        entry(103, found(103, uid, 100, 2), undefined),
        // Exited before the second sample.
        entry(104, found(104, uid, 100, 2), .gone),
    };
    const tokens = [_]Fake.TokenRule{
        .{ .pid = 103, .result = .gone },
    };
    var fake: Fake = .{ .pids = &pids, .entries = &entries, .tokens = &tokens };
    const session = baseSession();
    const report = try termination.requestWith(&session, generation, .kill, &fake);
    try testing.expectEqual(@as(u32, 0), report.signaled);
    try testing.expectEqual(@as(u32, 2), report.refused);
    try testing.expectEqual(@as(u32, 3), report.gone);
    try testing.expectEqual(@as(usize, 0), fake.signal_count);
}

test "termination: a signal denied after proof is refused, not retried with kill(2)" {
    const pids = [_]c.pid_t{100};
    const entries = [_]Fake.Entry{
        entry(100, found(100, uid, 100, 2), found(100, uid, 100, 2)),
    };
    const rules = [_]Fake.SignalRule{
        .{ .pid = 100, .sig = .KILL, .result = .refused },
    };
    var fake: Fake = .{ .pids = &pids, .entries = &entries, .rules = &rules };
    const session = baseSession();
    const report = try termination.requestWith(&session, generation, .kill, &fake);
    try testing.expectEqual(@as(u32, 0), report.signaled);
    try testing.expectEqual(@as(u32, 1), report.refused);
    try testing.expectEqual(@as(usize, 1), fake.signal_count);
}

// --------------------------------------------------------------- real PTYs

fn spawnScript(script: [:0]const u8) !spawn_mod.Child {
    return spawn_mod.spawnWithLauncher(testing.allocator, launcher_path, .{
        .argv = &.{ "/bin/sh", "-c", script },
        .env = &test_env,
        .size = default_size,
    }, null);
}

fn sleepMs(ms: c_int) void {
    _ = c.poll(&[0]c.pollfd{}, 0, ms);
}

fn now() u64 {
    var ts: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &ts) != 0) @panic("clock_gettime failed");
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

fn killAndReap(pid: c.pid_t) void {
    _ = c.kill(pid, .KILL);
    var status: c_int = 0;
    while (true) {
        const rc = c.waitpid(pid, &status, 0);
        if (rc == pid) return;
        if (rc == -1 and c.errno(rc) == .INTR) continue;
        @panic("waitpid failed on a child this test owns");
    }
}

fn reapWithin(pid: c.pid_t) ?u32 {
    var waited: c_int = 0;
    while (waited < max_wait_ms) : (waited += 10) {
        var status: c_int = 0;
        const rc = c.waitpid(pid, &status, c.W.NOHANG);
        if (rc == pid) return @bitCast(status);
        if (rc == -1 and c.errno(rc) != .INTR)
            @panic("waitpid failed on a child this test owns");
        sleepMs(10);
    }
    killAndReap(pid);
    return null;
}

fn expectNoChildren() !void {
    const rc = c.waitpid(-1, null, c.W.NOHANG);
    try testing.expectEqual(@as(c.pid_t, -1), rc);
    try testing.expectEqual(c.E.CHILD, c.errno(rc));
}

/// Reads the master until `needle` and the line it starts are complete.
fn readUntilLine(child: *spawn_mod.Child, buffer: []u8, needle: []const u8) ![]const u8 {
    var len: usize = 0;
    const deadline = now() + @as(u64, max_wait_ms) * std.time.ns_per_ms;
    while (now() < deadline) {
        if (std.mem.indexOf(u8, buffer[0..len], needle)) |at| {
            if (std.mem.indexOfScalar(u8, buffer[at..len], '\n') != null) return buffer[0..len];
        }
        var fds = [1]c.pollfd{.{ .fd = child.pty.master, .events = c.POLL.IN, .revents = 0 }};
        const ready = c.poll(&fds, 1, 50);
        if (ready == 0) continue;
        if (ready < 0) {
            if (c.errno(ready) == .INTR) continue;
            return error.Poll;
        }
        const result = child.pty.drainRead(buffer[len..]);
        len += result.count;
        switch (result.stop) {
            .would_block, .budget => {},
            .eof => return error.Eof,
            .failed => return error.Read,
        }
    }
    return error.Timeout;
}

fn parsePid(output: []const u8, marker: []const u8) !c.pid_t {
    const at = std.mem.indexOf(u8, output, marker) orelse return error.MissingMarker;
    const rest = output[at + marker.len ..];
    var end: usize = 0;
    while (end < rest.len and std.ascii.isDigit(rest[end])) end += 1;
    if (end == 0) return error.MissingPid;
    return std.fmt.parseInt(c.pid_t, rest[0..end], 10);
}

extern "c" fn getsid(pid: c.pid_t) c.pid_t;
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;

fn statusOf(pid: c.pid_t) ?u32 {
    var info: BsdInfo = undefined;
    const size = @sizeOf(BsdInfo);
    if (proc_pidinfo(pid, 3, 0, @ptrCast(&info), size) != size) return null;
    return info.status;
}

fn waitStatus(pid: c.pid_t, stopped: bool) !void {
    const deadline = now() + @as(u64, max_wait_ms) * std.time.ns_per_ms;
    while (now() < deadline) {
        if (statusOf(pid)) |status| {
            if (stopped) {
                if (status == stopped_status) return;
            } else if (status != stopped_status and status != zombie_status) {
                return;
            }
        }
        sleepMs(10);
    }
    return error.Timeout;
}

/// Waits until the PID is no longer a member of the session. This treats a
/// zombie, an exit and a reused PID outside the session as gone without
/// assuming the original process still owns the number.
fn waitDetached(pid: c.pid_t, session_pid: c.pid_t) !void {
    const deadline = now() + @as(u64, max_wait_ms) * std.time.ns_per_ms;
    while (now() < deadline) {
        const sid = getsid(pid);
        if (sid < 0 or sid != session_pid) return;
        sleepMs(10);
    }
    return error.Timeout;
}

fn killIfInSession(pid: c.pid_t, session_pid: c.pid_t) void {
    if (getsid(pid) == session_pid) _ = c.kill(pid, .KILL);
}

/// The parent must not call waitpid here; that would reap the anchor and allow
/// its PID (the session ID) to be reused.
fn waitUnreapedExit(pid: c.pid_t) !void {
    const deadline = now() + @as(u64, max_wait_ms) * std.time.ns_per_ms;
    while (now() < deadline) {
        // A zombie is not reported by proc_pidinfo even while unreaped.
        if (statusOf(pid) == null) return;
        sleepMs(10);
    }
    return error.Timeout;
}

test "termination: hangup continues a stopped job and the kill phase ends the session" {
    var child = try spawnScript("trap '' HUP; set -m; printf 'READY\\n'; sleep 30 & printf 'BG:%s\\n' \"$!\"; wait");
    defer child.pty.close();
    var reaped = false;
    defer if (!reaped) killAndReap(child.pid);

    var buffer: [512]u8 = undefined;
    const output = try readUntilLine(&child, &buffer, "BG:");
    const background = try parsePid(output, "BG:");
    defer killIfInSession(background, child.pid);

    const session = try Session.capture(1, child.pid);
    try testing.expectEqual(child.pid, session.leader_pid);
    // A background group leader is in the session but is not its leader.
    try testing.expectError(error.NotOwned, Session.capture(1, background));

    // Stop the anchor itself: it ignores HUP and must be continued before the
    // kill phase can end it.
    try testing.expectEqual(@as(c_int, 0), c.kill(child.pid, .STOP));
    try waitStatus(child.pid, true);

    const hangup = try termination.request(&session, 1, .hangup);
    try testing.expect(hangup.signaled >= 2);
    try waitStatus(child.pid, false);

    const kill = try termination.request(&session, 1, .kill);
    try testing.expect(kill.signaled >= 2);

    const status = reapWithin(child.pid) orelse return error.Timeout;
    reaped = true;
    try testing.expect(c.W.IFSIGNALED(status));
    try waitDetached(background, child.pid);
    try expectNoChildren();
}

test "termination: a stale generation leaves a live session untouched" {
    var child = try spawnScript("exec /bin/sleep 30");
    defer child.pty.close();
    var reaped = false;
    defer if (!reaped) killAndReap(child.pid);

    const session = try Session.capture(9, child.pid);
    try testing.expectError(error.NotFound, termination.request(&session, 8, .hangup));
    try testing.expect(statusOf(child.pid) != null);

    killAndReap(child.pid);
    reaped = true;
    try expectNoChildren();
}

test "termination: a reaped anchor can no longer prove ownership" {
    var child = try spawnScript("exec /bin/sleep 30");
    defer child.pty.close();
    var reaped = false;
    defer if (!reaped) killAndReap(child.pid);

    const session = try Session.capture(1, child.pid);
    killAndReap(child.pid);
    reaped = true;
    try testing.expectError(error.NotFound, termination.request(&session, 1, .hangup));
    try expectNoChildren();
}

test "termination: a foreign process is never captured" {
    if (c.geteuid() == 0) return error.SkipZigTest;
    try testing.expectError(error.NotOwned, Session.capture(1, 1));
}

test "termination: an unreaped exited anchor still proves its session" {
    var child = try spawnScript("trap '' HUP; set -m; sleep 30 & printf 'BG:%s\n' \"$!\"; sleep 0.3; exit 0");
    defer child.pty.close();
    var reaped = false;
    defer if (!reaped) killAndReap(child.pid);

    var buffer: [512]u8 = undefined;
    const output = try readUntilLine(&child, &buffer, "BG:");
    const background = try parsePid(output, "BG:");
    defer killIfInSession(background, child.pid);
    const session = try Session.capture(1, child.pid);

    // The shell exits but stays unreaped, so its PID remains the session ID.
    try waitUnreapedExit(child.pid);
    const hangup = try termination.request(&session, 1, .hangup);
    try testing.expect(hangup.signaled >= 1);
    try testing.expect(hangup.gone >= 1);

    const kill = try termination.request(&session, 1, .kill);
    try testing.expect(kill.signaled >= 1);

    const status = reapWithin(child.pid) orelse return error.Timeout;
    reaped = true;
    try testing.expect(c.W.IFEXITED(status));
    try waitDetached(background, child.pid);
    try expectNoChildren();
}
