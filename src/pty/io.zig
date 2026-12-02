//! Nonblocking I/O on the daemon-owned PTY master.

const std = @import("std");
const c = std.c;

pub const ReadResult = struct {
    count: usize,
    stop: union(enum) {
        would_block,
        budget,
        eof,
        failed: c.E,
    },
};

pub fn drainRead(master: c.fd_t, buffer: []u8) ReadResult {
    var count: usize = 0;
    while (count < buffer.len) {
        const n = c.read(master, buffer[count..].ptr, buffer.len - count);
        if (n == 0) return .{ .count = count, .stop = .eof };
        if (n < 0) switch (c.errno(n)) {
            .INTR => continue,
            .AGAIN => return .{ .count = count, .stop = .would_block },
            // Darwin can report EIO after the last slave closes.
            .IO => return .{ .count = count, .stop = .eof },
            else => |errno| return .{ .count = count, .stop = .{ .failed = errno } },
        };
        count += @intCast(n);
    }
    return .{ .count = count, .stop = .budget };
}
