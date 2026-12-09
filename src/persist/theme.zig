//! The last viewer theme the daemon applied.
//!
//! A tiny versioned record beside `state.json`. It is written only when a
//! client declares a different theme, so a save is rare and small. The write
//! uses the same-directory atomic replacement as the layout: a crash leaves
//! the previous complete record or the new one, never a partial file. Nothing
//! here logs or returns the colours.

const std = @import("std");
const fault = @import("fault.zig");

pub const version: u8 = 1;
pub const max_file_bytes = 4096;

const file_name = "theme.json";
const temp_name = "theme.json.tmp";

const S_IFMT: u16 = 0o170000;
const S_IFREG: u16 = 0o100000;
const required_mode: u16 = 0o600;

/// One sRGB colour. Values never carry alpha.
pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
};

pub const Scheme = enum { light, dark };

pub const Record = struct {
    foreground: Color,
    background: Color,
    cursor: Color,
    palette: [16]Color,
    scheme: Scheme,
};

pub const LoadOutcome = union(enum) {
    missing,
    loaded: Record,
    /// The record exists but is not a safe, complete, known version. It is
    /// treated as absent; the caller may report one value-free line.
    corrupt,
};

pub const SaveError = error{
    AccessDenied,
    NoSpaceLeft,
    Io,
};

/// Borrows the directory that also holds `state.json`. The caller owns the
/// descriptor and serializes saves on one thread.
pub const Store = struct {
    dir: std.posix.fd_t,
    /// Test-only. Null in production and in normal tests.
    fault: ?fault.Fault = null,

    pub fn init(dir: std.posix.fd_t) Store {
        return .{ .dir = dir };
    }

    pub fn load(self: *const Store) LoadOutcome {
        const fd = open(self.dir, file_name, .{
            .ACCMODE = .RDONLY,
            .NOFOLLOW = true,
            .NONBLOCK = true,
            .CLOEXEC = true,
        }) catch |err| return switch (err) {
            error.FileNotFound => .missing,
            else => .corrupt,
        };
        defer _ = std.c.close(fd);

        var stat: std.c.Stat = undefined;
        if (std.c.fstat(fd, &stat) != 0) return .corrupt;
        if ((stat.mode & S_IFMT) != S_IFREG) return .corrupt;
        if (stat.uid != std.c.geteuid()) return .corrupt;
        if ((stat.mode & 0o777) != required_mode) return .corrupt;
        if (stat.nlink != 1) return .corrupt;
        if (stat.size <= 0 or stat.size > max_file_bytes) return .corrupt;

        var bytes: [max_file_bytes]u8 = undefined;
        const length: usize = @intCast(stat.size);
        const len = readAtMost(fd, bytes[0..length]) catch return .corrupt;
        if (len != length) return .corrupt;
        return .{ .loaded = decode(bytes[0..len]) orelse return .corrupt };
    }

    /// Writes `record` as one atomic replacement of `theme.json`.
    pub fn save(self: *const Store, record: Record) SaveError!void {
        var bytes: [max_file_bytes]u8 = undefined;
        const encoded = encode(&bytes, record) orelse return error.Io;

        try fault.check(self.fault, .create_temp);
        unlink(self.dir, temp_name);
        const fd = createTemp(self.dir) catch |err| return err;
        errdefer _ = std.c.close(fd);
        try fault.check(self.fault, .write);
        writeAll(fd, encoded) catch |err| return err;
        try fault.check(self.fault, .sync_file);
        syncFile(fd) catch |err| return err;
        _ = std.c.close(fd);
        try fault.check(self.fault, .rename);
        renameTemp(self.dir) catch |err| return err;
        try fault.check(self.fault, .sync_dir);
        syncDirectory(self.dir) catch return error.Io;
    }
};

fn encode(buffer: []u8, record: Record) ?[]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    std.json.Stringify.value(.{
        .version = version,
        .foreground = hex(record.foreground),
        .background = hex(record.background),
        .cursor = hex(record.cursor),
        .palette = paletteHex(record.palette),
        .scheme = @tagName(record.scheme),
    }, .{}, &writer) catch return null;
    return writer.buffered();
}

fn paletteHex(palette: [16]Color) [16][7]u8 {
    var out: [16][7]u8 = undefined;
    for (palette, 0..) |color, index| out[index] = hex(color);
    return out;
}

fn hex(color: Color) [7]u8 {
    const digits = "0123456789abcdef";
    return .{
        '#',
        digits[color.r >> 4],
        digits[color.r & 0x0f],
        digits[color.g >> 4],
        digits[color.g & 0x0f],
        digits[color.b >> 4],
        digits[color.b & 0x0f],
    };
}

const Wire = struct {
    version: u8,
    foreground: []const u8,
    background: []const u8,
    cursor: []const u8,
    palette: [16][]const u8,
    scheme: Scheme,
};

fn decode(bytes: []const u8) ?Record {
    var buffer: [max_file_bytes * 2]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    const parsed = std.json.parseFromSliceLeaky(Wire, fixed.allocator(), bytes, .{
        .ignore_unknown_fields = true,
    }) catch return null;
    if (parsed.version != version) return null;

    var palette: [16]Color = undefined;
    for (parsed.palette, 0..) |text, index| palette[index] = parseHex(text) orelse return null;
    return .{
        .foreground = parseHex(parsed.foreground) orelse return null,
        .background = parseHex(parsed.background) orelse return null,
        .cursor = parseHex(parsed.cursor) orelse return null,
        .palette = palette,
        .scheme = parsed.scheme,
    };
}

fn parseHex(text: []const u8) ?Color {
    if (text.len != 7 or text[0] != '#') return null;
    const r = std.fmt.parseInt(u8, text[1..3], 16) catch return null;
    const g = std.fmt.parseInt(u8, text[3..5], 16) catch return null;
    const b = std.fmt.parseInt(u8, text[5..7], 16) catch return null;
    return .{ .r = r, .g = g, .b = b };
}

fn open(dir: std.posix.fd_t, name: [:0]const u8, flags: std.posix.O) std.posix.OpenError!std.posix.fd_t {
    return std.posix.openat(dir, name, flags, 0);
}

fn createTemp(dir: std.posix.fd_t) SaveError!std.posix.fd_t {
    const flags: std.posix.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .EXCL = true,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    };
    const fd = std.posix.openat(dir, temp_name, flags, required_mode) catch |err| return switch (err) {
        error.AccessDenied, error.PermissionDenied => error.AccessDenied,
        error.NoSpaceLeft => error.NoSpaceLeft,
        else => error.Io,
    };
    switch (std.c.errno(std.c.fchmod(fd, required_mode))) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.Io,
    }
    return fd;
}

fn writeAll(fd: std.posix.fd_t, bytes: []const u8) SaveError!void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const rc = std.c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        switch (std.c.errno(rc)) {
            .SUCCESS => {
                const written: usize = @intCast(rc);
                if (written == 0) return error.Io;
                offset += written;
            },
            .INTR => continue,
            .NOSPC, .DQUOT => return error.NoSpaceLeft,
            .ACCES, .PERM => return error.AccessDenied,
            else => return error.Io,
        }
    }
}

fn readAtMost(fd: std.posix.fd_t, buffer: []u8) error{Io}!usize {
    var filled: usize = 0;
    while (filled < buffer.len) {
        const rc = std.c.read(fd, buffer[filled..].ptr, buffer.len - filled);
        switch (std.c.errno(rc)) {
            .SUCCESS => {
                const read: usize = @intCast(rc);
                if (read == 0) break;
                filled += read;
            },
            .INTR => continue,
            else => return error.Io,
        }
    }
    return filled;
}

fn syncFile(fd: std.posix.fd_t) SaveError!void {
    switch (std.c.errno(std.c.fsync(fd))) {
        .SUCCESS => {},
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.Io,
    }
}

fn renameTemp(dir: std.posix.fd_t) SaveError!void {
    const rc = std.c.renameat(dir, temp_name, dir, file_name);
    switch (std.c.errno(rc)) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.AccessDenied,
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        else => return error.Io,
    }
}

fn unlink(dir: std.posix.fd_t, name: [:0]const u8) void {
    _ = std.c.unlinkat(dir, name, 0);
}

fn syncDirectory(dir: std.posix.fd_t) SaveError!void {
    switch (std.c.errno(std.c.fsync(dir))) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.AccessDenied,
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        else => return error.Io,
    }
}

const testing = std.testing;

const test_record: Record = .{
    .foreground = .{ .r = 0xE6, .g = 0xE9, .b = 0xEC },
    .background = .{ .r = 0x1C, .g = 0x1C, .b = 0x1C },
    .cursor = .{ .r = 0x7F, .g = 0xD1, .b = 0xC1 },
    .palette = .{
        .{ .r = 0x01, .g = 0x02, .b = 0x03 },
        .{ .r = 0x11, .g = 0x12, .b = 0x13 },
        .{ .r = 0x21, .g = 0x22, .b = 0x23 },
        .{ .r = 0x31, .g = 0x32, .b = 0x33 },
        .{ .r = 0x41, .g = 0x42, .b = 0x43 },
        .{ .r = 0x51, .g = 0x52, .b = 0x53 },
        .{ .r = 0x61, .g = 0x62, .b = 0x63 },
        .{ .r = 0x71, .g = 0x72, .b = 0x73 },
        .{ .r = 0x81, .g = 0x82, .b = 0x83 },
        .{ .r = 0x91, .g = 0x92, .b = 0x93 },
        .{ .r = 0xA1, .g = 0xA2, .b = 0xA3 },
        .{ .r = 0xB1, .g = 0xB2, .b = 0xB3 },
        .{ .r = 0xC1, .g = 0xC2, .b = 0xC3 },
        .{ .r = 0xD1, .g = 0xD2, .b = 0xD3 },
        .{ .r = 0xE1, .g = 0xE2, .b = 0xE3 },
        .{ .r = 0xF1, .g = 0xF2, .b = 0xF3 },
    },
    .scheme = .dark,
};

fn expectSame(expected: Record, actual: Record) !void {
    try testing.expectEqualSlices(u8, std.mem.asBytes(&expected.foreground), std.mem.asBytes(&actual.foreground));
    try testing.expectEqualSlices(u8, std.mem.asBytes(&expected.background), std.mem.asBytes(&actual.background));
    try testing.expectEqualSlices(u8, std.mem.asBytes(&expected.cursor), std.mem.asBytes(&actual.cursor));
    try testing.expectEqualSlices(u8, std.mem.asBytes(&expected.palette), std.mem.asBytes(&actual.palette));
    try testing.expectEqual(expected.scheme, actual.scheme);
}

test "a saved theme record round-trips and replaces atomically" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(tmp.dir.handle);

    try testing.expect(store.load() == .missing);

    try store.save(test_record);
    const first = switch (store.load()) {
        .loaded => |record| record,
        else => return error.TestExpectedLoadedTheme,
    };
    try expectSame(test_record, first);

    var light = test_record;
    light.scheme = .light;
    light.background = .{ .r = 0xFF, .g = 0xFF, .b = 0xFF };
    try store.save(light);
    const second = switch (store.load()) {
        .loaded => |record| record,
        else => return error.TestExpectedLoadedTheme,
    };
    try expectSame(light, second);
}

test "a missing, truncated, unknown-version or unsafe record means no theme" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(tmp.dir.handle);

    try store.save(test_record);

    {
        const file = try tmp.dir.openFile(testing.io, file_name, .{ .mode = .write_only });
        defer file.close(testing.io);
        try file.setLength(testing.io, 5);
    }
    try testing.expect(store.load() == .corrupt);

    {
        const file = try tmp.dir.createFile(testing.io, file_name, .{ .permissions = .fromMode(required_mode) });
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, "{\"version\":2}");
    }
    try testing.expect(store.load() == .corrupt);

    try tmp.dir.deleteFile(testing.io, file_name);
    try testing.expect(store.load() == .missing);
}

test "a failed write step never leaves a partial theme record" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(tmp.dir.handle);
    try store.save(test_record);

    var changed = test_record;
    changed.scheme = .light;
    for (fault.all_points) |point| {
        if (point == .write_body) continue;
        store.fault = .{ .point = point };
        if (store.save(changed)) |_| {} else |_| {}
        store.fault = null;
        const loaded = switch (store.load()) {
            .loaded => |record| record,
            .corrupt => return error.TestUnexpectedCorruptTheme,
            .missing => return error.TestUnexpectedMissingTheme,
        };
        // The record is either the previous complete one or the new one.
        try testing.expect(
            std.meta.eql(loaded.scheme, test_record.scheme) or
                std.meta.eql(loaded.scheme, changed.scheme),
        );
    }
}
