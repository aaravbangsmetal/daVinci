//! The only Zig wrapper around libghostty-vt. A terminal and its callbacks
//! are used on one thread. Owners serialize write, resize, and reset.
const std = @import("std");
const c = @import("engine_c");
const EngineAllocator = @import("engine-allocator.zig").EngineAllocator;
const effect_callbacks = @import("effect-callbacks.zig");

pub const module_name = "terminal";

/// Authority-only effect staging. A Mirror has no queue, no drain and no
/// effect constructor, so it cannot reply or perform a side effect.
pub const Effects = @import("effects.zig");

pub const Error = error{
    OutOfMemory,
    InvalidValue,
    OutOfSpace,
    NoValue,
    InputOutput,
    LimitExceeded,
    Rejected,
    Unsupported,
    UnexpectedEngineResult,
    ProcessingFailed,
    TerminalFailed,
    ReentrantCall,
};

const text = @import("text.zig");
pub const TextFormat = text.Format;
pub const TextRange = text.Range;
pub const TextOptions = text.Options;

pub const GridSize = struct {
    columns: u16,
    rows: u16,

    fn validate(self: GridSize) Error!void {
        if (self.columns == 0 or self.rows == 0) return error.InvalidValue;
    }
};

pub const Size = struct {
    grid: GridSize,
    cell_width_px: u32 = 0,
    cell_height_px: u32 = 0,

    fn validate(self: Size) Error!void {
        try self.grid.validate();
        // The engine stores each full pixel dimension in a uint32_t.
        if (self.cell_width_px > std.math.maxInt(u32) / @as(u32, self.grid.columns) or
            self.cell_height_px > std.math.maxInt(u32) / @as(u32, self.grid.rows))
            return error.InvalidValue;
    }
};

/// Clients and the daemon supply the same policy limits.
/// image_bytes bounds retained image data across both screens.
pub const Limits = struct {
    continuation_bytes: usize,
    scrollback_bytes: usize,
    image_bytes: u64,
};

pub const Cursor = struct {
    column: u16,
    row: u16,
};

pub const Effect = enum { bell };

/// Sinks run synchronously during mutation. Copy the reply bytes into an
/// owned, bounded queue before returning. Never block or destroy a terminal
/// inside a sink. The context must outlive the authority.
pub const Callbacks = struct {
    context: *anyopaque,
    reply: *const fn (*anyopaque, []const u8) void,
    effect: *const fn (*anyopaque, Effect) void,
};

pub const Authority = opaque {
    pub fn init(allocator: std.mem.Allocator, size: Size, limits: Limits, callbacks: Callbacks) Error!*Authority {
        const core = try Core.init(allocator, size, limits);
        errdefer core.deinit();
        core.callbacks = callbacks;
        try core.set(c.GHOSTTY_TERMINAL_OPT_USERDATA, core);
        try core.set(c.GHOSTTY_TERMINAL_OPT_WRITE_PTY, @ptrCast(&forwardReply));
        try core.set(c.GHOSTTY_TERMINAL_OPT_BELL, @ptrCast(&forwardBell));
        return @ptrCast(core);
    }

    /// Queue every engine effect instead of forwarding it synchronously.
    /// Callbacks only copy bytes into `queue`; the owner drains it after
    /// `write` returns and never from inside the engine.
    pub fn initQueued(allocator: std.mem.Allocator, size: Size, limits: Limits, queue: *Effects.Queue) Error!*Authority {
        const core = try Core.init(allocator, size, limits);
        errdefer core.deinit();
        core.queue = queue;
        try check(effect_callbacks.install(core.terminal, queue));
        if (core.allocator.allocation_failed) return error.OutOfMemory;
        return @ptrCast(core);
    }

    /// Address later clipboard writes to the active live view.
    pub fn setActiveView(handle: *Authority, view: ?Effects.ViewToken) void {
        if (coreFromHandle(handle).queue) |queue| queue.setActiveView(view);
    }

    /// Deliver staged replies and effects in engine order. Sinks run after
    /// the engine returns, and this call rejects re-entry from a sink.
    pub fn drain(handle: *Authority, sinks: Effects.Sinks) Error!Effects.Drain {
        const core = coreFromHandle(handle);
        if (core.mutating) return error.ReentrantCall;
        const queue = core.queue orelse return .{
            .reply_overflow = false,
            .dropped_effects = 0,
            .render_held = false,
        };
        core.mutating = true;
        defer core.mutating = false;
        return queue.drain(sinks);
    }

    const operations = Operations(Authority);
    pub const deinit = operations.deinit;
    pub const write = operations.write;
    pub const resize = operations.resize;
    pub const reset = operations.reset;
    pub const cursor = operations.cursor;
    pub const formatText = operations.formatText;
};

pub const Mirror = opaque {
    pub fn init(allocator: std.mem.Allocator, size: Size, limits: Limits) Error!*Mirror {
        return @ptrCast(try Core.init(allocator, size, limits));
    }

    const operations = Operations(Mirror);
    pub const deinit = operations.deinit;
    pub const write = operations.write;
    pub const resize = operations.resize;
    pub const reset = operations.reset;
    pub const cursor = operations.cursor;
    pub const formatText = operations.formatText;
};

fn Operations(comptime Handle: type) type {
    return struct {
        fn deinit(handle: *Handle) void {
            coreFromHandle(handle).deinit();
        }

        /// A processing failure may leave input partially applied. Dispose
        /// of the terminal rather than retrying an uncertain byte stream.
        fn write(handle: *Handle, bytes: []const u8) Error!void {
            const core = coreFromHandle(handle);
            try core.beginMutation();
            defer core.mutating = false;
            c.ghostty_terminal_vt_write(core.terminal, bytes.ptr, bytes.len);
            try core.checkMutation({});
        }

        fn resize(handle: *Handle, size: Size) Error!void {
            return coreFromHandle(handle).resize(size);
        }

        fn reset(handle: *Handle) Error!void {
            const core = coreFromHandle(handle);
            try core.beginMutation();
            defer core.mutating = false;
            c.ghostty_terminal_reset(core.terminal);
            try core.checkMutation({});
        }

        fn cursor(handle: *const Handle) Error!Cursor {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            return .{
                .column = try core.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_X),
                .row = try core.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_Y),
            };
        }

        /// Return caller-owned text from the current screen. The terminal remains usable
        /// after formatting errors. Serialize this call with terminal mutations.
        fn formatText(handle: *const Handle, allocator: std.mem.Allocator, options: TextOptions) Error![]u8 {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            return text.format(core.terminal, allocator, options, check);
        }
    };
}

const Core = struct {
    allocator: EngineAllocator,
    terminal: c.GhosttyTerminal = null,
    callbacks: ?Callbacks = null,
    queue: ?*Effects.Queue = null,
    mutating: bool = false,
    failed: bool = false,

    fn init(allocator: std.mem.Allocator, size: Size, limits: Limits) Error!*Core {
        try size.validate();
        if (limits.continuation_bytes == 0 or limits.scrollback_bytes == std.math.maxInt(usize))
            return error.InvalidValue;

        const self = try allocator.create(Core);
        self.* = .{ .allocator = undefined };
        self.allocator.init(allocator);
        errdefer self.deinit();

        try check(c.ghostty_terminal_new(&self.allocator.interface, &self.terminal, size.grid.columns, size.grid.rows));
        if (self.terminal == null) return error.UnexpectedEngineResult;
        try self.set(c.GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &limits.continuation_bytes);
        try self.set(c.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &limits.scrollback_bytes);

        // Each screen owns image storage. Split the pane budget so retaining
        // both screens cannot double it.
        const per_screen_image_bytes = limits.image_bytes / 2;
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &per_screen_image_bytes);
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_FILE, null);
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_TEMP_FILE, null);
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_SHARED_MEM, null);
        try self.resize(size);
        return self;
    }

    fn deinit(self: *Core) void {
        std.debug.assert(!self.mutating);
        const backing = self.allocator.backing;
        c.ghostty_terminal_free(self.terminal);
        backing.destroy(self);
    }

    fn resize(self: *Core, size: Size) Error!void {
        try size.validate();
        try self.beginMutation();
        defer self.mutating = false;
        try self.checkMutation(check(c.ghostty_terminal_resize(
            self.terminal,
            size.grid.columns,
            size.grid.rows,
            size.cell_width_px,
            size.cell_height_px,
        )));
    }

    fn checkAccessible(self: *const Core) Error!void {
        if (self.mutating) return error.ReentrantCall;
        if (self.failed) return error.TerminalFailed;
    }

    fn beginMutation(self: *Core) Error!void {
        try self.checkAccessible();
        self.mutating = true;
        self.allocator.allocation_failed = false;
    }

    fn checkMutation(self: *Core, result: Error!void) Error!void {
        errdefer self.failed = true;
        try result;
        if (self.allocator.allocation_failed) return error.OutOfMemory;
        if (try self.get(bool, c.GHOSTTY_TERMINAL_DATA_VT_PROCESSING_ERROR)) return error.ProcessingFailed;
    }

    fn set(self: *Core, option: c.GhosttyTerminalOption, value: ?*const anyopaque) Error!void {
        try check(c.ghostty_terminal_set(self.terminal, option, value));
    }

    fn get(self: *const Core, comptime T: type, data: c.GhosttyTerminalData) Error!T {
        var result: T = undefined;
        try check(c.ghostty_terminal_get(self.terminal, data, @ptrCast(&result)));
        return result;
    }
};

fn coreFromHandle(handle: anytype) if (@typeInfo(@TypeOf(handle)).pointer.attrs.@"const") *const Core else *Core {
    return @ptrCast(@alignCast(handle));
}

fn forwardReply(_: c.GhosttyTerminal, ctx: ?*anyopaque, bytes: [*c]const u8, len: usize) callconv(.c) void {
    const core: *Core = @ptrCast(@alignCast(ctx orelse return));
    const callbacks = core.callbacks orelse return;
    if (len != 0 and bytes != null) callbacks.reply(callbacks.context, bytes[0..len]);
}

fn forwardBell(_: c.GhosttyTerminal, ctx: ?*anyopaque) callconv(.c) void {
    const core: *Core = @ptrCast(@alignCast(ctx orelse return));
    const callbacks = core.callbacks orelse return;
    callbacks.effect(callbacks.context, .bell);
}

fn check(result: c.GhosttyResult) Error!void {
    return switch (result) {
        c.GHOSTTY_SUCCESS => {},
        c.GHOSTTY_OUT_OF_MEMORY => error.OutOfMemory,
        c.GHOSTTY_INVALID_VALUE => error.InvalidValue,
        c.GHOSTTY_OUT_OF_SPACE => error.OutOfSpace,
        c.GHOSTTY_NO_VALUE => error.NoValue,
        c.GHOSTTY_IO_ERROR => error.InputOutput,
        c.GHOSTTY_LIMIT_EXCEEDED => error.LimitExceeded,
        c.GHOSTTY_REJECTED => error.Rejected,
        c.GHOSTTY_UNSUPPORTED => error.Unsupported,
        else => error.UnexpectedEngineResult,
    };
}

test {
    _ = @import("engine-allocator.zig");
    _ = @import("effects.zig");
    _ = @import("effect-callbacks.zig");
}

const testing = std.testing;
const test_size: Size = .{ .grid = .{ .columns = 80, .rows = 24 } };
const test_limits: Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 10 * 1024 * 1024,
    .image_bytes = 64 * 1024 * 1024,
};

const RecordedCallbacks = struct {
    reply_bytes: [32]u8 = undefined,
    reply_len: usize = 0,
    reply_count: usize = 0,
    bell_count: usize = 0,

    fn sinks(self: *RecordedCallbacks) Callbacks {
        return .{ .context = self, .reply = recordReply, .effect = recordEffect };
    }

    fn recordReply(context: *anyopaque, bytes: []const u8) void {
        const self: *RecordedCallbacks = @ptrCast(@alignCast(context));
        self.reply_count += 1;
        self.reply_len = @min(bytes.len, self.reply_bytes.len);
        @memcpy(self.reply_bytes[0..self.reply_len], bytes[0..self.reply_len]);
    }

    fn recordEffect(context: *anyopaque, effect: Effect) void {
        const self: *RecordedCallbacks = @ptrCast(@alignCast(context));
        switch (effect) {
            .bell => self.bell_count += 1,
        }
    }
};

test "mirror constructor cannot accept or install callbacks" {
    comptime {
        const MirrorInit = fn (std.mem.Allocator, Size, Limits) Error!*Mirror;
        if (@TypeOf(Mirror.init) != MirrorInit or @hasDecl(Mirror, "setCallbacks")) {
            @compileError("Mirror cannot accept authority callbacks");
        }
        if (@TypeOf(Mirror.write) != fn (*Mirror, []const u8) Error!void) {
            @compileError("Mirror writes accept only terminal output");
        }
        if (@TypeOf(Mirror.formatText) != fn (*const Mirror, std.mem.Allocator, TextOptions) Error![]u8) {
            @compileError("Mirror formatting cannot accept callbacks or require mutable access");
        }
        for (std.meta.declarations(Mirror)) |decl| {
            const allowed = [_][]const u8{ "init", "deinit", "write", "resize", "reset", "cursor", "formatText" };
            for (allowed) |name| {
                if (std.mem.eql(u8, decl, name)) break;
            } else @compileError("Review new Mirror capabilities for reply and effect isolation");
        }
    }
}

test "only authority emits callbacks and mirror state agrees at every stream split" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();

    const stream = "hello\r\nabcé\x07\x1b[6n";
    try authority.write(stream);
    try testing.expectEqual(@as(usize, 1), recorded.reply_count);
    try testing.expectEqualStrings("\x1b[2;5R", recorded.reply_bytes[0..recorded.reply_len]);
    try testing.expectEqual(@as(usize, 1), recorded.bell_count);
    const expected = try authority.cursor();
    try testing.expectEqual(Cursor{ .column = 4, .row = 1 }, expected);
    for (0..stream.len + 1) |split| {
        try mirror.reset();
        try mirror.write(stream[0..split]);
        try mirror.write(stream[split..]);
        try testing.expectEqual(expected, try mirror.cursor());
    }
    try testing.expect(coreFromHandle(mirror).callbacks == null);
}

fn expectEngineLimits(core: *const Core) !void {
    try testing.expectEqual(test_limits.continuation_bytes, try core.get(usize, c.GHOSTTY_TERMINAL_DATA_CONTINUATION_MAX_BYTES));
    try testing.expectEqual(test_limits.scrollback_bytes, try core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_MAX_BYTES));
    try testing.expectEqual(test_limits.image_bytes / 2, try core.get(u64, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_STORAGE_LIMIT));
    try testing.expect(!try core.get(bool, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_FILE));
    try testing.expect(!try core.get(bool, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_SHARED_MEM));
    const directory = try core.get(c.GhosttyString, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_TEMP_FILE);
    try testing.expectEqual(@as(usize, 0), directory.len);
}

fn exerciseLimits(terminal: anytype) !void {
    const core = coreFromHandle(terminal);
    try expectEngineLimits(core);

    try terminal.write("\x1b[");
    var continuation: [16]u8 = undefined;
    var len: usize = undefined;
    try check(c.ghostty_terminal_continuation_buf(core.terminal, &continuation, continuation.len, &len));
    try testing.expectEqualStrings("\x1b[", continuation[0..len]);
    try terminal.write("?1049h");
    try expectEngineLimits(core);
    try terminal.resize(.{ .grid = .{ .columns = 120, .rows = 32 }, .cell_width_px = 9, .cell_height_px = 16 });
    try testing.expectEqual(@as(u32, 1080), try core.get(u32, c.GHOSTTY_TERMINAL_DATA_WIDTH_PX));
    try terminal.reset();
    try expectEngineLimits(core);
}

test "both roles enforce engine limits before input and across screen changes" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    try exerciseLimits(authority);
    try exerciseLimits(mirror);
}

test "invalid limits and dimensions are rejected before allocation or mutation" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    var limits = test_limits;
    limits.continuation_bytes = 0;
    try testing.expectError(error.InvalidValue, Mirror.init(failing.allocator(), test_size, limits));
    limits = test_limits;
    limits.scrollback_bytes = std.math.maxInt(usize);
    try testing.expectError(error.InvalidValue, Mirror.init(failing.allocator(), test_size, limits));
    try testing.expectError(error.InvalidValue, Mirror.init(failing.allocator(), .{ .grid = .{ .columns = 0, .rows = 24 } }, test_limits));
    try testing.expect(!failing.has_induced_failure);

    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    var oversized = test_size;
    oversized.cell_width_px = std.math.maxInt(u32);
    try testing.expectError(error.InvalidValue, mirror.resize(oversized));
    try mirror.write("a");
    try testing.expectEqual(Cursor{ .column = 1, .row = 0 }, try mirror.cursor());
}

fn exerciseAllocationSites(allocator: std.mem.Allocator, comptime Handle: type) !void {
    var recorded: RecordedCallbacks = .{};
    const terminal = if (Handle == Authority)
        try Authority.init(allocator, test_size, test_limits, recorded.sinks())
    else
        try Mirror.init(allocator, test_size, test_limits);
    defer terminal.deinit();

    try terminal.write("hello\x07\x1b[6n\r\n");
    try terminal.write("\x1b[?1049hhello\x1b[?1049l\x1b[");
    try terminal.write("2J");
    try terminal.write("\x1b_Ga=t,f=24,s=1,v=1,i=1;AQID\x1b\\");
    try terminal.resize(.{ .grid = .{ .columns = 120, .rows = 32 } });
    try terminal.reset();
    _ = try terminal.cursor();
}

test "authority and mirror clean up after allocation failure at every exercised site" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseAllocationSites, .{Authority});
    try testing.checkAllAllocationFailures(testing.allocator, exerciseAllocationSites, .{Mirror});
}

test {
    _ = @import("text-test.zig");
}

test "continuation overflow recovers at a fresh parser boundary" {
    var limits = test_limits;
    limits.continuation_bytes = 8;
    const mirror = try Mirror.init(testing.allocator, test_size, limits);
    defer mirror.deinit();
    const core = coreFromHandle(mirror);
    var bytes: [16]u8 = undefined;
    var len: usize = undefined;

    try mirror.write("\x1b]2;unfinished");
    try testing.expectError(error.InvalidValue, check(c.ghostty_terminal_continuation_buf(core.terminal, &bytes, bytes.len, &len)));
    try mirror.write("\x07\x1b[");
    try check(c.ghostty_terminal_continuation_buf(core.terminal, &bytes, bytes.len, &len));
    try testing.expectEqualStrings("\x1b[", bytes[0..len]);
}

test "direct image storage evicts the older image at the per-screen limit" {
    var limits = test_limits;
    limits.image_bytes = 6; // Two screens may each store one RGB pixel.
    const mirror = try Mirror.init(testing.allocator, test_size, limits);
    defer mirror.deinit();
    const core = coreFromHandle(mirror);

    try mirror.write("\x1b_Ga=t,f=24,s=1,v=1,i=1;AQID\x1b\\");
    {
        const graphics = try core.get(c.GhosttyKittyGraphics, c.GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS);
        try testing.expect(c.ghostty_kitty_graphics_image(graphics, 1) != null);
    }
    try mirror.write("\x1b_Ga=t,f=24,s=1,v=1,i=2;BAUG\x1b\\");
    {
        const graphics = try core.get(c.GhosttyKittyGraphics, c.GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS);
        try testing.expect(c.ghostty_kitty_graphics_image(graphics, 1) == null);
        try testing.expect(c.ghostty_kitty_graphics_image(graphics, 2) != null);
    }
}

test "zero scrollback retains the live screen without history" {
    var limits = test_limits;
    limits.scrollback_bytes = 0;
    const mirror = try Mirror.init(testing.allocator, test_size, limits);
    defer mirror.deinit();
    for (0..100) |_| try mirror.write("line\r\n");
    const core = coreFromHandle(mirror);
    try testing.expectEqual(@as(usize, 0), try core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS));
    try mirror.write("a");
    try testing.expectEqual(Cursor{ .column = 1, .row = 23 }, try mirror.cursor());
}

test "reply sinks cannot re-enter the authority while parsing" {
    const Sink = struct {
        terminal: *Authority = undefined,
        result: Error!void = error.TerminalFailed,

        fn reply(context: *anyopaque, _: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.result = self.terminal.write("nested");
        }

        fn effect(_: *anyopaque, _: Effect) void {}
    };
    var sink: Sink = .{};
    sink.terminal = try Authority.init(testing.allocator, test_size, test_limits, .{
        .context = &sink,
        .reply = Sink.reply,
        .effect = Sink.effect,
    });
    defer sink.terminal.deinit();

    try sink.terminal.write("a\x1b[6n");
    try testing.expectError(error.ReentrantCall, sink.result);
    try testing.expectEqual(Cursor{ .column = 1, .row = 0 }, try sink.terminal.cursor());
}

test "allocation failure during output invalidates the terminal" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    const mirror = try Mirror.init(failing.allocator(), test_size, test_limits);
    defer mirror.deinit();

    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, mirror.write("\x1b[?1049h"));
    try testing.expectError(error.TerminalFailed, mirror.write("a"));
    try testing.expectError(error.TerminalFailed, mirror.cursor());
}

const EffectRecorder = struct {
    const Kind = enum { reply, title, cwd, bell, notification, progress, prompt, clipboard, render_hold };
    const Entry = struct {
        kind: Kind,
        a: [64]u8 = undefined,
        a_len: usize = 0,
        b: [64]u8 = undefined,
        b_len: usize = 0,
        value: i32 = 0,
        tag: u8 = 0,
        token: Effects.ViewToken = 0,
        held: bool = false,
    };

    entries: [64]Entry = undefined,
    count: usize = 0,

    fn sinks(self: *EffectRecorder) Effects.Sinks {
        return .{
            .context = self,
            .reply = recordReply,
            .effect = recordEffect,
            .clipboard_write = recordClipboard,
        };
    }

    fn push(self: *EffectRecorder, kind: Kind) *Entry {
        std.debug.assert(self.count < self.entries.len);
        const entry = &self.entries[self.count];
        entry.* = .{ .kind = kind };
        self.count += 1;
        return entry;
    }

    fn copyInto(destination: []u8, source: []const u8) usize {
        const len = @min(destination.len, source.len);
        @memcpy(destination[0..len], source[0..len]);
        return len;
    }

    fn recordReply(context: *anyopaque, bytes: []const u8) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        const entry = self.push(.reply);
        entry.a_len = copyInto(&entry.a, bytes);
    }

    fn recordEffect(context: *anyopaque, effect: Effects.Effect) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        switch (effect) {
            .title => |title| {
                const entry = self.push(.title);
                entry.a_len = copyInto(&entry.a, title);
            },
            .cwd => |cwd| {
                const entry = self.push(.cwd);
                entry.a_len = copyInto(&entry.a, cwd);
            },
            .bell => _ = self.push(.bell),
            .notification => |notification| {
                const entry = self.push(.notification);
                entry.a_len = copyInto(&entry.a, notification.title);
                entry.b_len = copyInto(&entry.b, notification.body);
            },
            .progress => |progress| {
                const entry = self.push(.progress);
                entry.tag = @backingInt(progress.state);
                entry.value = if (progress.percent) |percent| percent else -1;
            },
            .semantic_prompt => |prompt| {
                const entry = self.push(.prompt);
                switch (prompt) {
                    .output_start => |command| entry.a_len = copyInto(&entry.a, command),
                    .command_end => |end| {
                        entry.b_len = copyInto(&entry.b, end.description);
                        entry.value = end.exit_code orelse -1;
                    },
                    else => {},
                }
            },
            .render_hold => |held| {
                const entry = self.push(.render_hold);
                entry.held = held;
            },
        }
    }

    fn recordClipboard(context: *anyopaque, token: Effects.ViewToken, write: Effects.ClipboardWrite) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        const entry = self.push(.clipboard);
        entry.token = token;
        entry.tag = @intCast(write.contents.len);
        entry.value = @backingInt(write.location);
        if (write.contents.len != 0) {
            entry.a_len = copyInto(&entry.a, write.contents[0].data);
            entry.b_len = copyInto(&entry.b, write.contents[0].mime);
        }
    }
};

const Queued = struct {
    queue: *Effects.Queue,
    authority: *Authority,

    fn init(allocator: std.mem.Allocator) !Queued {
        const queue = try Effects.Queue.init(allocator);
        errdefer queue.deinit(allocator);
        const authority = try Authority.initQueued(allocator, test_size, test_limits, queue);
        return .{ .queue = queue, .authority = authority };
    }

    fn deinit(self: *Queued, allocator: std.mem.Allocator) void {
        self.authority.deinit();
        self.queue.deinit(allocator);
    }
};

test "effects are delivered in engine order exactly once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]2;title\x07\x1b[6n\x07");
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expect(!drain.reply_overflow);
    try testing.expectEqual(@as(usize, 0), drain.dropped_effects);
    try testing.expectEqual(@as(usize, 3), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.title, recorder.entries[0].kind);
    try testing.expectEqual(EffectRecorder.Kind.reply, recorder.entries[1].kind);
    try testing.expectEqual(EffectRecorder.Kind.bell, recorder.entries[2].kind);
    try testing.expectEqualStrings("title", recorder.entries[0].a[0..recorder.entries[0].a_len]);

    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 3), recorder.count);
}

test "reply fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b[6n");
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expect(!drain.reply_overflow);
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.reply, recorder.entries[0].kind);
    try testing.expect(recorder.entries[0].a_len != 0);
}

test "title fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]2;hello\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.title, recorder.entries[0].kind);
    try testing.expectEqualStrings("hello", recorder.entries[0].a[0..recorder.entries[0].a_len]);
}

test "cwd fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]7;file:///tmp\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.cwd, recorder.entries[0].kind);
    try testing.expectEqualStrings("file:///tmp", recorder.entries[0].a[0..recorder.entries[0].a_len]);
}

test "bell fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.bell, recorder.entries[0].kind);
}

test "notification fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]9;hello\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.notification, recorder.entries[0].kind);
    try testing.expectEqualStrings("hello", recorder.entries[0].b[0..recorder.entries[0].b_len]);
}

test "progress fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]9;4;1;50\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.progress, recorder.entries[0].kind);
    try testing.expectEqual(@backingInt(Effects.Progress.State.set), recorder.entries[0].tag);
    try testing.expectEqual(@as(i32, 50), recorder.entries[0].value);
}

test "semantic prompt fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]133;A\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.prompt, recorder.entries[0].kind);
}

test "clipboard write fires once for the active view" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};
    queued.queue.setActiveView(7);

    try queued.authority.write("\x1b]52;c;SGVsbG8=\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.clipboard, recorder.entries[0].kind);
    try testing.expectEqual(@as(Effects.ViewToken, 7), recorder.entries[0].token);
    try testing.expectEqual(@backingInt(Effects.ClipboardWrite.Location.standard), recorder.entries[0].value);
    try testing.expectEqualStrings("Hello", recorder.entries[0].a[0..recorder.entries[0].a_len]);
}

test "clipboard read is denied" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};
    queued.queue.setActiveView(7);

    try queued.authority.write("\x1b]52;c;?\x07");
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 0), recorder.count);
    try testing.expectEqual(@as(usize, 0), drain.dropped_effects);
}

test "clipboard write is dropped when the view changes before drain" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};
    queued.queue.setActiveView(7);

    try queued.authority.write("\x1b]52;c;SGVsbG8=\x07");
    queued.queue.setActiveView(8);
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 0), recorder.count);
    try testing.expectEqual(@as(usize, 1), drain.dropped_effects);
}

test "render hold fires once per transition" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b[?2026h");
    var drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.render_hold, recorder.entries[0].kind);
    try testing.expect(recorder.entries[0].held);
    try testing.expect(drain.render_held);

    try queued.authority.write("\x1b[?2026l");
    drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 2), recorder.count);
    try testing.expect(!recorder.entries[1].held);
    try testing.expect(!drain.render_held);
}

test "drain rejects re-entry from a sink" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);

    const Sink = struct {
        authority: *Authority,
        write_result: Error!void = error.TerminalFailed,
        drain_result: Error!Effects.Drain = error.ReentrantCall,

        fn reply(_: *anyopaque, _: []const u8) void {}
        fn effect(context: *anyopaque, _: Effects.Effect) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.write_result = self.authority.write("nested");
            self.drain_result = self.authority.drain(.{
                .context = self,
                .reply = reply,
                .effect = effect,
                .clipboard_write = clipboard,
            });
        }
        fn clipboard(_: *anyopaque, _: Effects.ViewToken, _: Effects.ClipboardWrite) void {}
    };
    var sink: Sink = .{ .authority = queued.authority };
    try queued.authority.write("\x07");
    _ = try queued.authority.drain(.{
        .context = &sink,
        .reply = Sink.reply,
        .effect = Sink.effect,
        .clipboard_write = Sink.clipboard,
    });
    try testing.expectError(error.ReentrantCall, sink.write_result);
    try testing.expectError(error.ReentrantCall, sink.drain_result);
    try testing.expectEqual(Cursor{ .column = 0, .row = 0 }, try queued.authority.cursor());
}

test "mirror never installs callbacks or stages effects" {
    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();

    try mirror.write("\x1b]2;title\x07\x07\x1b]52;c;SGVsbG8=\x07\x1b[?2026h\x1b]133;A\x07");
    const core = coreFromHandle(mirror);
    try testing.expect(core.callbacks == null);
    try testing.expect(core.queue == null);
}

test "mirror has no effect capability" {
    comptime {
        for ([_][]const u8{ "initQueued", "drain", "setActiveView" }) |name| {
            if (@hasDecl(Mirror, name)) @compileError("Mirror must not expose effect capabilities");
        }
    }
}

test "invalid effect registration is rejected without touching output" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);

    try testing.expectError(error.Unsupported, coreFromHandle(queued.authority).set(9999, null));
    try queued.authority.write("a");
    try testing.expectEqual(Cursor{ .column = 1, .row = 0 }, try queued.authority.cursor());
}

fn exerciseQueuedEffects(allocator: std.mem.Allocator) !void {
    var queued = try Queued.init(allocator);
    defer queued.deinit(allocator);
    queued.queue.setActiveView(7);

    try queued.authority.write("hello\x07\x1b]2;title\x07\x1b]7;file:///tmp\x07\x1b[6n\x1b]9;hi\x07\x1b]9;4;1;50\x07\x1b]133;A\x07\x1b]52;c;SGVsbG8=\x07\x1b[?2026h\x1b[?2026l");
    var recorder: EffectRecorder = .{};
    _ = try queued.authority.drain(recorder.sinks());
}

test "queued authority cleans up after allocation failure at every site" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseQueuedEffects, .{});
}
