//! Live daemon handoff journal.
//!
//! An in-place `exec` keeps the daemon PID, its direct children and its PTY
//! masters, so the process image can be replaced without ending a session.
//! Memory does not survive: the new image learns which descriptors it owns
//! and what sequence each pane reached through this bounded journal.
//!
//! The journal is written to a temporary file, synced, read back and decoded
//! before it is renamed into place. The new image decodes it again. A missing,
//! truncated, oversized, corrupt or unknown-version journal is never adopted;
//! the caller continues without the inherited panes instead of guessing.
//!
//! This is not the saved-layout format. It exists only beside the live socket
//! for the duration of one `exec`, carries no terminal contents in logs, and
//! is removed after adoption.

const std = @import("std");
const c = std.c;
const Allocator = std.mem.Allocator;

pub const magic = "DVHAND01";
pub const version: u16 = 1;
pub const max_file_bytes: usize = 64 * 1024 * 1024;
pub const max_panes: usize = 256;
pub const max_carry_bytes: usize = 4 * 1024;
pub const max_snapshot_bytes: usize = 8 * 1024 * 1024;

pub const file_name: [:0]const u8 = "handoff.journal";
pub const temp_name: [:0]const u8 = "handoff.journal.tmp";

const header_bytes = 32;
const footer_bytes = 4;
const pane_fixed_bytes = 16 + 4 + 8 + 2 + 2 + 2 + 2 + 4 + 4;

pub const Size = struct {
    cols: u16 = 0,
    rows: u16 = 0,
    x_pixel: u16 = 0,
    y_pixel: u16 = 0,

    pub fn isValid(self: Size) bool {
        return self.cols != 0 and self.rows != 0;
    }
};

/// One pane that must be rebuilt in the new image.
pub const Pane = struct {
    /// Stable pane identity, not a PID or an index.
    id: [16]u8 = @splat(0),
    /// The PTY master descriptor, inherited across `exec`.
    master_fd: c.fd_t = -1,
    /// The last sequence assigned before the journal was written.
    sequence: u64 = 0,
    size: Size = .{},
    /// Bytes read from the PTY but not yet parsed into a complete event.
    carry: []const u8 = &.{},
    /// Opaque, bounded state captured for the pane. The writer owns the
    /// format; this module only verifies the length before adoption.
    snapshot: []const u8 = &.{},
};

pub const Record = struct {
    /// Increments once per handoff. The first image writes zero.
    generation: u64 = 0,
    /// The PID that must still be current when the new image validates.
    daemon_pid: c.pid_t = 0,
    panes: []const Pane = &.{},
};

pub const Decoded = struct {
    arena: std.heap.ArenaAllocator,
    record: Record,

    pub fn deinit(self: *Decoded) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const LoadError = Allocator.Error || error{
    AccessDenied,
    Io,
    Corrupt,
    UnsupportedVersion,
    TooLarge,
};

pub const SaveError = Allocator.Error || error{
    AccessDenied,
    NoSpaceLeft,
    Io,
    Corrupt,
    TooLarge,
};

pub const LoadOutcome = union(enum) {
    missing,
    loaded: Decoded,
};

/// Reads and validates the journal. A missing file is reported so the caller
/// can start fresh. Malformed content is an error, never a partial record.
pub fn load(gpa: Allocator, dir_fd: c.fd_t, name: []const u8) LoadError!LoadOutcome {
    const fd = try openRead(dir_fd, name);
    if (fd == null) return .missing;
    defer _ = c.close(fd.?);

    const bytes = try gpa.alloc(u8, max_file_bytes + 1);
    defer gpa.free(bytes);
    const len = try readAll(fd.?, bytes);
    if (len > max_file_bytes) return error.TooLarge;
    return .{ .loaded = try decode(gpa, bytes[0..len]) };
}

/// Writes, syncs and verifies a temporary copy, then atomically replaces the
/// journal and syncs the directory. The previous journal is untouched until
/// the new bytes have decoded correctly.
pub fn save(gpa: Allocator, dir_fd: c.fd_t, record: Record) SaveError!void {
    const bytes = try encode(gpa, record);
    defer gpa.free(bytes);
    try writeVerified(dir_fd, bytes, gpa);
}

/// Removes the journal after its panes were adopted. A failure is not fatal:
/// the next image treats a stale journal as unvalidated input.
pub fn remove(dir_fd: c.fd_t, name: [:0]const u8) void {
    _ = c.unlinkat(dir_fd, name.ptr, 0);
}

/// Clears close-on-exec on a descriptor so the next image inherits it. Call
/// this only immediately before `exec`; the journal must already be verified.
pub fn makeInheritable(fd: c.fd_t) error{ InvalidDescriptor, Fcntl }!void {
    const flags = c.fcntl(fd, c.F.GETFD);
    if (flags == -1) return error.InvalidDescriptor;
    if (c.fcntl(fd, c.F.SETFD, flags & ~@as(c_int, c.FD_CLOEXEC)) == -1) return error.Fcntl;
}

/// Restores close-on-exec immediately after the new image validates the
/// journal, so a later child spawn cannot leak the pane master.
pub fn makeCloseOnExec(fd: c.fd_t) error{ InvalidDescriptor, Fcntl }!void {
    const flags = c.fcntl(fd, c.F.GETFD);
    if (flags == -1) return error.InvalidDescriptor;
    if (c.fcntl(fd, c.F.SETFD, flags | @as(c_int, c.FD_CLOEXEC)) == -1) return error.Fcntl;
}

pub fn isCloseOnExec(fd: c.fd_t) bool {
    const flags = c.fcntl(fd, c.F.GETFD);
    return flags != -1 and (flags & c.FD_CLOEXEC) != 0;
}

/// A descriptor named by a journal must still be a terminal. This catches a
/// reused descriptor number before the new image reads or writes it.
pub fn isTerminal(fd: c.fd_t) bool {
    return fd >= 3 and c.isatty(fd) == 1;
}

/// Serializes one record. The encoding is deterministic so read-back can be
/// compared byte for byte.
pub fn encode(gpa: Allocator, record: Record) SaveError![]u8 {
    try validateRecord(record);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    try out.appendSlice(gpa, magic);
    try appendInt(gpa, &out, u16, version);
    try appendInt(gpa, &out, u16, 0);
    try appendInt(gpa, &out, u64, record.generation);
    try appendInt(gpa, &out, i32, record.daemon_pid);
    try appendInt(gpa, &out, u16, @intCast(record.panes.len));
    try appendInt(gpa, &out, u16, 0);
    try appendInt(gpa, &out, u32, 0);

    for (record.panes) |pane| {
        try out.appendSlice(gpa, &pane.id);
        try appendInt(gpa, &out, i32, pane.master_fd);
        try appendInt(gpa, &out, u64, pane.sequence);
        try appendInt(gpa, &out, u16, pane.size.cols);
        try appendInt(gpa, &out, u16, pane.size.rows);
        try appendInt(gpa, &out, u16, pane.size.x_pixel);
        try appendInt(gpa, &out, u16, pane.size.y_pixel);
        try appendInt(gpa, &out, u32, @intCast(pane.carry.len));
        try appendInt(gpa, &out, u32, @intCast(pane.snapshot.len));
        try out.appendSlice(gpa, pane.carry);
        try out.appendSlice(gpa, pane.snapshot);
        if (out.items.len > max_file_bytes - footer_bytes) return error.TooLarge;
    }

    const total: u32 = @intCast(out.items.len + footer_bytes);
    std.mem.writeInt(u32, out.items[28..32], total, .little);
    const crc = std.hash.Crc32.hash(out.items);
    try appendInt(gpa, &out, u32, crc);
    return out.toOwnedSlice(gpa);
}

/// Decodes untrusted bytes. Every length is checked against the remaining
/// input and the module limits before it is used.
pub fn decode(gpa: Allocator, bytes: []const u8) LoadError!Decoded {
    if (bytes.len > max_file_bytes) return error.TooLarge;
    if (bytes.len < header_bytes + footer_bytes) return error.Corrupt;
    if (!std.mem.eql(u8, bytes[0..8], magic)) return error.Corrupt;

    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    const file_version = readInt(u16, bytes[8..10]) orelse return error.Corrupt;
    if (file_version != version) return error.UnsupportedVersion;
    if ((readInt(u16, bytes[10..12]) orelse 1) != 0) return error.Corrupt;
    const generation = readInt(u64, bytes[12..20]) orelse return error.Corrupt;
    const daemon_pid = readInt(i32, bytes[20..24]) orelse return error.Corrupt;
    const pane_count = readInt(u16, bytes[24..26]) orelse return error.Corrupt;
    if ((readInt(u16, bytes[26..28]) orelse 1) != 0) return error.Corrupt;
    if ((readInt(u32, bytes[28..32]) orelse 0) != bytes.len) return error.Corrupt;
    if (pane_count > max_panes) return error.Corrupt;
    if (bytes.len < header_bytes + footer_bytes + @as(usize, pane_count) * pane_fixed_bytes)
        return error.Corrupt;

    const body_end = bytes.len - footer_bytes;
    const expected_crc = readInt(u32, bytes[body_end..]) orelse return error.Corrupt;
    if (std.hash.Crc32.hash(bytes[0..body_end]) != expected_crc) return error.Corrupt;

    const panes = try a.alloc(Pane, pane_count);
    var cursor: usize = header_bytes;
    for (panes, 0..) |*pane, index| {
        if (cursor > body_end or body_end - cursor < pane_fixed_bytes) return error.Corrupt;
        @memcpy(&pane.id, bytes[cursor..][0..16]);
        cursor += 16;
        pane.master_fd = readInt(i32, bytes[cursor..][0..4]) orelse return error.Corrupt;
        cursor += 4;
        pane.sequence = readInt(u64, bytes[cursor..][0..8]) orelse return error.Corrupt;
        cursor += 8;
        pane.size = .{
            .cols = readInt(u16, bytes[cursor..][0..2]) orelse return error.Corrupt,
            .rows = readInt(u16, bytes[cursor + 2 ..][0..2]) orelse return error.Corrupt,
            .x_pixel = readInt(u16, bytes[cursor + 4 ..][0..2]) orelse return error.Corrupt,
            .y_pixel = readInt(u16, bytes[cursor + 6 ..][0..2]) orelse return error.Corrupt,
        };
        cursor += 8;
        const carry_len = readInt(u32, bytes[cursor..][0..4]) orelse return error.Corrupt;
        cursor += 4;
        const snapshot_len = readInt(u32, bytes[cursor..][0..4]) orelse return error.Corrupt;
        cursor += 4;

        if (carry_len > max_carry_bytes or snapshot_len > max_snapshot_bytes) return error.Corrupt;
        const needed = @as(usize, carry_len) + @as(usize, snapshot_len);
        if (needed > body_end - cursor) return error.Corrupt;
        pane.carry = try a.dupe(u8, bytes[cursor..][0..carry_len]);
        cursor += carry_len;
        pane.snapshot = try a.dupe(u8, bytes[cursor..][0..snapshot_len]);
        cursor += snapshot_len;

        if (!pane.size.isValid()) return error.Corrupt;
        if (pane.master_fd < 3) return error.Corrupt;
        if (index != 0) {
            for (panes[0..index]) |previous| {
                if (std.mem.eql(u8, &previous.id, &pane.id)) return error.Corrupt;
                if (previous.master_fd == pane.master_fd) return error.Corrupt;
            }
        }
    }
    if (cursor != body_end) return error.Corrupt;

    return .{ .arena = arena, .record = .{
        .generation = generation,
        .daemon_pid = daemon_pid,
        .panes = panes,
    } };
}

fn validateRecord(record: Record) SaveError!void {
    if (record.panes.len > max_panes) return error.TooLarge;
    for (record.panes, 0..) |pane, index| {
        if (!pane.size.isValid()) return error.Corrupt;
        if (pane.master_fd < 3) return error.Corrupt;
        if (pane.carry.len > max_carry_bytes or pane.snapshot.len > max_snapshot_bytes)
            return error.TooLarge;
        if (index != 0) {
            for (record.panes[0..index]) |previous| {
                if (std.mem.eql(u8, &previous.id, &pane.id)) return error.Corrupt;
                if (previous.master_fd == pane.master_fd) return error.Corrupt;
            }
        }
    }
}

fn writeVerified(dir_fd: c.fd_t, bytes: []const u8, gpa: Allocator) SaveError!void {
    if (bytes.len > max_file_bytes) return error.TooLarge;

    errdefer _ = c.unlinkat(dir_fd, temp_name.ptr, 0);
    _ = c.unlinkat(dir_fd, temp_name.ptr, 0);
    const fd = std.posix.openat(dir_fd, temp_name, .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .EXCL = true,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    }, 0o600) catch |err| return switch (err) {
        error.AccessDenied, error.PermissionDenied => error.AccessDenied,
        error.NoSpaceLeft => error.NoSpaceLeft,
        else => error.Io,
    };
    var open = true;
    defer {
        if (open) _ = c.close(fd);
    }

    try writeAll(fd, bytes);
    if (c.fchmod(fd, 0o600) != 0) return error.Io;
    switch (c.errno(c.fsync(fd))) {
        .SUCCESS => {},
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.Io,
    }
    _ = c.close(fd);
    open = false;

    try verifyFile(dir_fd, temp_name, bytes, gpa);

    if (c.renameat(dir_fd, temp_name.ptr, dir_fd, file_name.ptr) != 0) return error.Io;
    switch (c.errno(c.fsync(dir_fd))) {
        .SUCCESS => {},
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.Io,
    }
}

fn verifyFile(dir_fd: c.fd_t, name: []const u8, bytes: []const u8, gpa: Allocator) SaveError!void {
    const fd = (openRead(dir_fd, name) catch |err| return asSaveError(err)) orelse return error.Corrupt;
    defer _ = c.close(fd);
    const actual = try gpa.alloc(u8, max_file_bytes + 1);
    defer gpa.free(actual);
    const len = readAll(fd, actual) catch |err| return asSaveError(err);
    if (len != bytes.len or !std.mem.eql(u8, actual[0..len], bytes)) return error.Corrupt;

    var decoded = decode(gpa, actual[0..len]) catch |err| return switch (err) {
        error.UnsupportedVersion => error.Corrupt,
        error.OutOfMemory => error.OutOfMemory,
        else => error.Corrupt,
    };
    decoded.deinit();
}

fn asSaveError(err: LoadError) SaveError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.AccessDenied => error.AccessDenied,
        error.TooLarge => error.TooLarge,
        error.Corrupt, error.UnsupportedVersion => error.Corrupt,
        error.Io => error.Io,
    };
}

fn openRead(dir_fd: c.fd_t, name: []const u8) LoadError!?c.fd_t {
    if (name.len == 0 or name.len > std.Io.Dir.max_name_bytes) return error.Corrupt;
    const fd = std.posix.openat(dir_fd, name, .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .NONBLOCK = true,
        .CLOEXEC = true,
    }, 0) catch |err| return switch (err) {
        error.FileNotFound => null,
        error.SymLinkLoop, error.IsDir => error.Corrupt,
        error.AccessDenied, error.PermissionDenied => error.AccessDenied,
        else => error.Io,
    };
    return fd;
}

fn readAll(fd: c.fd_t, buffer: []u8) LoadError!usize {
    var offset: usize = 0;
    while (offset < buffer.len) {
        const rc = c.read(fd, buffer[offset..].ptr, buffer.len - offset);
        switch (c.errno(rc)) {
            .SUCCESS => {
                const n: usize = @intCast(rc);
                if (n == 0) return offset;
                offset += n;
            },
            .INTR => continue,
            .ACCES, .PERM => return error.AccessDenied,
            else => return error.Io,
        }
    }
    return offset;
}

fn writeAll(fd: c.fd_t, bytes: []const u8) SaveError!void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const rc = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        switch (c.errno(rc)) {
            .SUCCESS => {
                const n: usize = @intCast(rc);
                if (n == 0) return error.Io;
                offset += n;
            },
            .INTR => continue,
            .NOSPC, .DQUOT => return error.NoSpaceLeft,
            .ACCES, .PERM => return error.AccessDenied,
            else => return error.Io,
        }
    }
}

fn appendInt(gpa: Allocator, out: *std.ArrayList(u8), comptime T: type, value: T) !void {
    var buffer: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buffer, value, .little);
    try out.appendSlice(gpa, &buffer);
}

fn readInt(comptime T: type, bytes: []const u8) ?T {
    if (bytes.len < @sizeOf(T)) return null;
    return std.mem.readInt(T, bytes[0..@sizeOf(T)], .little);
}

test {
    _ = @import("handoff-test.zig");
}
