//! The only Zig wrapper around libghostty-vt. A terminal and its callbacks
//! are used on one thread. Owners serialize write, resize, and reset.
const std = @import("std");
const c = @import("engine_c");
const EngineAllocator = @import("engine-allocator.zig").EngineAllocator;

pub const module_name = "terminal";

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
