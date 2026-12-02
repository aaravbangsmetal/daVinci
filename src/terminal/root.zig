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
