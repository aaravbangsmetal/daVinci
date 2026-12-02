//! libc declarations that Zig's std does not provide for macOS.
//!
//! Signatures follow the macOS SDK headers (`_stdlib.h`, `spawn.h`,
//! `sys/ttycom.h`). Everything else comes from `std.c`.

const std = @import("std");
const c = std.c;

pub extern "c" fn posix_openpt(oflag: c_int) c_int;
pub extern "c" fn grantpt(fd: c.fd_t) c_int;
pub extern "c" fn unlockpt(fd: c.fd_t) c_int;
/// Available since macOS 10.13.4. Returns 0, or -1 with errno set.
pub extern "c" fn ptsname_r(fd: c.fd_t, buffer: [*]u8, buflen: usize) c_int;

// Use the Darwin SDK's unsigned long request type for ioctl command bits.
pub extern "c" fn ioctl(fd: c.fd_t, request: c_ulong, ...) c_int;

pub extern "c" fn posix_spawnattr_setsigmask(
    attr: *c.posix_spawnattr_t,
    mask: *const c.sigset_t,
) c_int;
pub extern "c" fn posix_spawnattr_setsigdefault(
    attr: *c.posix_spawnattr_t,
    set: *const c.sigset_t,
) c_int;

/// `_IOW('t', 103, struct winsize)` from `sys/ttycom.h`.
pub const TIOCSWINSZ: c_ulong = ioc(0x80000000, 't', 103, @sizeOf(c.winsize));
/// `_IO('t', 97)` from `sys/ttycom.h`.
pub const TIOCSCTTY: c_ulong = ioc(0x20000000, 't', 97, 0);

/// The kernel's `TIOCPTYGNAME` buffer size, which bounds every slave name.
pub const pty_name_max = 128;

fn ioc(inout: u32, group: u8, num: u8, len: u32) u32 {
    const parm_mask: u32 = 0x1fff;
    return inout | ((len & parm_mask) << 16) | (@as(u32, group) << 8) | num;
}

test "TIOCSWINSZ matches the SDK value" {
    try std.testing.expectEqual(@as(c_ulong, 0x80087467), TIOCSWINSZ);
}
