//! Validated, atomic on-disk storage for the saved layout.
//!
//! The caller owns the directory and serializes calls. Every path below is
//! relative to the opened directory descriptor so a replaced directory name
//! cannot redirect a write. Nothing here logs or returns saved contents.

const std = @import("std");
const Allocator = std.mem.Allocator;
const decode = @import("decode.zig");
const snapshot = @import("snapshot.zig");
const fault = @import("fault.zig");

const state_file: [:0]const u8 = "state.json";
const state_file_slice = state_file[0..state_file.len];
const temp_file: [:0]const u8 = "state.json.tmp";
const temp_file_slice = temp_file[0..temp_file.len];
const corrupt_base: [:0]const u8 = "state.json.corrupt";

pub const max_file_bytes = snapshot.max_file_bytes;
pub const Restored = decode.Restored;

const S_IFMT: u16 = 0o170000;
const S_IFREG: u16 = 0o100000;
const required_mode: u16 = 0o600;

pub const LoadError = error{
    /// The caller-provided directory or the state file could not be used.
    AccessDenied,
    /// The file is not a regular file owned by the effective user with mode
    /// 0600 and one link, or the path is not a regular file.
    UnsafeFile,
    /// The envelope parsed but names a format this build does not understand.
    /// The file is left in place.
    UnsupportedVersion,
    /// A read or directory operation failed.
    Io,
    /// The corrupt file could not be moved aside.
    QuarantineFailed,
} || Allocator.Error;

pub const SaveError = error{
    AccessDenied,
    NoSpaceLeft,
    Io,
    /// The snapshot exceeds the format's file size limit.
    TooLarge,
};

pub const LoadOutcome = union(enum) {
    missing,
    loaded: Restored,
    /// The file was corrupt and has been renamed to a fresh sibling.
    quarantined,
};

/// A directory descriptor that holds `state.json`. `init` borrows the
/// descriptor; `open` takes ownership of one it opens.
pub const Store = struct {
    io: std.Io,
    dir: std.Io.Dir,
    owned: bool,
    /// Test-only. Null in production and in normal tests.
    fault: ?fault.Fault = null,

    /// Opens `absolute_path` without following its final symlink. The caller
    /// must own the directory and restrict it to the effective user.
    pub fn open(io: std.Io, absolute_path: []const u8) !Store {
        const dir = try std.Io.Dir.openDirAbsolute(io, absolute_path, .{
            .access_sub_paths = true,
            .follow_symlinks = false,
        });
        return .{ .io = io, .dir = dir, .owned = true };
    }

    /// Borrows an already-open directory.
    pub fn init(io: std.Io, dir: std.Io.Dir) Store {
        return .{ .io = io, .dir = dir, .owned = false };
    }

    pub fn deinit(self: *Store) void {
        if (self.owned) self.dir.close(self.io);
        self.* = undefined;
    }

    /// Reads, validates and decodes `state.json`. A syntactically or
    /// semantically corrupt file is renamed aside before this returns
    /// `quarantined`; an unknown version is reported and left untouched.
    pub fn load(self: *const Store, gpa: Allocator, random: std.Random) LoadError!LoadOutcome {
        const fd = try openState(self.dir.handle);
        const file = fd orelse return .missing;
        defer _ = std.c.close(file);

        try validateStateFile(file);

        const bytes = try gpa.alloc(u8, max_file_bytes + 1);
        defer gpa.free(bytes);
        const len = try readAtMost(file, bytes);
        if (len > max_file_bytes) {
            try self.quarantine();
            return .quarantined;
        }

        var restored = decode.decode(gpa, random, bytes[0..len]) catch |err| switch (err) {
            error.UnsupportedVersion => return error.UnsupportedVersion,
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt => {
                try self.quarantine();
                return .quarantined;
            },
        };
        errdefer restored.state.deinit();
        return .{ .loaded = restored };
    }

    /// Writes `bytes` as one atomic replacement of `state.json`. Durability is
    /// only acknowledged after the directory is synced.
    pub fn save(self: *const Store, bytes: []const u8) SaveError!void {
        return saveSteps(self.dir.handle, bytes, .none, self.fault);
    }

    /// Moves `state.json` to `state.json.corrupt` or a numbered sibling. The
    /// directory is synced before success is reported.
    pub fn quarantine(self: *const Store) LoadError!void {
        var buffer: [64]u8 = undefined;
        var attempt: usize = 0;
        while (attempt < 1000) : (attempt += 1) {
            const name: [:0]const u8 = if (attempt == 0)
                corrupt_base
            else
                std.mem.printSentinel(&buffer, "state.json.corrupt.{d}", .{attempt}, 0) catch return error.QuarantineFailed;
            const rc = std.c.renameatx_np(self.dir.handle, state_file, self.dir.handle, name.ptr, .{ .EXCL = true });
            switch (std.c.errno(rc)) {
                .SUCCESS => {
                    try syncDirectoryLoad(self.dir.handle);
                    return;
                },
                .EXIST => continue,
                .NOENT => return error.Io,
                else => return error.QuarantineFailed,
            }
        }
        return error.QuarantineFailed;
    }
};

fn openState(dir_fd: std.posix.fd_t) LoadError!?std.posix.fd_t {
    const flags: std.posix.O = .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .NONBLOCK = true,
        .CLOEXEC = true,
    };
    const fd = std.posix.openat(dir_fd, state_file_slice, flags, 0) catch |err| switch (err) {
        error.FileNotFound => return null,
        error.SymLinkLoop => return error.UnsafeFile,
        error.IsDir => return error.UnsafeFile,
        error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
        else => return error.Io,
    };
    return fd;
}

fn validateStateFile(fd: std.posix.fd_t) LoadError!void {
    var stat: std.c.Stat = undefined;
    if (std.c.fstat(fd, &stat) != 0) return error.Io;
    if ((stat.mode & S_IFMT) != S_IFREG) return error.UnsafeFile;
    if (stat.uid != std.c.geteuid()) return error.UnsafeFile;
    if ((stat.mode & 0o777) != required_mode) return error.UnsafeFile;
    if (stat.nlink != 1) return error.UnsafeFile;
    if (stat.size < 0) return error.Io;
}

fn readAtMost(fd: std.posix.fd_t, buffer: []u8) LoadError!usize {
    var filled: usize = 0;
    while (filled < buffer.len) {
        const rc = std.c.read(fd, buffer[filled..].ptr, buffer.len - filled);
        switch (std.c.errno(rc)) {
            .SUCCESS => {
                const n: usize = @intCast(rc);
                if (n == 0) break;
                filled += n;
            },
            .INTR => continue,
            .AGAIN => return error.Io,
            else => return error.Io,
        }
    }
    return filled;
}

const Crash = enum {
    none,
    after_temp_create,
    after_partial_write,
    after_file_sync,
    after_rename,
};

fn saveSteps(dir_fd: std.posix.fd_t, bytes: []const u8, crash: Crash, injected: ?fault.Fault) SaveError!void {
    if (bytes.len > max_file_bytes) return error.TooLarge;
    const fd = try createTemp(dir_fd, injected);
    if (crash == .after_temp_create) return;
    if (crash == .after_partial_write) {
        writeAll(fd, bytes[0 .. bytes.len / 2], injected) catch |err| {
            _ = std.c.close(fd);
            return err;
        };
        return;
    }
    writeAll(fd, bytes, injected) catch |err| {
        _ = std.c.close(fd);
        return err;
    };
    syncFile(fd, injected) catch |err| {
        _ = std.c.close(fd);
        return err;
    };
    _ = std.c.close(fd);
    if (crash == .after_file_sync) return;

    try fault.check(injected, .rename);
    const rc = std.c.renameat(dir_fd, temp_file, dir_fd, state_file);
    switch (std.c.errno(rc)) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.AccessDenied,
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        else => return error.Io,
    }
    if (crash == .after_rename) return;
    try syncDirectorySave(dir_fd, injected);
}

fn createTemp(dir_fd: std.posix.fd_t, injected: ?fault.Fault) SaveError!std.posix.fd_t {
    try fault.check(injected, .create_temp);
    const fd = openTemp(dir_fd) catch |err| switch (err) {
        // A previous writer died before rename. The leftover is disposable.
        error.PathAlreadyExists => blk: {
            switch (std.c.errno(std.c.unlinkat(dir_fd, temp_file, 0))) {
                .SUCCESS, .NOENT => {},
                .ACCES, .PERM => return error.AccessDenied,
                else => return error.Io,
            }
            break :blk openTemp(dir_fd) catch |retry| switch (retry) {
                error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
                error.NoSpaceLeft => return error.NoSpaceLeft,
                else => return error.Io,
            };
        },
        error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
        error.NoSpaceLeft => return error.NoSpaceLeft,
        else => return error.Io,
    };
    errdefer _ = std.c.close(fd);
    switch (std.c.errno(std.c.fchmod(fd, required_mode))) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.Io,
    }
    return fd;
}

fn openTemp(dir_fd: std.posix.fd_t) std.Io.File.OpenError!std.posix.fd_t {
    const flags: std.posix.O = .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .EXCL = true,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    };
    return std.posix.openat(dir_fd, temp_file_slice, flags, required_mode);
}

fn writeAll(fd: std.posix.fd_t, bytes: []const u8, injected: ?fault.Fault) SaveError!void {
    try fault.check(injected, .write);
    var offset: usize = 0;
    while (offset < bytes.len) {
        const rc = std.c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        switch (std.c.errno(rc)) {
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

fn syncFile(fd: std.posix.fd_t, injected: ?fault.Fault) SaveError!void {
    try fault.check(injected, .sync_file);
    switch (std.c.errno(std.c.fsync(fd))) {
        .SUCCESS => {},
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.Io,
    }
}

fn syncDirectoryLoad(dir_fd: std.posix.fd_t) LoadError!void {
    switch (std.c.errno(std.c.fsync(dir_fd))) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.Io,
    }
}

fn syncDirectorySave(dir_fd: std.posix.fd_t, injected: ?fault.Fault) SaveError!void {
    try fault.check(injected, .sync_dir);
    switch (std.c.errno(std.c.fsync(dir_fd))) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.AccessDenied,
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        else => return error.Io,
    }
}

test {
    _ = @import("store-test.zig");
}

// Interruption tests live beside the write steps so they can stop at each
// stage and exit exactly as a killed writer process would.
extern "c" fn fork() std.c.pid_t;

const testing = std.testing;
const fixtures = @import("test-fixtures.zig");

fn runCrash(dir: std.Io.Dir, bytes: []const u8, crash: Crash) !void {
    const pid = fork();
    if (pid == 0) {
        saveSteps(dir.handle, bytes, crash, null) catch {};
        std.c._exit(0);
    }
    if (pid < 0) return error.ForkFailed;
    var status: c_int = 0;
    if (std.c.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    if (status != 0) return error.ChildFailed;
}

fn expectTitle(gpa: Allocator, store: *const Store, want: []const u8) !void {
    var prng = std.Random.DefaultPrng.init(1);
    const outcome = try store.load(gpa, prng.random());
    switch (outcome) {
        .loaded => |restored| {
            var owned = restored;
            defer owned.state.deinit();
            try testing.expectEqualStrings(want, owned.state.windows.items[0].title);
        },
        else => return error.TestExpectedLoadedState,
    }
}

fn expectMissing(store: *const Store) !void {
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expect(try store.load(testing.allocator, prng.random()) == .missing);
}

test "an interrupted first save leaves no state file before rename" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const bytes = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(bytes);

    for ([_]Crash{ .after_temp_create, .after_partial_write, .after_file_sync }) |crash| {
        try runCrash(tmp.dir, bytes, crash);
        try expectMissing(&store);
    }

    try store.save(bytes);
    try expectTitle(gpa, &store, "NEW_TITLE");
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, "state.json.tmp", .{}));
}

test "an interrupted first save after rename is already complete" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const bytes = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(bytes);
    try runCrash(tmp.dir, bytes, .after_rename);
    try expectTitle(gpa, &store, "NEW_TITLE");
}

test "an interrupted replacement keeps the previous or the new complete state" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const old = try fixtures.withTitle(gpa, "OLD_TITLE");
    defer gpa.free(old);
    const new = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(new);
    try store.save(old);

    for ([_]Crash{ .after_temp_create, .after_partial_write, .after_file_sync }) |crash| {
        try runCrash(tmp.dir, new, crash);
        try expectTitle(gpa, &store, "OLD_TITLE");
    }

    try runCrash(tmp.dir, new, .after_rename);
    try expectTitle(gpa, &store, "NEW_TITLE");
}
