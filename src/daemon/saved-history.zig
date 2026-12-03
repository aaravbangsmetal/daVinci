//! Format and replay saved terminal history.
//!
//! `capture` asks the authority for styled VT without extras, so the saved
//! bytes carry text and SGR styles but never modes, palette or cursor state.
//! `restore` writes them into a freshly constructed terminal before the pane
//! owner starts the new shell.

const std = @import("std");
const terminal = @import("terminal");
const model = @import("model");
const persist = @import("persist");

pub const max_bytes = persist.history.max_bytes;

/// A styled row is usually larger than its text, so formatting can exceed the
/// saved limit while the plain fallback still fits. This bounds the fallback
/// attempt; the pane's scrollback limit is 10 MiB.
pub const fallback_max_bytes = 16 * 1024 * 1024;

pub const Error = terminal.Error || std.mem.Allocator.Error || error{LimitExceeded};

/// Returns owned styled text bounded to `max_bytes`. If styling does not fit,
/// fall back to unwrapped plain text and keep the newest complete lines.
/// Losing styles is preferable to losing history or splitting an escape.
pub fn capture(handle: *terminal.Authority, allocator: std.mem.Allocator) Error![]u8 {
    return handle.formatText(allocator, .{
        .format = .styled_vt,
        .max_bytes = max_bytes,
    }) catch |err| switch (err) {
        error.LimitExceeded => capturePlainTail(handle, allocator),
        else => |other| return other,
    };
}

fn capturePlainTail(handle: *terminal.Authority, allocator: std.mem.Allocator) Error![]u8 {
    const plain = handle.formatText(allocator, .{
        .format = .plain_unwrapped,
        .max_bytes = fallback_max_bytes,
    }) catch |err| switch (err) {
        error.LimitExceeded => return error.LimitExceeded,
        else => |other| return other,
    };
    defer allocator.free(plain);
    if (plain.len <= max_bytes) return allocator.dupe(u8, plain);
    return allocator.dupe(u8, lastLineTail(plain, max_bytes));
}

/// The newest `limit` bytes, advanced to the next line start when one exists
/// inside the window. Plain text has no escape sequences to split, but the
/// window may start inside a UTF-8 sequence.
pub fn lastLineTail(bytes: []const u8, limit: usize) []const u8 {
    if (bytes.len <= limit) return bytes;
    var start = bytes.len - limit;
    var at_line = false;
    if (std.mem.indexOfScalarPos(u8, bytes, start, '\n')) |newline| {
        if (newline + 1 < bytes.len) {
            start = newline + 1;
            at_line = true;
        }
    }
    if (!at_line) {
        while (start < bytes.len and bytes[start] & 0xc0 == 0x80) start += 1;
    }
    return bytes[start..];
}

/// Feed saved text into a terminal that has not run a program yet. The final
/// reset and newline keep the new shell's prompt uncolored and off the last
/// history row. The caller starts the shell after this returns.
pub fn restore(handle: *terminal.Authority, bytes: []const u8) Error!void {
    if (bytes.len == 0) return;
    try handle.write(bytes);
    try handle.write("\x1b[0m\r\n");
}

/// Convenience for the pane owner: save only a terminal pane in a window that
/// permits history. Browser panes and private windows are never captured.
pub fn savePane(
    store: *const persist.HistoryStore,
    allocator: std.mem.Allocator,
    handle: *terminal.Authority,
    pane: model.Id,
    policy: persist.HistoryPolicy,
) !void {
    if (!policy.allows()) {
        try store.delete(pane);
        return;
    }
    const bytes = try capture(handle, allocator);
    defer allocator.free(bytes);
    try store.save(pane, bytes);
}

/// Load and replay a pane's saved history, then release the bytes. A missing
/// or unreadable file leaves the fresh terminal untouched.
pub fn restorePane(
    store: *const persist.HistoryStore,
    allocator: std.mem.Allocator,
    handle: *terminal.Authority,
    pane: model.Id,
) !void {
    const bytes = store.load(allocator, pane) catch |err| switch (err) {
        error.InvalidHistory, error.UnsafeFile, error.AccessDenied, error.Io => return,
        else => |other| return other,
    } orelse return;
    defer allocator.free(bytes);
    try restore(handle, bytes);
}

const testing = std.testing;

const test_size: terminal.Size = .{ .grid = .{ .columns = 40, .rows = 12 } };
const test_limits: terminal.Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 10 * 1024 * 1024,
    .image_bytes = 64 * 1024 * 1024,
};

const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

fn newAuthority(allocator: std.mem.Allocator) !*terminal.Authority {
    var context: u8 = 0;
    return terminal.Authority.init(allocator, test_size, test_limits, .{
        .context = &context,
        .reply = NoCallbacks.reply,
        .effect = NoCallbacks.effect,
    });
}

test "tail keeps complete newest lines within the limit" {
    try testing.expectEqualStrings("abcdef", lastLineTail("abcdef", 6));
    try testing.expectEqualStrings("def\n", lastLineTail("abc\ndef\n", 5));
    try testing.expectEqualStrings("def\n", lastLineTail("abc\ndef\n", 4));
    try testing.expectEqualStrings("界", lastLineTail("a界", 3));
    try testing.expectEqualStrings("", lastLineTail("abc", 0));
}

test "a pane killed inside a full-screen program restores readable history and a sane prompt" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try persist.HistoryStore.open(testing.io, tmp.dir);
    defer store.deinit();
    const pane = model.Id.fromInt(0xabc);

    const old = try newAuthority(gpa);
    var old_alive = true;
    defer if (old_alive) old.deinit();
    // Enter the alternate screen and set modes a restored snapshot must not
    // carry into the next program.
    try old.write("\x1b[?1049h\x1b[?2004h\x1b[?1h\x1b[?25l\x1b[?1000h\x1b[?1006h");
    for (0..10) |row| {
        var line: [48]u8 = undefined;
        const text = try std.fmt.bufPrint(&line, "\x1b[1;32mHIST-ROW-{d:0>2}\x1b[0m detail line\r\n", .{row});
        try old.write(text);
    }
    try old.write("\x1b[11;1Hstill running");
    const captured = try capture(old, gpa);
    defer gpa.free(captured);

    try testing.expect(captured.len > 0);
    try testing.expect(std.mem.indexOf(u8, captured, "HIST-ROW-00") != null);
    try testing.expect(std.mem.indexOf(u8, captured, "HIST-ROW-09") != null);
    for ([_][]const u8{ "\x1b[?1049h", "\x1b[?2004h", "\x1b[?1h", "\x1b[?25l", "\x1b[?1000h", "\x1b[?1006h" }) |mode| {
        try testing.expect(std.mem.indexOf(u8, captured, mode) == null);
    }

    try store.save(pane, captured);
    old.deinit();
    old_alive = false;

    const fresh = try newAuthority(gpa);
    defer fresh.deinit();
    const loaded = (try store.load(gpa, pane)).?;
    defer gpa.free(loaded);
    try restore(fresh, loaded);
    try fresh.write("user@host ~ % ");

    const plain = try fresh.formatText(gpa, .{ .format = .plain_unwrapped, .max_bytes = 64 * 1024 });
    defer gpa.free(plain);
    try testing.expect(std.mem.indexOf(u8, plain, "HIST-ROW-00") != null);
    try testing.expect(std.mem.indexOf(u8, plain, "HIST-ROW-09") != null);
    const history_at = std.mem.lastIndexOf(u8, plain, "HIST-ROW-09") orelse return error.MissingHistory;
    const prompt_at = std.mem.lastIndexOf(u8, plain, "user@host ~ %") orelse return error.MissingPrompt;
    try testing.expect(history_at < prompt_at);
    try testing.expect(std.mem.endsWith(u8, plain, "user@host ~ %"));

    const cursor = try fresh.cursor();
    try testing.expectEqual(@as(u16, "user@host ~ % ".len), cursor.column);
}

test "private, disabled and browser-style saves leave no history behind" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try persist.HistoryStore.open(testing.io, tmp.dir);
    defer store.deinit();
    const pane = model.Id.fromInt(0xdef);

    const terminal_handle = try newAuthority(testing.allocator);
    defer terminal_handle.deinit();
    try terminal_handle.write("secret history");

    try savePane(&store, testing.allocator, terminal_handle, pane, .{ .window_private = true });
    try testing.expectEqual(@as(?[]u8, null), try store.load(testing.allocator, pane));

    try store.save(pane, "old");
    try savePane(&store, testing.allocator, terminal_handle, pane, .{ .global_enabled = false });
    try testing.expectEqual(@as(?[]u8, null), try store.load(testing.allocator, pane));
}

test "restore ignores corrupt history and leaves the terminal fresh" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try persist.HistoryStore.open(testing.io, tmp.dir);
    defer store.deinit();
    const pane = model.Id.fromInt(0x123);

    const handle = try newAuthority(gpa);
    defer handle.deinit();
    try store.save(pane, "");
    var name: [36]u8 = undefined;
    const hex = pane.toHex();
    @memcpy(name[0..32], &hex);
    @memcpy(name[32..], ".txt");
    var file = try store.dir.createFile(testing.io, &name, .{ .permissions = .fromMode(0o600) });
    {
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, "NOPE");
        try file.sync(testing.io);
    }
    try restorePane(&store, gpa, handle, pane);
    try handle.write("fresh");
    const plain = try handle.formatText(gpa, .{ .format = .plain, .max_bytes = 64 });
    defer gpa.free(plain);
    try testing.expectEqualStrings("fresh", plain);
}

test "the saved-history bound matches the shared protocol limit" {
    try testing.expectEqual(@import("protocol").limits.saved_history_per_pane_max, max_bytes);
}

test "a failed privacy delete is reported instead of hidden" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store = try persist.HistoryStore.open(testing.io, tmp.dir);
    defer store.deinit();
    const pane = model.Id.fromInt(0xf00);

    var name: [36]u8 = undefined;
    const hex = pane.toHex();
    @memcpy(name[0..32], &hex);
    @memcpy(name[32..], ".txt");
    try store.dir.createDir(testing.io, &name, .fromMode(0o700));
    defer store.dir.deleteTree(testing.io, &name) catch {};

    const handle = try newAuthority(testing.allocator);
    defer handle.deinit();
    var failed = false;
    savePane(&store, testing.allocator, handle, pane, .{ .window_private = true }) catch {
        failed = true;
    };
    try testing.expect(failed);
}

const CaptureExercise = struct {
    handle: *terminal.Authority,

    fn run(allocator: std.mem.Allocator, self: @This()) !void {
        const bytes = try capture(self.handle, allocator);
        allocator.free(bytes);
    }
};

test "capture releases every allocation failure and keeps the terminal usable" {
    const gpa = testing.allocator;
    const handle = try newAuthority(gpa);
    defer handle.deinit();
    for (0..20) |row| {
        var line: [48]u8 = undefined;
        try handle.write(try std.fmt.bufPrint(&line, "row-{d:0>2} colored text\r\n", .{row}));
    }

    try testing.checkAllAllocationFailures(gpa, CaptureExercise.run, .{CaptureExercise{ .handle = handle }});

    try handle.write("after failure");
    const plain = try handle.formatText(gpa, .{ .format = .plain, .max_bytes = 64 * 1024 });
    defer gpa.free(plain);
    try testing.expect(std.mem.indexOf(u8, plain, "after failure") != null);
}
