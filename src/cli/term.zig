//! Outer-terminal ownership for `davinci attach`.
//!
//! Attach borrows the user's terminal: raw input, the alternate screen and a
//! hidden/positioned cursor. Every exit path must hand that terminal back, so
//! the guard is scoped to one `run` call and `leave` is idempotent.

const std = @import("std");

/// macOS `termios` control-character indexes (sys/termios.h).
const vmin = 16;
const vtime = 17;

pub const Size = struct {
    cols: u16,
    rows: u16,
};

pub const Error = error{
    NotTerminal,
    Write,
} || std.posix.TermiosGetError || std.posix.TermiosSetError;

pub const Terminal = struct {
    input_fd: std.posix.fd_t,
    output_fd: std.posix.fd_t,
    original: ?std.posix.termios = null,
    active: bool = false,

    /// Capture the current settings without changing the terminal. Tests pass
    /// pipes and get a working, non-tty terminal that only tracks output.
    pub fn init(input_fd: std.posix.fd_t, output_fd: std.posix.fd_t) Terminal {
        const original = std.posix.tcgetattr(input_fd) catch null;
        return .{
            .input_fd = input_fd,
            .output_fd = output_fd,
            .original = original,
        };
    }

    /// Switch to raw mode and the alternate screen. Fails before changing
    /// anything when the input is not a terminal.
    pub fn enter(self: *Terminal) Error!void {
        const original = self.original orelse return error.NotTerminal;
        const raw = rawMode(original);
        try std.posix.tcsetattr(self.input_fd, .NOW, raw);
        self.active = true;
        errdefer self.leave();
        try writeAll(self.output_fd, "\x1b[?1049h\x1b[H\x1b[2J\x1b[0m");
    }

    /// Restore the outer terminal. Safe to call more than once.
    pub fn leave(self: *Terminal) void {
        if (!self.active) return;
        self.active = false;
        writeAll(self.output_fd, "\x1b[0m\x1b[?25h\x1b[0 q\x1b[?1049l") catch {};
        if (self.original) |original| {
            std.posix.tcsetattr(self.input_fd, .NOW, original) catch {};
        }
    }

    pub fn size(self: *const Terminal) Size {
        var winsize: std.c.winsize = std.mem.zeroes(std.c.winsize);
        const result = std.c.ioctl(self.output_fd, @intCast(std.c.T.IOCGWINSZ), &winsize);
        if (result != 0 or winsize.col == 0 or winsize.row == 0) {
            return .{ .cols = 80, .rows = 24 };
        }
        return .{
            .cols = @intCast(winsize.col),
            .rows = @intCast(winsize.row),
        };
    }
};

/// Transform normal terminal settings into raw, no-signal, no-echo, 8-bit
/// mode. Pure so the bit changes can be asserted without a tty.
pub fn rawMode(original: std.posix.termios) std.posix.termios {
    var raw = original;
    raw.iflag.IGNBRK = false;
    raw.iflag.BRKINT = false;
    raw.iflag.PARMRK = false;
    raw.iflag.ISTRIP = false;
    raw.iflag.INLCR = false;
    raw.iflag.IGNCR = false;
    raw.iflag.ICRNL = false;
    raw.iflag.IXON = false;
    raw.oflag.OPOST = false;
    raw.lflag.ECHO = false;
    raw.lflag.ECHONL = false;
    raw.lflag.ICANON = false;
    raw.lflag.ISIG = false;
    raw.lflag.IEXTEN = false;
    raw.cflag.CREAD = true;
    raw.cflag.CSIZE = .CS8;
    raw.cc[vmin] = 1;
    raw.cc[vtime] = 0;
    return raw;
}

pub fn writeAll(fd: std.posix.fd_t, bytes: []const u8) Error!void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const written = std.c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (written < 0) return error.Write;
        if (written == 0) return error.Write;
        offset += @intCast(written);
    }
}

const testing = std.testing;

test "raw mode disables echo, canonical input and signals" {
    var original = std.mem.zeroes(std.posix.termios);
    original.iflag.ICRNL = true;
    original.iflag.IXON = true;
    original.iflag.BRKINT = true;
    original.oflag.OPOST = true;
    original.cflag.CREAD = true;
    original.cflag.CSIZE = .CS7;
    original.lflag.ECHO = true;
    original.lflag.ECHONL = true;
    original.lflag.ICANON = true;
    original.lflag.ISIG = true;
    original.lflag.IEXTEN = true;
    const raw = rawMode(original);
    try testing.expect(!raw.iflag.ICRNL);
    try testing.expect(!raw.iflag.IXON);
    try testing.expect(!raw.oflag.OPOST);
    try testing.expect(!raw.lflag.ECHO);
    try testing.expect(!raw.lflag.ICANON);
    try testing.expect(!raw.lflag.ISIG);
    try testing.expect(!raw.lflag.IEXTEN);
    try testing.expectEqual(std.c.CSIZE.CS8, raw.cflag.CSIZE);
    try testing.expectEqual(@as(u8, 1), raw.cc[vmin]);
    try testing.expectEqual(@as(u8, 0), raw.cc[vtime]);
    try testing.expect(original.lflag.ECHO);
}

test "leaving writes the restore sequence and is idempotent" {
    var fds: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&fds));
    defer {
        _ = std.c.close(fds[0]);
        _ = std.c.close(fds[1]);
    }

    var term = Terminal.init(fds[0], fds[1]);
    term.active = true;
    term.leave();
    term.leave();

    var buffer: [128]u8 = undefined;
    const count = std.posix.read(fds[0], &buffer) catch 0;
    try testing.expectEqualStrings("\x1b[0m\x1b[?25h\x1b[0 q\x1b[?1049l", buffer[0..count]);
}

test "entering without a terminal fails without writing" {
    var fds: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&fds));
    defer {
        _ = std.c.close(fds[0]);
        _ = std.c.close(fds[1]);
    }
    var term = Terminal.init(fds[0], fds[1]);
    try testing.expectError(error.NotTerminal, term.enter());
    try testing.expect(!term.active);
}
