//! Descriptor limit. launchd starts agents with a soft RLIMIT_NOFILE of 256,
//! which allowed only 253 PTYs in our probe (docs/evidence.md).

const std = @import("std");
const c = std.c;

pub const FdLimit = struct {
    /// Soft limit before the call.
    before: c.rlim_t,
    /// Soft limit after the call. Never lower than `before`.
    after: c.rlim_t,
};

pub const RaiseError = error{ GetLimit, SetLimit };

/// Raises the soft RLIMIT_NOFILE as far as macOS allows. The daemon calls
/// this once at start, before opening PTYs. Never lowers the limit.
///
/// macOS rejects a soft limit above kern.maxfilesperproc with EINVAL even
/// when the hard limit is RLIM_INFINITY, so the target is the smaller of the
/// two. OPEN_MAX is the documented fallback if the sysctl is unavailable.
pub fn raiseFdLimit() RaiseError!FdLimit {
    var lim: c.rlimit = undefined;
    if (c.getrlimit(.NOFILE, &lim) != 0) return error.GetLimit;
    const before = lim.cur;

    const target = @min(lim.max, perProcessMax());
    if (before >= target) return .{ .before = before, .after = before };

    lim.cur = target;
    if (c.setrlimit(.NOFILE, &lim) != 0) {
        const fallback = @min(lim.max, c.OPEN_MAX);
        if (fallback <= before) return error.SetLimit;
        lim.cur = fallback;
        if (c.setrlimit(.NOFILE, &lim) != 0) return error.SetLimit;
    }
    return .{ .before = before, .after = lim.cur };
}

fn perProcessMax() c.rlim_t {
    var value: c_int = 0;
    var len: usize = @sizeOf(c_int);
    if (c.sysctlbyname("kern.maxfilesperproc", &value, &len, null, 0) != 0 or value <= 0)
        return c.OPEN_MAX;
    return @intCast(value);
}
