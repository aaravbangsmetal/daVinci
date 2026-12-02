//! Wait operations for a direct child with one owning reaper.

const std = @import("std");
const c = std.c;

pub const ExitStatus = union(enum) {
    exited: u8,
    signaled: c.SIG,
};

/// Only the owner may wait on this PID. Call after draining the master.
pub fn reap(pid: c.pid_t) error{NoChild}!?ExitStatus {
    std.debug.assert(pid > 0);
    while (true) {
        var raw: c_int = undefined;
        const result = c.waitpid(pid, &raw, c.W.NOHANG);
        if (result == 0) return null;
        if (result < 0) {
            if (c.errno(result) == .INTR) continue;
            // With a positive PID and WNOHANG, the remaining failure is ECHILD.
            return error.NoChild;
        }
        const status: u32 = @bitCast(raw);
        if (c.W.IFEXITED(status)) return .{ .exited = c.W.EXITSTATUS(status) };
        if (c.W.IFSIGNALED(status)) return .{ .signaled = c.W.TERMSIG(status) };
        // A traced child can report a stop even without WUNTRACED.
        return null;
    }
}

/// Last-resort cleanup for an aborted launch or loop teardown after closing
/// the master. The ownership check precedes the signal, and a live or unreaped
/// direct child reserves its PID. This synchronous path is never used in a turn.
pub fn abort(pid: c.pid_t) void {
    if ((reap(pid) catch return) != null) return;
    _ = c.kill(pid, .KILL);
    while (true) {
        const rc = c.waitpid(pid, null, 0);
        if (rc >= 0) return;
        if (c.errno(rc) != .INTR) return;
    }
}
