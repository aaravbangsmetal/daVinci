//! Fail-closed termination of the processes that belong to one pane session.
//!
//! A pane's child starts in its own session, so the session ID is the child's
//! PID. The daemon keeps that shell anchor unreaped until the explicit
//! termination path finishes; the unreaped PID cannot be reused, and the
//! session ID stays ours even after the shell exits.
//!
//! Signal targets are individual processes, never `kill(-pgid, ...)`. A PGID
//! can outlive its last member and be reused; enumerating current session
//! members and proving each identity at signal time avoids that class of bug.
//! A process is signaled only after all of these hold:
//!
//!   * the caller's generation still matches the pane generation;
//!   * the unreaped anchor's UUID still matches the UUID captured at spawn;
//!   * the process is in the anchor's session and has the anchor's real UID;
//!   * a task audit token could be obtained for that exact PID;
//!   * the PID's start time and session still match after the token is held.
//!
//! `proc_signal_with_audittoken` then checks the token's PID version, so a PID
//! reused between the last sample and the signal is rejected by the kernel.
//! Anything we cannot prove is left alone and reported, never signaled with a
//! fallback `kill(2)`.

const std = @import("std");
const c = std.c;

/// Monotonic pane generation from the daemon's pane handle.
pub const Generation = u64;

/// Darwin's process UUID from `proc_pid_rusage(RUSAGE_INFO_V0)`.
pub const Uuid = [16]u8;

/// One step of the close sequence. The daemon schedules the five-second
/// grace between `.hangup` and `.kill`, then closes the PTY master.
pub const Phase = enum {
    /// SIGHUP every owned process, then SIGCONT every stopped one.
    hangup,
    /// SIGKILL every owned process that is still present.
    kill,
};

/// What one phase proved and did. Counts only; no process names or contents.
pub const Report = struct {
    /// Owned processes that accepted at least one signal.
    signaled: u32 = 0,
    /// Owned processes that exited before they could be signaled.
    gone: u32 = 0,
    /// Candidates whose ownership or permission could not be proven.
    refused: u32 = 0,
    /// Processes outside the session, including the daemon itself.
    left_alone: u32 = 0,
};

pub const Error = error{
    /// The generation or the anchor identity no longer matches. No signal was
    /// sent and no process was inspected beyond the leader check.
    NotFound,
    /// The process list could not be read. No signal was sent.
    ProcessListFailed,
};

pub const CaptureError = error{NotOwned};

pub const Start = struct {
    sec: u64,
    usec: u64,
};

pub const ProcessInfo = struct {
    pid: c.pid_t,
    uid: c.uid_t,
    start: Start,
    status: u32,
    session: c.pid_t,
};

pub const Lookup = union(enum) {
    found: ProcessInfo,
    gone,
    refused,
};

/// Opaque Darwin audit token. Only `proc_signal_with_audittoken` interprets it.
pub const Token = extern struct {
    val: [8]u32,
};

pub const TokenLookup = union(enum) {
    found: Token,
    gone,
    refused,
};

pub const SignalResult = enum {
    delivered,
    gone,
    refused,
};

/// The process identity a pane records when it spawns its shell. The daemon
/// must keep `leader_pid` unreaped until both phases finish.
pub const Session = struct {
    generation: Generation,
    leader_pid: c.pid_t,
    leader_uuid: Uuid,
    /// Real UID of the daemon and every process the session may contain.
    uid: c.uid_t,

    /// Captures a live, same-UID session leader. Fails closed for a foreign
    /// process, a non-leader, a zombie anchor, or one that is already reaped.
    /// Call this immediately after spawn, while the shell is alive.
    pub fn capture(generation: Generation, leader_pid: c.pid_t) CaptureError!Session {
        if (leader_pid <= 0) return error.NotOwned;
        const info = switch (lookupProcess(leader_pid)) {
            .found => |found| found,
            else => return error.NotOwned,
        };
        const uid = c.geteuid();
        if (info.pid != leader_pid or info.uid != uid or info.session != leader_pid)
            return error.NotOwned;
        const uuid = readUuid(leader_pid) orelse return error.NotOwned;
        return .{
            .generation = generation,
            .leader_pid = leader_pid,
            .leader_uuid = uuid,
            .uid = uid,
        };
    }
};

/// Holds no descriptor or allocation across calls.
pub fn request(session: *const Session, expected: Generation, phase: Phase) Error!Report {
    return requestWith(session, expected, phase, Darwin{});
}

/// Testable core. `source` supplies leader identity, process facts, audit
/// tokens and signals; the production source is `Darwin` below.
pub fn requestWith(
    session: *const Session,
    expected: Generation,
    phase: Phase,
    source: anytype,
) Error!Report {
    // A stale caller must not be able to reach a reused pane or process.
    if (session.generation != expected) return error.NotFound;

    // The UUID survives the shell's exit while the anchor stays unreaped.
    const observed = source.leaderUuid(session.leader_pid) orelse return error.NotFound;
    if (!std.mem.eql(u8, &observed, &session.leader_uuid)) return error.NotFound;

    var buffer: [max_processes]c.pid_t = undefined;
    const pids = source.list(&buffer) orelse return error.ProcessListFailed;

    var report: Report = .{};
    const self_pid = source.currentPid();
    for (pids) |pid| {
        if (pid <= 0) continue;
        if (pid == self_pid) {
            report.left_alone += 1;
            continue;
        }

        const before = switch (source.lookup(pid)) {
            .found => |info| info,
            .gone => {
                report.gone += 1;
                continue;
            },
            .refused => {
                report.refused += 1;
                continue;
            },
        };
        if (before.uid != session.uid or before.session != session.leader_pid) {
            report.left_alone += 1;
            continue;
        }
        if (before.status == status_zombie) {
            report.gone += 1;
            continue;
        }

        // The token names one PID version. Re-read the PID after obtaining it
        // so a process that exited and was reused is not signaled.
        const token = switch (source.token(pid)) {
            .found => |value| value,
            .gone => {
                report.gone += 1;
                continue;
            },
            .refused => {
                report.refused += 1;
                continue;
            },
        };
        const after = switch (source.lookup(pid)) {
            .found => |info| info,
            .gone => {
                report.gone += 1;
                continue;
            },
            .refused => {
                report.refused += 1;
                continue;
            },
        };
        if (after.uid != before.uid or
            after.session != before.session or
            after.start.sec != before.start.sec or
            after.start.usec != before.start.usec or
            after.status == status_zombie)
        {
            report.refused += 1;
            continue;
        }

        var sent = false;
        var denied = false;
        var vanished = false;
        switch (phase) {
            .hangup => {
                recordSignal(source.signal(token, .HUP), &sent, &denied, &vanished);
                if (after.status == status_stopped)
                    recordSignal(source.signal(token, .CONT), &sent, &denied, &vanished);
            },
            .kill => recordSignal(source.signal(token, .KILL), &sent, &denied, &vanished),
        }
        if (sent) {
            report.signaled += 1;
        } else if (denied) {
            report.refused += 1;
        } else if (vanished) {
            report.gone += 1;
        }
    }
    return report;
}

fn recordSignal(result: SignalResult, sent: *bool, denied: *bool, vanished: *bool) void {
    switch (result) {
        .delivered => sent.* = true,
        .refused => denied.* = true,
        .gone => vanished.* = true,
    }
}

const Darwin = struct {
    fn leaderUuid(_: Darwin, pid: c.pid_t) ?Uuid {
        return readUuid(pid);
    }

    fn list(_: Darwin, buffer: []c.pid_t) ?[]c.pid_t {
        // `kern.maxproc` is 2,000 on a stock Mac. Refuse a larger table
        // rather than silently truncate it and leave jobs behind.
        const needed = proc_listallpids(null, 0);
        if (needed < 0 or @as(usize, @intCast(needed)) > buffer.len) return null;
        const count = proc_listallpids(@ptrCast(buffer.ptr), @intCast(buffer.len * @sizeOf(c.pid_t)));
        if (count < 0 or @as(usize, @intCast(count)) > buffer.len) return null;
        return buffer[0..@intCast(count)];
    }

    fn lookup(_: Darwin, pid: c.pid_t) Lookup {
        return lookupProcess(pid);
    }

    fn token(_: Darwin, pid: c.pid_t) TokenLookup {
        var task: c.mach_port_name_t = c.MACH.PORT.NULL;
        if (task_name_for_pid(c.mach_task_self(), @intCast(pid), &task) != kern_success)
            return .refused;
        defer _ = c.mach_port_deallocate(c.mach_task_self(), task);

        var audit: Token = undefined;
        var count: c.mach_msg_type_number_t = audit_token_count;
        if (c.task_info(task, task_audit_token, @ptrCast(&audit), &count) != kern_success or
            count != audit_token_count) return .refused;
        return .{ .found = audit };
    }

    fn signal(_: Darwin, audit: Token, sig: c.SIG) SignalResult {
        var value = audit;
        if (proc_signal_with_audittoken(&value, @intCast(@backingInt(sig))) == 0)
            return .delivered;
        return if (lastErrno() == .SRCH) .gone else .refused;
    }

    fn currentPid(_: Darwin) c.pid_t {
        return c.getpid();
    }
};

// --------------------------------------------------------- Darwin process data

const proc_pidtbsdinfo = 3;
const status_stopped = 4; // SSTOP
const status_zombie = 5; // SZOMB
const max_processes = 4096;

const kern_success: c.kern_return_t = 0;
const task_audit_token = 15; // TASK_AUDIT_TOKEN
const audit_token_count: c.mach_msg_type_number_t = @sizeOf(Token) / @sizeOf(c.natural_t);

extern "c" fn getsid(pid: c.pid_t) c.pid_t;
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;
extern "c" fn proc_listallpids(buffer: ?*anyopaque, buffersize: c_int) c_int;
extern "c" fn proc_pid_rusage(pid: c_int, flavor: c_int, buffer: *anyopaque) c_int;
extern "c" fn proc_signal_with_audittoken(token: *Token, sig: c_int) c_int;
extern "c" fn task_name_for_pid(
    task: c.mach_port_t,
    pid: c_int,
    name: *c.mach_port_name_t,
) c.kern_return_t;

/// Darwin `struct proc_bsdinfo`. Unused fields keep the SDK ABI slots.
const BsdInfo = extern struct {
    flags: u32,
    status: u32,
    xstatus: u32,
    pid: u32,
    ppid: u32,
    uid: u32,
    gid: u32,
    ruid: u32,
    rgid: u32,
    svuid: u32,
    svgid: u32,
    rfu_1: u32,
    comm: [16]u8,
    name: [32]u8,
    nfiles: u32,
    pgid: u32,
    pjobc: u32,
    tty_dev: u32,
    tty_pgid: u32,
    nice: i32,
    start_sec: u64,
    start_usec: u64,
};

/// Darwin `struct rusage_info_v0`; the smallest flavor with the UUID.
const RusageInfoV0 = extern struct {
    uuid: [16]u8,
    user_time: u64,
    system_time: u64,
    pkg_idle_wkups: u64,
    interrupt_wkups: u64,
    pageins: u64,
    wired_size: u64,
    resident_size: u64,
    phys_footprint: u64,
    proc_start_abstime: u64,
    proc_exit_abstime: u64,
};

fn lastErrno() c.E {
    return c.errno(@as(c_int, -1));
}

fn readUuid(pid: c.pid_t) ?Uuid {
    var info: RusageInfoV0 = undefined;
    if (proc_pid_rusage(pid, 0, @ptrCast(&info)) != 0) return null;
    return info.uuid;
}

fn lookupProcess(pid: c.pid_t) Lookup {
    if (pid <= 0) return .gone;
    var info: BsdInfo = undefined;
    const size = @sizeOf(BsdInfo);
    if (proc_pidinfo(pid, proc_pidtbsdinfo, 0, @ptrCast(&info), size) != size) {
        return if (lastErrno() == .SRCH) .gone else .refused;
    }
    if (info.pid != @as(u32, @intCast(pid))) return .refused;

    const session = getsid(pid);
    if (session < 0) {
        return if (lastErrno() == .SRCH) .gone else .refused;
    }
    return .{ .found = .{
        .pid = pid,
        .uid = info.uid,
        .start = .{ .sec = info.start_sec, .usec = info.start_usec },
        .status = info.status,
        .session = session,
    } };
}
