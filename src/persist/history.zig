//! Bounded styled-text history for each terminal pane.
//!
//! A history file is versioned raw VT text with styles but no terminal modes.
//! The daemon formats the active screen, hands the owned bytes here and, on a
//! later start, feeds the loaded bytes into a fresh terminal before spawning a
//! new shell. Directory entries are private; reads reject unsafe files and
//! writes replace atomically. Nothing here logs or returns terminal contents.

const std = @import("std");
const model = @import("model");
const Allocator = std.mem.Allocator;
const fault = @import("fault.zig");

/// Fixed limit from docs/phases.md: saved history per pane, text only.
pub const max_bytes: usize = 2 * 1024 * 1024;

/// Save at most this often while output keeps changing.
pub const interval_ms: u64 = 30 * std.time.ms_per_s;

const magic = "DVH1";
const magic_len = magic.len;
const suffix = ".txt";
const temp_suffix = ".tmp";
const name_len = model.Id.hex_len + suffix.len;
const temp_name_len = model.Id.hex_len + temp_suffix.len;

const S_IFMT: u16 = 0o170000;
const S_IFREG: u16 = 0o100000;
const S_IFDIR: u16 = 0o040000;
const required_mode: u16 = 0o600;
const directory_mode: u16 = 0o700;

pub const OpenError = error{
    AccessDenied,
    /// The history directory is not a directory owned by the effective user.
    UnsafeDirectory,
    Io,
} || std.Io.Dir.CreateDirError || std.Io.Dir.OpenError;

pub const SaveError = error{
    AccessDenied,
    NoSpaceLeft,
    Io,
    TooLarge,
};

pub const LoadError = error{
    AccessDenied,
    FileNotFound,
    UnsafeFile,
    /// The file is missing its version header or is longer than the limit.
    InvalidHistory,
    Io,
} || Allocator.Error;

pub const DeleteError = error{ AccessDenied, Io };

pub const PruneError = error{ AccessDenied, Io } || Allocator.Error;

/// Whether the current window may write history. A private window never
/// saves, regardless of the global or per-window switch.
pub const Policy = struct {
    global_enabled: bool = true,
    window_enabled: bool = true,
    window_private: bool = false,

    pub fn allows(self: Policy) bool {
        return self.global_enabled and self.window_enabled and !self.window_private;
    }
};

/// Owns the `history` child directory. The caller owns the parent daVinci
/// directory and serializes saves, loads and pruning on one thread.
pub const Store = struct {
    io: std.Io,
    dir: std.Io.Dir,
    owned: bool,
    /// Test-only. Null in production and in normal tests.
    fault: ?fault.Fault = null,

    /// Creates or opens `history` below `base`. The directory must remain
    /// private to the effective user; a different mode is corrected to 0700.
    pub fn open(io: std.Io, base: std.Io.Dir) OpenError!Store {
        base.createDir(io, "history", .fromMode(directory_mode)) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
            else => return error.Io,
        };
        var dir = base.openDir(io, "history", .{
            .access_sub_paths = true,
            .iterate = true,
            .follow_symlinks = false,
        }) catch |err| switch (err) {
            error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
            error.SymLinkLoop => return error.UnsafeDirectory,
            else => return error.Io,
        };
        errdefer dir.close(io);

        try validateDirectory(dir.handle);
        return .{ .io = io, .dir = dir, .owned = true };
    }

    /// Borrows a directory already restricted to history files.
    pub fn init(io: std.Io, dir: std.Io.Dir) Store {
        return .{ .io = io, .dir = dir, .owned = false };
    }

    pub fn deinit(self: *Store) void {
        if (self.owned) self.dir.close(self.io);
        self.* = undefined;
    }

    /// Replaces one pane's history only after the complete new file is on
    /// disk. A crash leaves the previous complete history or the new one.
    pub fn save(self: *const Store, pane: model.Id, bytes: []const u8) SaveError!void {
        if (bytes.len > max_bytes) return error.TooLarge;
        try fault.check(self.fault, .create_temp);
        const name = fileName(pane);
        const temp = tempName(pane);

        // A writer that died before rename leaves a disposable temp file.
        self.dir.deleteFile(self.io, &temp) catch |err| switch (err) {
            error.FileNotFound => {},
            else => {},
        };

        {
            var file = self.dir.createFile(self.io, &temp, .{
                .read = false,
                .truncate = true,
                .exclusive = true,
                .permissions = .fromMode(required_mode),
            }) catch |err| return mapCreate(err);
            defer file.close(self.io);
            try fault.check(self.fault, .write);
            file.writeStreamingAll(self.io, magic) catch |err| return mapWrite(err);
            try fault.check(self.fault, .write_body);
            file.writeStreamingAll(self.io, bytes) catch |err| return mapWrite(err);
            try fault.check(self.fault, .sync_file);
            file.sync(self.io) catch |err| return mapSync(err);
        }
        try fault.check(self.fault, .rename);
        self.dir.rename(&temp, self.dir, &name, self.io) catch |err| switch (err) {
            error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
            error.NoSpaceLeft, error.DiskQuota => return error.NoSpaceLeft,
            else => return error.Io,
        };
        try fault.check(self.fault, .sync_dir);
        syncDirectory(self.dir.handle) catch return error.Io;
    }

    /// Returns owned styled text, or null when the pane has no history. The
    /// bytes never include a mode sequence; callers feed them to a fresh
    /// terminal before starting the new program.
    pub fn load(self: *const Store, allocator: Allocator, pane: model.Id) LoadError!?[]u8 {
        const name = fileName(pane);
        const fd = openHistory(self.dir.handle, &name) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        } orelse return null;
        defer _ = std.c.close(fd);

        try validateFile(fd);
        var stat: std.c.Stat = undefined;
        if (std.c.fstat(fd, &stat) != 0) return error.Io;
        if (stat.size < magic_len or stat.size > magic_len + max_bytes) return error.InvalidHistory;

        var header: [magic_len]u8 = undefined;
        if (try readAll(fd, &header) != magic_len) return error.InvalidHistory;
        if (!std.mem.eql(u8, &header, magic)) return error.InvalidHistory;

        const bytes = try allocator.alloc(u8, @intCast(stat.size - magic_len));
        errdefer allocator.free(bytes);
        if (try readAll(fd, bytes) != bytes.len) return error.InvalidHistory;
        return bytes;
    }

    /// Forgets one pane immediately, for example when its window becomes
    /// private or the user turns history off.
    pub fn delete(self: *const Store, pane: model.Id) DeleteError!void {
        const name = fileName(pane);
        self.dir.deleteFile(self.io, &name) catch |err| switch (err) {
            error.FileNotFound => return,
            error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
            else => return error.Io,
        };
        syncDirectory(self.dir.handle) catch return error.Io;
    }

    /// Deletes every history file whose pane is not live. Leftover temp files
    /// and files for closed panes otherwise accumulate across restarts.
    pub fn retainOnly(self: *const Store, allocator: Allocator, live: []const model.Id) PruneError!void {
        var doomed: std.ArrayList([name_len]u8) = .empty;
        defer doomed.deinit(allocator);

        var iter = self.dir.iterate();
        while (iter.next(self.io) catch return error.Io) |entry| {
            if (entry.name.len == temp_name_len and std.mem.endsWith(u8, entry.name, temp_suffix)) {
                var temp: [temp_name_len]u8 = undefined;
                @memcpy(temp[0..], entry.name);
                if (parseId(entry.name[0..model.Id.hex_len])) |_| try doomed.append(allocator, temp);
                continue;
            }
            const id = parseId(entry.name[0..@min(entry.name.len, model.Id.hex_len)]) orelse continue;
            if (entry.name.len != name_len or !std.mem.endsWith(u8, entry.name, suffix)) continue;
            if (contains(live, id)) continue;
            var name: [name_len]u8 = undefined;
            @memcpy(name[0..], entry.name);
            try doomed.append(allocator, name);
        }

        for (doomed.items) |name| {
            self.dir.deleteFile(self.io, &name) catch |err| switch (err) {
                error.FileNotFound => {},
                error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
                else => return error.Io,
            };
        }
        if (doomed.items.len != 0) syncDirectory(self.dir.handle) catch return error.Io;
    }
};

/// 30 s save deadline used by the pane owner. A change slides the deadline;
/// one save at a time coalesces further changes; a failed save schedules a
/// retry after another interval.
pub const Timer = struct {
    deadline: ?u64 = null,
    saving: bool = false,

    pub fn changed(self: *Timer, now_ms: u64) void {
        self.deadline = now_ms +| interval_ms;
    }

    pub fn dueAt(self: Timer) ?u64 {
        return if (self.saving) null else self.deadline;
    }

    pub fn begin(self: *Timer, now_ms: u64) bool {
        const deadline = self.dueAt() orelse return false;
        if (now_ms < deadline) return false;
        self.deadline = null;
        self.saving = true;
        return true;
    }

    pub fn finish(self: *Timer, now_ms: u64, success: bool) void {
        std.debug.assert(self.saving);
        self.saving = false;
        if (!success) self.changed(now_ms);
    }
};

fn validateDirectory(dir_fd: std.posix.fd_t) OpenError!void {
    var stat: std.c.Stat = undefined;
    if (std.c.fstat(dir_fd, &stat) != 0) return error.Io;
    if ((stat.mode & S_IFMT) != S_IFDIR) return error.UnsafeDirectory;
    if (stat.uid != std.c.geteuid()) return error.UnsafeDirectory;
    if ((stat.mode & 0o777) != directory_mode) {
        if (std.c.fchmod(dir_fd, directory_mode) != 0) return error.AccessDenied;
        if (std.c.fstat(dir_fd, &stat) != 0) return error.Io;
        if ((stat.mode & 0o777) != directory_mode) return error.UnsafeDirectory;
    }
}

fn openHistory(dir_fd: std.posix.fd_t, name: []const u8) LoadError!?std.posix.fd_t {
    const flags: std.posix.O = .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .NONBLOCK = true,
        .CLOEXEC = true,
    };
    const fd = std.posix.openat(dir_fd, name, flags, 0) catch |err| switch (err) {
        error.FileNotFound => return null,
        error.SymLinkLoop, error.IsDir => return error.UnsafeFile,
        error.AccessDenied, error.PermissionDenied => return error.AccessDenied,
        else => return error.Io,
    };
    return fd;
}

fn validateFile(fd: std.posix.fd_t) LoadError!void {
    var stat: std.c.Stat = undefined;
    if (std.c.fstat(fd, &stat) != 0) return error.Io;
    if ((stat.mode & S_IFMT) != S_IFREG) return error.UnsafeFile;
    if (stat.uid != std.c.geteuid()) return error.UnsafeFile;
    if ((stat.mode & 0o777) != required_mode) return error.UnsafeFile;
    if (stat.nlink != 1) return error.UnsafeFile;
    if (stat.size < 0) return error.Io;
}

fn readAll(fd: std.posix.fd_t, buffer: []u8) LoadError!usize {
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

fn syncDirectory(dir_fd: std.posix.fd_t) !void {
    switch (std.c.errno(std.c.fsync(dir_fd))) {
        .SUCCESS => {},
        else => return error.Io,
    }
}

fn mapCreate(err: std.Io.File.OpenError) SaveError {
    return switch (err) {
        error.AccessDenied, error.PermissionDenied => error.AccessDenied,
        error.NoSpaceLeft => error.NoSpaceLeft,
        else => error.Io,
    };
}

fn mapWrite(_: std.Io.File.Writer.Error) SaveError {
    return error.Io;
}

fn mapSync(err: std.Io.File.SyncError) SaveError {
    return switch (err) {
        error.AccessDenied => error.AccessDenied,
        error.NoSpaceLeft, error.DiskQuota => error.NoSpaceLeft,
        else => error.Io,
    };
}

fn fileName(pane: model.Id) [name_len]u8 {
    var out: [name_len]u8 = undefined;
    const hex = pane.toHex();
    @memcpy(out[0..model.Id.hex_len], &hex);
    @memcpy(out[model.Id.hex_len..], suffix);
    return out;
}

fn tempName(pane: model.Id) [temp_name_len]u8 {
    var out: [temp_name_len]u8 = undefined;
    const hex = pane.toHex();
    @memcpy(out[0..model.Id.hex_len], &hex);
    @memcpy(out[model.Id.hex_len..], temp_suffix);
    return out;
}

fn parseId(text: []const u8) ?model.Id {
    if (text.len != model.Id.hex_len) return null;
    return model.Id.parseHex(text) catch null;
}

fn contains(ids: []const model.Id, want: model.Id) bool {
    for (ids) |id| if (id == want) return true;
    return false;
}

const testing = std.testing;
const test_io = std.testing.io;
extern "c" fn fork() std.c.pid_t;

fn testStore(tmp: *std.testing.TmpDir) !Store {
    return Store.open(test_io, tmp.dir);
}

test "policy requires global, window and non-private consent" {
    try testing.expect((Policy{}).allows());
    try testing.expect(!(Policy{ .global_enabled = false }).allows());
    try testing.expect(!(Policy{ .window_enabled = false }).allows());
    try testing.expect(!(Policy{ .window_private = true }).allows());
    try testing.expect(!(Policy{ .window_private = true, .window_enabled = false }).allows());
}

test "timer saves after thirty seconds, coalesces and retries once" {
    var timer: Timer = .{};
    try testing.expect(!timer.begin(0));
    timer.changed(1_000);
    try testing.expect(!timer.begin(30_999));
    try testing.expect(timer.begin(31_000));
    timer.changed(31_100);
    try testing.expectEqual(null, timer.dueAt());
    try testing.expect(!timer.begin(61_100));
    timer.finish(61_100, false);
    try testing.expectEqual(@as(?u64, 91_100), timer.dueAt());
    try testing.expect(timer.begin(91_100));
    timer.finish(91_100, true);
    try testing.expectEqual(null, timer.dueAt());
}

test "save and load round-trip one private file per pane" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();

    const pane = model.Id.fromInt(0x1234);
    try store.save(pane, "\x1b[31mred\x1b[0m\r\n");
    const stat = try store.dir.statFile(test_io, "00000000000000000000000000001234.txt", .{});
    try testing.expectEqual(std.Io.File.Kind.file, stat.kind);
    try testing.expectEqual(@as(std.c.mode_t, 0o600), stat.permissions.toMode() & 0o777);
    try testing.expectEqual(@as(std.Io.File.NLink, 1), stat.nlink);
    try testing.expectEqual(@as(u64, magic_len + 14), stat.size);

    const loaded = (try store.load(gpa, pane)).?;
    defer gpa.free(loaded);
    try testing.expectEqualStrings("\x1b[31mred\x1b[0m\r\n", loaded);
}

const LoadExercise = struct {
    store: *const Store,
    pane: model.Id,

    fn run(allocator: Allocator, context: @This()) !void {
        const bytes = (try context.store.load(allocator, context.pane)) orelse return;
        allocator.free(bytes);
    }
};

test "load cleans up after allocation failure" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();
    const pane = model.Id.fromInt(6);
    try store.save(pane, "payload");
    try testing.checkAllAllocationFailures(
        testing.allocator,
        LoadExercise.run,
        .{LoadExercise{ .store = &store, .pane = pane }},
    );
}

test "missing history is absent, not an error" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();

    try testing.expectEqual(@as(?[]u8, null), try store.load(testing.allocator, model.Id.fromInt(7)));
}

test "oversized history is rejected before allocating the payload" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();

    const pane = model.Id.fromInt(8);
    try store.save(pane, "ok");
    const big = try gpa.alloc(u8, max_bytes + 1);
    defer gpa.free(big);
    try testing.expectError(error.TooLarge, store.save(pane, big));

    var invalid: [magic_len + max_bytes + 1]u8 = undefined;
    @memcpy(invalid[0..magic_len], magic);
    @memset(invalid[magic_len..], 'x');
    const name = fileName(pane);
    try store.dir.deleteFile(test_io, &name);
    var temp = tempName(pane);
    var file = try store.dir.createFile(test_io, &temp, .{
        .permissions = .fromMode(required_mode),
    });
    {
        defer file.close(test_io);
        try file.writeStreamingAll(test_io, &invalid);
        try file.sync(test_io);
    }
    try store.dir.rename(&temp, store.dir, &name, test_io);
    try testing.expectError(error.InvalidHistory, store.load(testing.allocator, pane));
}

test "a wrong header is rejected and the file is left alone" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();

    const pane = model.Id.fromInt(9);
    const name = fileName(pane);
    var file = try store.dir.createFile(test_io, &name, .{
        .permissions = .fromMode(required_mode),
    });
    {
        defer file.close(test_io);
        try file.writeStreamingAll(test_io, "NOPE payload");
        try file.sync(test_io);
    }

    try testing.expectError(error.InvalidHistory, store.load(gpa, pane));
    const after = try store.dir.readFileAlloc(test_io, &name, gpa, .limited(64));
    defer gpa.free(after);
    try testing.expectEqualStrings("NOPE payload", after);
}

test "retainOnly removes closed panes and stale temp files" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();

    const live = model.Id.fromInt(1);
    const closed = model.Id.fromInt(2);
    try store.save(live, "live");
    try store.save(closed, "closed");
    var stale_temp = tempName(model.Id.fromInt(3));
    var temp_file = try store.dir.createFile(test_io, &stale_temp, .{});
    temp_file.close(test_io);

    try store.retainOnly(gpa, &.{live});
    const kept = (try store.load(gpa, live)) orelse return error.MissingLiveHistory;
    gpa.free(kept);
    try testing.expectEqual(@as(?[]u8, null), try store.load(gpa, closed));
    try testing.expectError(error.FileNotFound, store.dir.statFile(test_io, &stale_temp, .{}));
}

test "save failures leave the previous history readable" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();

    const pane = model.Id.fromInt(4);
    try store.save(pane, "old");
    // A directory in the temp-file slot makes the exclusive create fail, as
    // an interrupted or hostile writer could.
    const temp = tempName(pane);
    try store.dir.createDir(test_io, &temp, .fromMode(0o700));
    defer store.dir.deleteTree(test_io, &temp) catch {};
    try testing.expectError(error.Io, store.save(pane, "new"));
    const loaded = (try store.load(testing.allocator, pane)).?;
    defer testing.allocator.free(loaded);
    try testing.expectEqualStrings("old", loaded);
}

test "a symlink in the history slot is rejected" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();

    const pane = model.Id.fromInt(5);
    const name = fileName(pane);
    const target = try tmp.dir.createFile(test_io, "outside", .{ .permissions = .fromMode(0o600) });
    target.close(test_io);
    try store.dir.symLink(test_io, "../outside", &name, .{});
    try testing.expectError(error.UnsafeFile, store.load(gpa, pane));
}

fn expectedFaultError(kind: fault.Kind) anyerror {
    return switch (kind) {
        .io => error.Io,
        .disk_full => error.NoSpaceLeft,
        .access_denied => error.AccessDenied,
    };
}

fn expectHistory(store: *const Store, pane: model.Id, want: ?[]const u8) !void {
    const loaded = try store.load(testing.allocator, pane);
    defer if (loaded) |bytes| testing.allocator.free(bytes);
    if (want) |text| {
        try testing.expect(loaded != null);
        try testing.expectEqualStrings(text, loaded.?);
    } else {
        try testing.expect(loaded == null);
    }
}

const history_points = [_]fault.Point{
    .create_temp,
    .write,
    .write_body,
    .sync_file,
    .rename,
    .sync_dir,
};

test "an injected replacement history save keeps one complete file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();
    const pane = model.Id.fromInt(0x5151);
    try store.save(pane, "old history");

    for (history_points) |point| {
        for (fault.all_kinds) |kind| {
            store.fault = .{ .point = point, .kind = kind };
            try testing.expectError(expectedFaultError(kind), store.save(pane, "new history"));
            store.fault = null;

            // Before rename the previous file survives; after rename the new
            // file is already complete.
            try expectHistory(&store, pane, if (point == .sync_dir) "new history" else "old history");

            try store.save(pane, "recovered");
            try expectHistory(&store, pane, "recovered");
            try store.save(pane, "old history");
        }
    }
}

test "an injected first history save never leaves a partial file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();
    const pane = model.Id.fromInt(0x5252);

    for (history_points) |point| {
        for (fault.all_kinds) |kind| {
            store.fault = .{ .point = point, .kind = kind };
            try testing.expectError(expectedFaultError(kind), store.save(pane, "new history"));
            store.fault = null;

            try expectHistory(&store, pane, if (point == .sync_dir) "new history" else null);

            try store.save(pane, "recovered");
            try expectHistory(&store, pane, "recovered");
            try store.delete(pane);
        }
    }
}

test "descriptor exhaustion fails a history save and keeps the previous file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try testStore(&tmp);
    defer store.deinit();
    const pane = model.Id.fromInt(0x5353);
    try store.save(pane, "old history");

    const pid = fork();
    if (pid == 0) {
        var lim: std.c.rlimit = undefined;
        if (std.c.getrlimit(.NOFILE, &lim) != 0) std.c._exit(1);
        const original = lim.cur;
        lim.cur = @min(original, 64);
        if (std.c.setrlimit(.NOFILE, &lim) != 0) std.c._exit(2);

        var held: [256]std.c.fd_t = undefined;
        var count: usize = 0;
        while (count < held.len) {
            const fd = std.c.open("/dev/null", .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
            if (fd < 0) break;
            held[count] = fd;
            count += 1;
        }
        if (count == 0) std.c._exit(3);

        if (store.save(pane, "new history")) |_| std.c._exit(4) else |_| {}

        for (held[0..count]) |fd| _ = std.c.close(fd);
        lim.cur = original;
        if (std.c.setrlimit(.NOFILE, &lim) != 0) std.c._exit(5);
        store.save(pane, "new history") catch std.c._exit(6);
        std.c._exit(0);
    }
    if (pid < 0) return error.ForkFailed;
    var status: c_int = 0;
    if (std.c.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    try testing.expectEqual(@as(c_int, 0), status);
    try expectHistory(&store, pane, "new history");
}
