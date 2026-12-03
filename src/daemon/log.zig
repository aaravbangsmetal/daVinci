//! Bounded structured logs for the daemon.
//!
//! A record carries a level, a static event name, the process identity and
//! integer or boolean fields only. There is deliberately no API for a string
//! value, so a caller cannot put terminal output, input, environment values
//! or tokens into a log line. Event names and field names are restricted to a
//! small ASCII alphabet instead of being escaped.
//!
//! The writer is best-effort. A full disk or a rotation failure drops records
//! and counts the drop; logging never aborts a daemon turn. Rotation keeps a
//! fixed number of same-directory backups so the total on-disk size stays
//! bounded.

const std = @import("std");
const c = std.c;

const log_name = "davincid.log";
const max_line_bytes = 1024;
const minimum_max_bytes = 4 * 1024;

pub const Level = enum {
    debug,
    info,
    warn,
    err,

    fn wire(self: Level) []const u8 {
        return switch (self) {
            .debug => "debug",
            .info => "info",
            .warn => "warn",
            .err => "error",
        };
    }
};

pub const Value = union(enum) {
    number: i64,
    count: u64,
    boolean: bool,
};

pub const Field = struct {
    name: []const u8,
    value: Value,
};

pub const Options = struct {
    max_bytes: u64 = 512 * 1024,
    backups: u8 = 4,
};

pub const OpenError = error{
    InvalidDirectory,
    AccessDenied,
    NoSpaceLeft,
    UnsafeLog,
    Io,
};

pub const Logger = struct {
    dir: c.fd_t,
    fd: c.fd_t = -1,
    size: u64 = 0,
    max_bytes: u64 = 512 * 1024,
    backups: u8 = 4,
    dropped: u64 = 0,

    /// Opens or creates `davincid.log` in `dir`. The directory is borrowed and
    /// must outlive the logger. A caller that cannot log should use
    /// `disabled()` rather than fail daemon startup on a disk or permission
    /// problem.
    pub fn init(dir: c.fd_t, options: Options) OpenError!Logger {
        if (dir < 0) return error.InvalidDirectory;
        const fd = std.posix.openat(dir, log_name, .{
            .ACCMODE = .WRONLY,
            .APPEND = true,
            .CREAT = true,
            .CLOEXEC = true,
            .NOFOLLOW = true,
        }, 0o600) catch |err| switch (err) {
            error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
            error.NoSpaceLeft => return error.NoSpaceLeft,
            else => return error.Io,
        };
        errdefer _ = c.close(fd);

        var stat: c.Stat = undefined;
        if (c.fstat(fd, &stat) != 0) return error.Io;
        if (!c.S.ISREG(stat.mode)) return error.UnsafeLog;
        if (stat.uid != c.geteuid()) return error.UnsafeLog;
        if (stat.mode & 0o7777 != 0o600) return error.UnsafeLog;
        if (stat.nlink != 1) return error.UnsafeLog;

        return .{
            .dir = dir,
            .fd = fd,
            .size = if (stat.size > 0) @intCast(stat.size) else 0,
            .max_bytes = @max(options.max_bytes, minimum_max_bytes),
            .backups = options.backups,
        };
    }

    pub fn disabled() Logger {
        return .{ .dir = -1 };
    }

    pub fn deinit(self: *Logger) void {
        if (self.fd >= 0) _ = c.close(self.fd);
        self.* = undefined;
    }

    pub fn healthy(self: *const Logger) bool {
        return self.fd >= 0;
    }

    /// Persist records written so far. Used once on a clean stop; ordinary
    /// records are left to the kernel so logging stays cheap.
    pub fn flush(self: *Logger) void {
        if (self.fd >= 0) _ = c.fsync(self.fd);
    }

    pub fn event(self: *Logger, level: Level, name: []const u8, fields: []const Field) void {
        if (self.fd < 0) return;

        var buffer: [max_line_bytes]u8 = undefined;
        var len: usize = 0;
        const event_name = if (validName(name)) name else "invalid";
        if (!append(&buffer, &len, "{{\"ts\":{d},\"mono\":{d},\"level\":\"{s}\",\"event\":\"{s}\",\"pid\":{d}", .{
            wallMs(),
            monotonicMs(),
            level.wire(),
            event_name,
            c.getpid(),
        })) {
            self.dropped += 1;
            return;
        }
        for (fields) |field| {
            if (!validName(field.name)) continue;
            const written = switch (field.value) {
                .number => |value| append(&buffer, &len, ",\"{s}\":{d}", .{ field.name, value }),
                .count => |value| append(&buffer, &len, ",\"{s}\":{d}", .{ field.name, value }),
                .boolean => |value| append(&buffer, &len, ",\"{s}\":{s}", .{ field.name, if (value) "true" else "false" }),
            };
            if (!written) {
                self.dropped += 1;
                return;
            }
        }
        if (!append(&buffer, &len, "}}\n", .{})) {
            self.dropped += 1;
            return;
        }

        if (len > self.max_bytes) {
            self.dropped += 1;
            return;
        }
        if (self.size != 0 and self.size + len > self.max_bytes) self.rotate();
        if (self.fd < 0) return;

        var offset: usize = 0;
        while (offset < len) {
            const result = c.write(self.fd, buffer[offset..].ptr, len - offset);
            switch (c.errno(result)) {
                .SUCCESS => {
                    const count: usize = @intCast(result);
                    if (count == 0) break;
                    offset += count;
                    self.size += count;
                },
                .INTR => continue,
                else => {
                    self.dropped += 1;
                    return;
                },
            }
        }
    }

    fn rotate(self: *Logger) void {
        _ = c.close(self.fd);
        self.fd = -1;

        var buffer: [64]u8 = undefined;
        if (self.backups == 0) {
            const current = std.mem.printSentinel(&buffer, "{s}", .{log_name}, 0) catch return;
            _ = c.unlinkat(self.dir, current, 0);
        } else {
            const oldest = std.mem.printSentinel(&buffer, log_name ++ ".{d}", .{self.backups}, 0) catch return;
            _ = c.unlinkat(self.dir, oldest, 0);
            var index: u8 = self.backups;
            while (index > 1) : (index -= 1) {
                var from_buffer: [64]u8 = undefined;
                var to_buffer: [64]u8 = undefined;
                const from = std.mem.printSentinel(&from_buffer, log_name ++ ".{d}", .{index - 1}, 0) catch return;
                const to = std.mem.printSentinel(&to_buffer, log_name ++ ".{d}", .{index}, 0) catch return;
                _ = c.renameat(self.dir, from, self.dir, to);
            }
            const current = std.mem.printSentinel(&buffer, log_name ++ ".1", .{}, 0) catch return;
            _ = c.renameat(self.dir, log_name, self.dir, current);
        }

        const fd = std.posix.openat(self.dir, log_name, .{
            .ACCMODE = .WRONLY,
            .APPEND = true,
            .CREAT = true,
            .CLOEXEC = true,
            .NOFOLLOW = true,
        }, 0o600) catch return;
        self.fd = fd;
        self.size = 0;
    }
};

fn append(buffer: []u8, len: *usize, comptime format: []const u8, args: anytype) bool {
    const piece = std.fmt.bufPrint(buffer[len.*..], format, args) catch return false;
    len.* += piece.len;
    return true;
}

fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    for (name) |byte| {
        switch (byte) {
            'a'...'z', '0'...'9', '.', '_', '-' => {},
            else => return false,
        }
    }
    return true;
}

fn readClock(kind: c.clockid_t) u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(kind, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn wallMs() u64 {
    return readClock(.REALTIME);
}

fn monotonicMs() u64 {
    return readClock(.MONOTONIC);
}

const testing = std.testing;

fn parseLine(allocator: std.mem.Allocator, line: []const u8) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, allocator, line, .{});
}

test "records are JSON lines with no string values" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var logger = try Logger.init(tmp.dir.handle, .{});
    defer logger.deinit();

    logger.event(.info, "daemon.start", &.{
        .{ .name = "clients", .value = .{ .count = 0 } },
        .{ .name = "recovered", .value = .{ .boolean = false } },
        .{ .name = "revision", .value = .{ .number = -1 } },
    });

    const bytes = try tmp.dir.readFileAlloc(testing.io, log_name, testing.allocator, .limited(4096));
    defer testing.allocator.free(bytes);
    try testing.expect(bytes.len != 0);
    try testing.expectEqual(@as(u8, '\n'), bytes[bytes.len - 1]);

    const parsed = try parseLine(testing.allocator, bytes[0 .. bytes.len - 1]);
    defer parsed.deinit();
    const object = parsed.value.object;
    try testing.expectEqualStrings("info", object.get("level").?.string);
    try testing.expectEqualStrings("daemon.start", object.get("event").?.string);
    try testing.expectEqual(@as(i64, 0), object.get("clients").?.integer);
    try testing.expectEqual(false, object.get("recovered").?.bool);
    try testing.expectEqual(@as(i64, -1), object.get("revision").?.integer);
}

test "unsafe event and field names are not copied into the line" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var logger = try Logger.init(tmp.dir.handle, .{});
    defer logger.deinit();

    logger.event(.warn, "bad\"\nname", &.{
        .{ .name = "secret/value", .value = .{ .count = 1 } },
        .{ .name = "count", .value = .{ .count = 2 } },
    });

    const bytes = try tmp.dir.readFileAlloc(testing.io, log_name, testing.allocator, .limited(4096));
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.indexOf(u8, bytes, "bad") == null);
    try testing.expect(std.mem.indexOf(u8, bytes, "secret") == null);
    try testing.expect(std.mem.indexOf(u8, bytes, "invalid") != null);
    const parsed = try parseLine(testing.allocator, bytes[0 .. bytes.len - 1]);
    defer parsed.deinit();
    try testing.expectEqual(@as(i64, 2), parsed.value.object.get("count").?.integer);
}

test "rotation keeps a fixed number of same-directory backups" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var logger = try Logger.init(tmp.dir.handle, .{ .max_bytes = 4096, .backups = 2 });
    defer logger.deinit();

    for (0..2000) |index| {
        logger.event(.info, "tick", &.{.{ .name = "n", .value = .{ .count = index } }});
    }

    const current = try tmp.dir.statFile(testing.io, log_name, .{});
    try testing.expect(current.size <= 4096);
    try testing.expectEqual(@as(std.c.mode_t, 0o600), current.permissions.toMode() & 0o777);
    _ = try tmp.dir.statFile(testing.io, log_name ++ ".1", .{});
    _ = try tmp.dir.statFile(testing.io, log_name ++ ".2", .{});
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, log_name ++ ".3", .{}));
}
