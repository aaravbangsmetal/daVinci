const std = @import("std");
const store_mod = @import("store.zig");
const fixtures = @import("test-fixtures.zig");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Store = store_mod.Store;

extern "c" fn mkfifoat(dir_fd: c_int, path: [*:0]const u8, mode: std.c.mode_t) c_int;

fn writeMode(dir: std.Io.Dir, name: []const u8, data: []const u8, mode: std.c.mode_t) !void {
    var file = try dir.createFile(testing.io, name, .{
        .permissions = .fromMode(mode),
        .truncate = true,
    });
    defer file.close(testing.io);
    try file.writeStreamingAll(testing.io, data);
}

fn readFile(gpa: Allocator, dir: std.Io.Dir, name: []const u8) ![]u8 {
    return dir.readFileAlloc(testing.io, name, gpa, .limited(store_mod.max_file_bytes + 1));
}

fn absent(dir: std.Io.Dir, name: []const u8) !void {
    try testing.expectError(error.FileNotFound, dir.statFile(testing.io, name, .{}));
}

test "save writes one 0600 regular file and load restores it" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try store.save(json);

    const stat = try tmp.dir.statFile(testing.io, "state.json", .{});
    try testing.expectEqual(std.Io.File.Kind.file, stat.kind);
    try testing.expectEqual(@as(std.c.mode_t, 0o600), stat.permissions.toMode() & 0o777);
    try testing.expectEqual(@as(std.Io.File.NLink, 1), stat.nlink);
    try absent(tmp.dir, "state.json.tmp");

    var prng = std.Random.DefaultPrng.init(1);
    const outcome = try store.load(gpa, prng.random());
    try testing.expect(outcome == .loaded);
    var restored = outcome.loaded;
    defer restored.state.deinit();
    try testing.expectEqualStrings("NEW_TITLE", restored.state.windows.items[0].title);
}

test "Store.open uses an absolute directory path" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(testing.io, &buffer);

    var store = try Store.open(testing.io, buffer[0..len]);
    defer store.deinit();
    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try store.save(json);
    var prng = std.Random.DefaultPrng.init(1);
    const outcome = try store.load(gpa, prng.random());
    try testing.expect(outcome == .loaded);
    var restored = outcome.loaded;
    defer restored.state.deinit();
    try testing.expectEqualStrings("NEW_TITLE", restored.state.windows.items[0].title);
}

test "a missing state file is not an error" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);
    var prng = std.Random.DefaultPrng.init(1);
    const outcome = try store.load(gpa, prng.random());
    try testing.expect(outcome == .missing);
}

test "an unsafe mode is rejected and the file is unchanged" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try writeMode(tmp.dir, "state.json", json, 0o644);
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.UnsafeFile, store.load(gpa, prng.random()));

    const after = try readFile(gpa, tmp.dir, "state.json");
    defer gpa.free(after);
    try testing.expectEqualStrings(json, after);
}

test "a hard link is rejected" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try writeMode(tmp.dir, "state.json", json, 0o600);
    try tmp.dir.hardLink("state.json", tmp.dir, "state.json.link", testing.io, .{});
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.UnsafeFile, store.load(gpa, prng.random()));
}

test "a symlink is rejected without following it" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try writeMode(tmp.dir, "target", json, 0o600);
    try tmp.dir.symLink(testing.io, "target", "state.json", .{});
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.UnsafeFile, store.load(gpa, prng.random()));
}

test "a directory is rejected" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);
    try tmp.dir.createDir(testing.io, "state.json", .fromMode(0o700));
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.UnsafeFile, store.load(gpa, prng.random()));
}

test "a FIFO is rejected without blocking" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);
    try testing.expectEqual(@as(c_int, 0), mkfifoat(tmp.dir.handle, "state.json", 0o600));
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.UnsafeFile, store.load(gpa, prng.random()));
}

test "corrupt state is quarantined and a second corruption is numbered" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);
    var prng = std.Random.DefaultPrng.init(1);

    try writeMode(tmp.dir, "state.json", "{ not json", 0o600);
    const first = try store.load(gpa, prng.random());
    try testing.expect(first == .quarantined);
    try absent(tmp.dir, "state.json");
    const moved = try readFile(gpa, tmp.dir, "state.json.corrupt");
    defer gpa.free(moved);
    try testing.expectEqualStrings("{ not json", moved);

    try writeMode(tmp.dir, "state.json", "[]", 0o600);
    const second = try store.load(gpa, prng.random());
    try testing.expect(second == .quarantined);
    try absent(tmp.dir, "state.json");
    const moved2 = try readFile(gpa, tmp.dir, "state.json.corrupt.1");
    defer gpa.free(moved2);
    try testing.expectEqualStrings("[]", moved2);

    const kept = try readFile(gpa, tmp.dir, "state.json.corrupt");
    defer gpa.free(kept);
    try testing.expectEqualStrings("{ not json", kept);
}

test "an unsupported version is reported and preserved" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const json = try fixtures.withVersion(gpa, "99");
    defer gpa.free(json);
    try writeMode(tmp.dir, "state.json", json, 0o600);
    var prng = std.Random.DefaultPrng.init(1);
    try testing.expectError(error.UnsupportedVersion, store.load(gpa, prng.random()));

    const after = try readFile(gpa, tmp.dir, "state.json");
    defer gpa.free(after);
    try testing.expectEqualStrings(json, after);
    try absent(tmp.dir, "state.json.corrupt");
}

test "save rejects a snapshot over the file size limit" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);
    const huge = try gpa.alloc(u8, store_mod.max_file_bytes + 1);
    defer gpa.free(huge);
    try testing.expectError(error.TooLarge, store.save(huge));
    try absent(tmp.dir, "state.json");
    try absent(tmp.dir, "state.json.tmp");
}

test "load ignores a leftover temporary file" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try writeMode(tmp.dir, "state.json", json, 0o600);
    try writeMode(tmp.dir, "state.json.tmp", "leftover", 0o600);

    var prng = std.Random.DefaultPrng.init(1);
    const outcome = try store.load(gpa, prng.random());
    try testing.expect(outcome == .loaded);
    var restored = outcome.loaded;
    defer restored.state.deinit();
    try testing.expectEqualStrings("NEW_TITLE", restored.state.windows.items[0].title);
}

test "save removes a leftover temporary file" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);

    try writeMode(tmp.dir, "state.json.tmp", "leftover", 0o600);
    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try store.save(json);
    try absent(tmp.dir, "state.json.tmp");

    var prng = std.Random.DefaultPrng.init(1);
    const outcome = try store.load(gpa, prng.random());
    try testing.expect(outcome == .loaded);
    var restored = outcome.loaded;
    defer restored.state.deinit();
    try testing.expectEqualStrings("NEW_TITLE", restored.state.windows.items[0].title);
}

const fault = @import("fault.zig");

fn expectLoadedTitle(gpa: Allocator, store: *const Store, want: []const u8) !void {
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

fn expectedFaultError(kind: fault.Kind) anyerror {
    return switch (kind) {
        .io => error.Io,
        .disk_full => error.NoSpaceLeft,
        .access_denied => error.AccessDenied,
    };
}

// A store does not write history's separate header and body, so its step set
// is smaller than the shared fault point list.
const store_points = [_]fault.Point{ .create_temp, .write, .sync_file, .rename, .sync_dir };

test "an injected replacement save keeps one complete layout" {
    const gpa = testing.allocator;
    for (store_points) |point| {
        for (fault.all_kinds) |kind| {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            var store = Store.init(testing.io, tmp.dir);

            const old = try fixtures.withTitle(gpa, "OLD_TITLE");
            defer gpa.free(old);
            const new = try fixtures.withTitle(gpa, "NEW_TITLE");
            defer gpa.free(new);
            const third = try fixtures.withTitle(gpa, "THIRD_TITLE");
            defer gpa.free(third);
            try store.save(old);

            store.fault = .{ .point = point, .kind = kind };
            try testing.expectError(expectedFaultError(kind), store.save(new));
            store.fault = null;

            // Before rename the previous file is still the only complete one.
            // After the rename the new file is already complete.
            try expectLoadedTitle(gpa, &store, if (point == .sync_dir) "NEW_TITLE" else "OLD_TITLE");

            // A later save recovers and leaves no temporary file behind.
            try store.save(third);
            try expectLoadedTitle(gpa, &store, "THIRD_TITLE");
            try absent(tmp.dir, "state.json.tmp");
        }
    }
}

test "an injected first save never leaves a partial layout" {
    const gpa = testing.allocator;
    for (store_points) |point| {
        for (fault.all_kinds) |kind| {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            var store = Store.init(testing.io, tmp.dir);

            const new = try fixtures.withTitle(gpa, "NEW_TITLE");
            defer gpa.free(new);
            store.fault = .{ .point = point, .kind = kind };
            try testing.expectError(expectedFaultError(kind), store.save(new));
            store.fault = null;

            var prng = std.Random.DefaultPrng.init(1);
            const outcome = try store.load(gpa, prng.random());
            if (point == .sync_dir) {
                switch (outcome) {
                    .loaded => |restored| {
                        var owned = restored;
                        defer owned.state.deinit();
                        try testing.expectEqualStrings("NEW_TITLE", owned.state.windows.items[0].title);
                    },
                    else => return error.TestExpectedLoadedState,
                }
            } else {
                try testing.expect(outcome == .missing);
            }

            const third = try fixtures.withTitle(gpa, "THIRD_TITLE");
            defer gpa.free(third);
            try store.save(third);
            try expectLoadedTitle(gpa, &store, "THIRD_TITLE");
        }
    }
}

const LoadExercise = struct {
    store: *const Store,

    fn run(allocator: Allocator, self: @This()) !void {
        var prng = std.Random.DefaultPrng.init(1);
        const outcome = try self.store.load(allocator, prng.random());
        switch (outcome) {
            .loaded => |restored| {
                var owned = restored;
                owned.state.deinit();
            },
            else => {},
        }
    }
};

test "load releases every allocation failure and leaves the file alone" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);
    const json = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(json);
    try store.save(json);

    try testing.checkAllAllocationFailures(testing.allocator, LoadExercise.run, .{LoadExercise{ .store = &store }});

    const after = try readFile(gpa, tmp.dir, "state.json");
    defer gpa.free(after);
    try testing.expectEqualStrings(json, after);
}

extern "c" fn fork() std.c.pid_t;

test "descriptor exhaustion fails the save without touching the previous layout" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = Store.init(testing.io, tmp.dir);
    const old = try fixtures.withTitle(gpa, "OLD_TITLE");
    defer gpa.free(old);
    const new = try fixtures.withTitle(gpa, "NEW_TITLE");
    defer gpa.free(new);
    try store.save(old);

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

        // No descriptor left: the atomic replacement must fail cleanly.
        if (store.save(new)) |_| std.c._exit(4) else |_| {}

        for (held[0..count]) |fd| _ = std.c.close(fd);
        lim.cur = original;
        if (std.c.setrlimit(.NOFILE, &lim) != 0) std.c._exit(5);
        store.save(new) catch std.c._exit(6);
        std.c._exit(0);
    }
    if (pid < 0) return error.ForkFailed;
    var status: c_int = 0;
    if (std.c.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    try testing.expectEqual(@as(c_int, 0), status);
    try expectLoadedTitle(gpa, &store, "NEW_TITLE");
}
