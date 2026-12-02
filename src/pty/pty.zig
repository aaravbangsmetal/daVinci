//! A pseudoterminal pair: the daemon keeps the master, a child opens the slave.

const std = @import("std");
const c = std.c;
const sys = @import("sys.zig");
const io = @import("io.zig");
const input_queue = @import("input-queue.zig");

/// Terminal size in cells, plus optional pixel dimensions.
///
/// The pty module only rejects zero rows or columns. Product limits
/// (docs/phases.md, "Fixed limits") are enforced by the caller.
pub const Size = struct {
    cols: u16,
    rows: u16,
    x_pixels: u16 = 0,
    y_pixels: u16 = 0,

    pub fn isValid(size: Size) bool {
        return size.cols != 0 and size.rows != 0;
    }

    fn toWinsize(size: Size) c.winsize {
        return .{ .row = size.rows, .col = size.cols, .xpixel = size.x_pixels, .ypixel = size.y_pixels };
    }
};

/// The setup step that failed. Each has a matching error of the same name.
pub const Step = enum {
    openpt,
    cloexec,
    grantpt,
    unlockpt,
    ptsname,
    winsize,
    nonblock,
    launcher_path,
    launch_channel,
    open_slave,
    spawn_init,
    file_actions,
    spawn,
    controlling_tty,
    exec,
};

/// Filled in on failure when the caller passes one, so the errno behind a
/// step-named error is not lost. Holds no terminal content.
pub const Diagnostic = struct {
    step: Step,
    errno: c.E,
};

pub const OpenError = error{
    InvalidSize,
    Openpt,
    Cloexec,
    Grantpt,
    Unlockpt,
    Ptsname,
    OpenSlave,
    Winsize,
    Nonblock,
};

/// Stores the failing step and errno when the caller asked for them.
pub fn record(diag: ?*Diagnostic, step: Step, errno: c.E) void {
    if (diag) |d| d.* = .{ .step = step, .errno = errno };
}

/// errno after a libc call reported failure.
pub fn lastErrno() c.E {
    return c.errno(@as(c_int, -1));
}

/// Owns the master descriptor and pending input. Use from the daemon's
/// state-owning thread. Unregister the master before closing it.
pub const Pty = struct {
    pub const ReadResult = io.ReadResult;
    pub const WriteResult = input_queue.WriteResult;
    pub const InputLimits = input_queue.Limits;
    pub const InputKind = input_queue.Kind;
    pub const EnqueueError = input_queue.EnqueueError;
    pub const ResizeError = error{ InvalidSize, Winsize };

    /// Nonblocking and close-on-exec.
    master: c.fd_t,
    size: Size,
    slave_path_buf: [sys.pty_name_max]u8,
    slave_path_len: usize,
    input: input_queue.Queue = .{},

    /// Opens a master, unlocks its slave and applies `size`.
    pub fn open(size: Size, diag: ?*Diagnostic) OpenError!Pty {
        const opened = try openWithSlave(size, diag);
        _ = c.close(opened.slave);
        return opened.pty;
    }

    const Opened = struct {
        pty: Pty,
        slave: c.fd_t,
    };

    /// Transfers ownership of both descriptors to the caller. Spawn holds
    /// the slave until the child has opened its own descriptor.
    pub fn openWithSlave(size: Size, diag: ?*Diagnostic) OpenError!Opened {
        if (!size.isValid()) return error.InvalidSize;

        // posix_openpt(3) accepts only O_RDWR and O_NOCTTY, so close-on-exec
        // is a separate step. The daemon never forks, and every spawn it makes
        // uses POSIX_SPAWN_CLOEXEC_DEFAULT, so the gap cannot leak the master.
        const flags: c.O = .{ .ACCMODE = .RDWR, .NOCTTY = true };
        const master = sys.posix_openpt(@bitCast(flags));
        if (master < 0) {
            record(diag, .openpt, lastErrno());
            return error.Openpt;
        }
        errdefer _ = c.close(master);

        if (c.fcntl(master, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) == -1) {
            record(diag, .cloexec, lastErrno());
            return error.Cloexec;
        }
        if (sys.grantpt(master) != 0) {
            record(diag, .grantpt, lastErrno());
            return error.Grantpt;
        }
        if (sys.unlockpt(master) != 0) {
            record(diag, .unlockpt, lastErrno());
            return error.Unlockpt;
        }

        // ptsname(3) returns a static buffer shared by every thread. macOS
        // offers ptsname_r(3) (10.13.4+) and the TIOCPTYGNAME ioctl it wraps;
        // we use ptsname_r because it is the documented, reentrant libc API
        // and our minimum is macOS 14.
        var pty: Pty = .{
            .master = master,
            .size = size,
            .slave_path_buf = @splat(0),
            .slave_path_len = 0,
        };
        if (sys.ptsname_r(master, &pty.slave_path_buf, pty.slave_path_buf.len) != 0) {
            record(diag, .ptsname, lastErrno());
            return error.Ptsname;
        }
        pty.slave_path_len = std.mem.indexOfScalar(u8, &pty.slave_path_buf, 0) orelse {
            record(diag, .ptsname, .NAMETOOLONG);
            return error.Ptsname;
        };

        // On macOS the master rejects TIOCSWINSZ before the first slave
        // open. O_NOCTTY keeps the daemon from acquiring the slave as its
        // controlling terminal. Set the size before a child can observe it.
        const slave_flags: c.O = .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true };
        const slave = c.open(pty.slavePath(), slave_flags);
        if (slave < 0) {
            record(diag, .open_slave, lastErrno());
            return error.OpenSlave;
        }
        errdefer _ = c.close(slave);

        try pty.resize(size, diag);

        const status_flags = c.fcntl(master, c.F.GETFL);
        const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
        if (status_flags == -1 or c.fcntl(master, c.F.SETFL, status_flags | nonblock) == -1) {
            record(diag, .nonblock, lastErrno());
            return error.Nonblock;
        }

        return .{ .pty = pty, .slave = slave };
    }

    /// Path of the slave device, such as `/dev/ttys004`.
    pub fn slavePath(pty: *const Pty) [:0]const u8 {
        return pty.slave_path_buf[0..pty.slave_path_len :0];
    }

    /// Coalesces output into buffer[0..result.count]. Consume those bytes
    /// before handling the stop reason. The buffer length is the turn budget.
    pub fn drainRead(pty: *const Pty, buffer: []u8) ReadResult {
        return io.drainRead(pty.master, buffer);
    }

    /// Enable input once per PTY. The allocator must outlive the PTY.
    pub fn configureInput(pty: *Pty, allocator: std.mem.Allocator, limits: InputLimits) error{InputAlreadyConfigured}!void {
        return pty.input.configure(allocator, limits);
    }

    /// Copy one whole entry into the FIFO. The caller retains bytes on error.
    /// A partially written entry retains its original reservation until done.
    pub fn enqueueInput(pty: *Pty, kind: InputKind, bytes: []const u8) EnqueueError!void {
        return pty.input.enqueue(kind, bytes);
    }

    /// Drop all still-queued bytes tagged with id. Bytes accepted by the
    /// kernel remain in flight. Returns the number of bytes removed.
    pub fn cancelPaste(pty: *Pty, id: u64) usize {
        return pty.input.cancelPaste(id);
    }

    /// The loop checks this after enqueue, cancellation and flush. A terminal
    /// write stop (EOF or failure) takes precedence over pending bytes.
    pub fn wantsWrite(pty: *const Pty) bool {
        return pty.input.wantsWrite();
    }

    /// Write up to budget bytes, keeping partial offsets on every stop.
    /// On EOF or failure, the daemon can report incomplete input and close.
    pub fn flushWrite(pty: *Pty, budget: usize) WriteResult {
        return pty.input.flushWrite(pty.master, budget);
    }

    /// Apply the kernel size in the same loop turn as the terminal resize.
    /// The kernel signals the foreground process group when the size changes.
    pub fn resize(pty: *Pty, size: Size, diag: ?*Diagnostic) ResizeError!void {
        if (!size.isValid()) return error.InvalidSize;

        var ws = size.toWinsize();
        while (sys.ioctl(pty.master, sys.TIOCSWINSZ, &ws) == -1) {
            const errno = lastErrno();
            if (errno == .INTR) continue;
            record(diag, .winsize, errno);
            return error.Winsize;
        }
        pty.size = size;
    }

    /// Closes the master and frees input. A child with the slave sees a hangup.
    pub fn close(pty: *Pty) void {
        // close(2) on macOS releases the descriptor even when it reports
        // EINTR, so a retry could close an unrelated, reused descriptor.
        if (pty.master >= 0) {
            _ = c.close(pty.master);
            pty.master = -1;
        }
        pty.input.deinit();
    }
};

test {
    _ = @import("io-test.zig");
}
