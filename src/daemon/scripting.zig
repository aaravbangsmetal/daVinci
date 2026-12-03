//! Scripting operations on one authoritative pane.
//!
//! `pane.send`, `pane.read` and `pane.wait` are control-level operations. This
//! module owns their semantics so the service only resolves a pane, runs one
//! call in the owner turn and formats the documented result. Reads return
//! bounded plain text; waits are re-evaluated on output, prompt and exit
//! events without polling or sleeping on the daemon thread.

const std = @import("std");
const terminal = @import("terminal");

pub const Source = enum { screen, history };
pub const WaitKind = enum { exit, text, prompt };

/// The JSON and frame ceilings bound one read. Keeping the default below the
/// control payload limit leaves room for escaping and the response envelope.
pub const default_read_bytes: usize = 128 * 1024;

pub const Error = error{
    EmptyWaitText,
    InvalidRange,
    TextTooLarge,
} || terminal.Error || std.mem.Allocator.Error;

pub const KeyEvent = struct {
    action: u8,
    key: u32,
    mods: u16,
    consumed_mods: u16,
    unshifted: u32 = 0,
    text: []const u8 = "",
};

pub const ExitKind = enum { exit, signal };
pub const Exit = struct {
    kind: ExitKind,
    code: i32,
};

pub const Send = union(enum) {
    text: []const u8,
    key: KeyEvent,
};

/// The pane operations scripting needs. P5.3 supplies the authority and
/// enqueue callbacks; a test can supply a terminal directly.
pub const Target = struct {
    context: *anyopaque,
    authority: *terminal.Authority,
    columns: u16,
    rows: u16,
    sendText: *const fn (context: *anyopaque, bytes: []const u8) anyerror!void,
    sendKey: *const fn (context: *anyopaque, event: KeyEvent) anyerror!void,
    /// Null until the pane's child has exited. The value never changes back.
    exitStatus: *const fn (context: *anyopaque) ?Exit,
    /// Monotonic count of semantic prompt starts for this pane.
    promptCount: *const fn (context: *anyopaque) u64,

    pub fn send(self: Target, value: Send) !void {
        switch (value) {
            .text => |text| try self.sendText(self.context, text),
            .key => |event| try self.sendKey(self.context, event),
        }
    }
};

pub const ReadResult = struct {
    text: []u8,
    truncated: bool,

    pub fn deinit(self: ReadResult, allocator: std.mem.Allocator) void {
        allocator.free(self.text);
    }
};

/// Read plain-unwrapped text from the visible screen or from scrollback.
/// `limit_bytes` caps the returned UTF-8 bytes; the daemon still bounds its
/// own formatting work with `default_read_bytes`.
pub fn read(
    allocator: std.mem.Allocator,
    target: Target,
    source: Source,
    limit_bytes: ?u32,
) Error!ReadResult {
    const scrollback = try target.authority.scrollbackRows();
    const total = scrollback + target.rows;
    if (scrollback > std.math.maxInt(u32) or total > std.math.maxInt(u32))
        return error.InvalidRange;

    const range = switch (source) {
        .screen => Range{
            .start = @intCast(scrollback),
            .end = @intCast(total),
        },
        .history => Range{
            .start = 0,
            .end = @intCast(scrollback),
        },
    };
    if (range.start >= range.end) return .{ .text = try allocator.alloc(u8, 0), .truncated = false };

    var truncated = false;
    var text = formatRows(allocator, target, range) catch |err| switch (err) {
        error.LimitExceeded => blk: {
            truncated = true;
            break :blk try newestRows(allocator, target, range);
        },
        else => return err,
    };
    errdefer allocator.free(text);

    if (limit_bytes) |limit| {
        if (text.len > @as(usize, limit)) {
            const clipped = clipUtf8(text, @intCast(limit));
            if (clipped != text.len) {
                text = try allocator.realloc(text, clipped);
                truncated = true;
            }
        }
    }
    return .{ .text = text, .truncated = truncated };
}

const Range = struct {
    start: u32,
    end: u32,
};

fn formatRows(allocator: std.mem.Allocator, target: Target, range: Range) Error![]u8 {
    return target.authority.formatText(allocator, .{
        .format = .plain_unwrapped,
        .max_bytes = default_read_bytes,
        .range = .{
            .start = .{ .column = 0, .row = range.start },
            .end = .{ .column = target.columns - 1, .row = range.end - 1 },
        },
    });
}

/// The whole selected range did not fit. Binary search the oldest row that
/// still fits so the caller sees the newest complete rows, not a torn byte.
fn newestRows(allocator: std.mem.Allocator, target: Target, range: Range) Error![]u8 {
    var low = range.start;
    var high = range.end;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const candidate = Range{ .start = middle, .end = range.end };
        if (formatRows(allocator, target, candidate)) |bytes| {
            allocator.free(bytes);
            high = middle;
        } else |err| switch (err) {
            error.LimitExceeded => low = middle + 1,
            else => return err,
        }
    }
    if (low >= range.end) return error.TextTooLarge;
    return formatRows(allocator, target, .{ .start = low, .end = range.end });
}

/// Clip at a UTF-8 code point boundary so the JSON text stays valid.
fn clipUtf8(bytes: []const u8, limit: usize) usize {
    var end = @min(limit, bytes.len);
    if (end == bytes.len) return end;
    while (end > 0 and (bytes[end] & 0xc0) == 0x80) end -= 1;
    return end;
}

pub const WaitStatus = union(enum) {
    pending,
    matched: ?Exit,
    timed_out,
};

pub const Wait = struct {
    allocator: std.mem.Allocator,
    kind: WaitKind,
    text: ?[]u8 = null,
    deadline_ms: u64,
    baseline_prompt: u64,

    pub fn init(
        allocator: std.mem.Allocator,
        target: Target,
        kind: WaitKind,
        text: ?[]const u8,
        timeout_ms: u32,
        now_ms: u64,
    ) Error!Wait {
        if (kind == .text and (text == null or text.?.len == 0)) return error.EmptyWaitText;
        const owned = if (kind == .text) try allocator.dupe(u8, text.?) else null;
        return .{
            .allocator = allocator,
            .kind = kind,
            .text = owned,
            .deadline_ms = now_ms + @as(u64, timeout_ms),
            .baseline_prompt = target.promptCount(target.context),
        };
    }

    pub fn deinit(self: *Wait) void {
        if (self.text) |text| self.allocator.free(text);
        self.* = undefined;
    }

    /// Check once. `timeout_ms` zero means this is the only check.
    pub fn evaluate(self: *const Wait, allocator: std.mem.Allocator, target: Target, now_ms: u64) Error!WaitStatus {
        switch (self.kind) {
            .exit => if (target.exitStatus(target.context)) |status| return .{ .matched = status },
            .prompt => if (target.promptCount(target.context) > self.baseline_prompt) return .{ .matched = null },
            .text => if (try contains(allocator, target, self.text.?)) return .{ .matched = null },
        }
        if (now_ms >= self.deadline_ms) return .timed_out;
        return .pending;
    }
};

/// Search the visible screen and recent scrollback as one plain text block.
fn contains(allocator: std.mem.Allocator, target: Target, needle: []const u8) Error!bool {
    const scrollback = try target.authority.scrollbackRows();
    const total = scrollback + target.rows;
    if (total == 0) return false;
    if (total > std.math.maxInt(u32)) return error.InvalidRange;
    const range = Range{ .start = 0, .end = @intCast(total) };
    const text = formatRows(allocator, target, range) catch |err| switch (err) {
        error.LimitExceeded => newestRows(allocator, target, range) catch |last| switch (last) {
            // A single row that cannot fit still cannot contain a complete
            // match worth reporting; leave the wait pending instead of failing.
            error.TextTooLarge => return false,
            else => return last,
        },
        else => return err,
    };
    defer allocator.free(text);
    return std.mem.indexOf(u8, text, needle) != null;
}

pub fn readSource(text: []const u8) ?Source {
    return std.meta.stringToEnum(Source, text);
}

pub fn waitKind(text: []const u8) ?WaitKind {
    return std.meta.stringToEnum(WaitKind, text);
}

/// Encode the daemon result object for `pane.read`.
pub fn encodeRead(
    allocator: std.mem.Allocator,
    result: ReadResult,
) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, .{
        .text = result.text,
        .truncated = result.truncated,
    }, .{});
}

/// Encode the daemon result object for `pane.wait`.
pub fn encodeWait(allocator: std.mem.Allocator, matched: bool, status: ?Exit) ![]u8 {
    const Wire = struct {
        matched: bool,
        exit: ?ExitJson = null,

        const ExitJson = struct {
            kind: []const u8,
            code: i32,
        };
    };
    return std.json.Stringify.valueAlloc(allocator, Wire{
        .matched = matched,
        .exit = if (status) |value| .{ .kind = @tagName(value.kind), .code = value.code } else null,
    }, .{ .emit_null_optional_fields = false });
}

const testing = std.testing;
var sink: u8 = 0;

const Fixture = struct {
    authority: *terminal.Authority,
    sent: std.ArrayList(u8) = .empty,
    keys: usize = 0,
    exit_status: ?Exit = null,
    prompts: u64 = 0,

    fn init() !Fixture {
        const authority = try terminal.Authority.init(testing.allocator, .{
            .grid = .{ .columns = 20, .rows = 3 },
        }, .{
            .continuation_bytes = 64 * 1024,
            .scrollback_bytes = 64 * 1024,
            .image_bytes = 0,
        }, .{ .context = &sink, .reply = discard, .effect = discardEffect });
        return .{ .authority = authority };
    }

    fn deinit(self: *Fixture) void {
        self.authority.deinit();
        self.sent.deinit(testing.allocator);
        self.* = undefined;
    }

    fn target(self: *Fixture) Target {
        return .{
            .context = self,
            .authority = self.authority,
            .columns = 20,
            .rows = 3,
            .sendText = sendText,
            .sendKey = sendKey,
            .exitStatus = exitStatus,
            .promptCount = promptCount,
        };
    }
};

fn discard(_: *anyopaque, _: []const u8) void {}
fn discardEffect(_: *anyopaque, _: terminal.Effect) void {}

fn sendText(context: *anyopaque, bytes: []const u8) anyerror!void {
    const self: *Fixture = @ptrCast(@alignCast(context));
    try self.sent.appendSlice(testing.allocator, bytes);
}

fn sendKey(context: *anyopaque, _: KeyEvent) anyerror!void {
    const self: *Fixture = @ptrCast(@alignCast(context));
    self.keys += 1;
}

fn exitStatus(context: *anyopaque) ?Exit {
    const self: *Fixture = @ptrCast(@alignCast(context));
    return self.exit_status;
}

fn promptCount(context: *anyopaque) u64 {
    const self: *Fixture = @ptrCast(@alignCast(context));
    return self.prompts;
}

test "read separates visible screen from scrollback" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    try fixture.authority.write("one\r\ntwo\r\nthree\r\nfour\r\nfive");

    const screen = try read(testing.allocator, fixture.target(), .screen, null);
    defer screen.deinit(testing.allocator);
    try testing.expectEqualStrings("three\nfour\nfive", screen.text);
    try testing.expect(!screen.truncated);

    const history = try read(testing.allocator, fixture.target(), .history, null);
    defer history.deinit(testing.allocator);
    try testing.expect(std.mem.startsWith(u8, history.text, "one\ntwo"));
    try testing.expect(!history.truncated);
}

test "read clips on a UTF-8 boundary and reports truncation" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    try fixture.authority.write("界界界");

    const result = try read(testing.allocator, fixture.target(), .screen, 4);
    defer result.deinit(testing.allocator);
    try testing.expectEqualStrings("界", result.text);
    try testing.expect(result.truncated);
}

test "send forwards text or a key through separate paths" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    const target = fixture.target();

    try target.send(.{ .text = "ls\r" });
    try target.send(.{ .key = .{ .action = 1, .key = 58, .mods = 0, .consumed_mods = 0 } });
    try testing.expectEqualStrings("ls\r", fixture.sent.items);
    try testing.expectEqual(@as(usize, 1), fixture.keys);
}

test "exit waits match immediately, time out, or stay pending" {
    var fixture = try Fixture.init();
    defer fixture.deinit();

    fixture.exit_status = .{ .kind = .signal, .code = 15 };
    var matched = try Wait.init(testing.allocator, fixture.target(), .exit, null, 0, 100);
    defer matched.deinit();
    const status = try matched.evaluate(testing.allocator, fixture.target(), 100);
    try testing.expectEqual(ExitKind.signal, status.matched.?.kind);

    fixture.exit_status = null;
    var pending = try Wait.init(testing.allocator, fixture.target(), .exit, null, 50, 100);
    defer pending.deinit();
    try testing.expect(std.meta.activeTag(try pending.evaluate(testing.allocator, fixture.target(), 100)) == .pending);
    try testing.expect(std.meta.activeTag(try pending.evaluate(testing.allocator, fixture.target(), 150)) == .timed_out);
}

test "text waits see new output and reject empty needles" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    var wait = try Wait.init(testing.allocator, fixture.target(), .text, "ready", 100, 0);
    defer wait.deinit();

    try testing.expect(std.meta.activeTag(try wait.evaluate(testing.allocator, fixture.target(), 0)) == .pending);
    try fixture.authority.write("not yet\r\n");
    try testing.expect(std.meta.activeTag(try wait.evaluate(testing.allocator, fixture.target(), 10)) == .pending);
    try fixture.authority.write("ready now");
    try testing.expect(std.meta.activeTag(try wait.evaluate(testing.allocator, fixture.target(), 20)) == .matched);

    try testing.expectError(error.EmptyWaitText, Wait.init(testing.allocator, fixture.target(), .text, "", 100, 0));
}

test "prompt waits use the counter captured at start" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    var wait = try Wait.init(testing.allocator, fixture.target(), .prompt, null, 100, 0);
    defer wait.deinit();
    try testing.expect(std.meta.activeTag(try wait.evaluate(testing.allocator, fixture.target(), 0)) == .pending);
    fixture.prompts += 1;
    const status = try wait.evaluate(testing.allocator, fixture.target(), 10);
    try testing.expect(std.meta.activeTag(status) == .matched);
    try testing.expect(status.matched == null);
}

test "read releases memory at every allocation failure" {
    const Run = struct {
        fn call(allocator: std.mem.Allocator, fixture: *Fixture) !void {
            const result = try read(allocator, fixture.target(), .screen, null);
            result.deinit(allocator);
        }
    };
    var fixture = try Fixture.init();
    defer fixture.deinit();
    try fixture.authority.write("text");
    try testing.checkAllAllocationFailures(testing.allocator, Run.call, .{&fixture});
}
