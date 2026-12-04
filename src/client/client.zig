//! C ABI client: one P6.1 connection driven by one I/O thread, plus the
//! immutable frame copy the app draws. The connection owns the mirror. A
//! frame copy holds the connection's mirror lock only for the engine's
//! begin-update phase and finishes unlocked.
const std = @import("std");
const terminal = @import("terminal");
const protocol = @import("protocol");
const abi = @import("abi.zig");
const app_mod = @import("app.zig");
const attach_mod = @import("attach.zig");
const connection_mod = @import("connection.zig");
const transport_mod = @import("transport.zig");
const Mutex = @import("mutex.zig").Mutex;

pub const Wake = struct {
    context: ?*anyopaque,
    callback: *const fn (?*anyopaque) callconv(.c) void,
};

pub const Error = error{
    AlreadyConnected,
    NotConnected,
    NotFound,
    InvalidArgument,
    Unavailable,
    OutOfMemory,
    OutOfSpace,
    LimitExceeded,
    TerminalFailed,
    ProcessingFailed,
} || terminal.Error || std.Thread.SpawnError;

pub const Frame = struct {
    abi: abi.Frame,
    source: terminal.RenderFrame,

    pub fn deinit(self: *Frame) void {
        self.source.deinit();
        self.* = undefined;
    }
};

const PathContext = struct {
    path: []const u8,
};

pub const Client = struct {
    allocator: std.mem.Allocator,
    mutex: Mutex = .{},
    wake: ?Wake = null,
    app: app_mod.App,
    thread: ?std.Thread = null,
    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    failed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    connection: ?*connection_mod.Connection = null,
    path_context: ?*PathContext = null,
    pane_id: u128 = 0,
    view_size: attach_mod.ViewSize = .{ .cols = 80, .rows = 24 },
    attached: bool = false,
    handle: u64 = 0,
    pending_attach: ?connection_mod.AttachOptions = null,
    pending_detach: bool = false,
    pending_history: bool = false,
    pending_input: std.ArrayList(u8) = .empty,
    frame_sequence: u64 = 0,
    frame_mutex: Mutex = .{},
    render: *terminal.RenderState,
    selection: abi.Selection = .{
        .size = @sizeOf(abi.Selection),
        .start_col = 0,
        .start_row = 0,
        .end_col = 0,
        .end_row = 0,
        .kind = 0,
    },

    pub fn init(allocator: std.mem.Allocator, wake: ?Wake) Error!*Client {
        const self = try allocator.create(Client);
        errdefer allocator.destroy(self);
        const render = try terminal.RenderState.init(allocator);
        self.* = .{
            .allocator = allocator,
            .wake = wake,
            .app = app_mod.App.init(allocator, .{}),
            .render = render,
        };
        return self;
    }

    pub fn deinit(self: *Client) void {
        self.stop();
        self.pending_input.deinit(self.allocator);
        self.render.deinit();
        self.app.deinit();
        if (self.path_context) |context| {
            self.allocator.free(context.path);
            self.allocator.destroy(context);
        }
        self.allocator.destroy(self);
    }

    pub fn setWake(self: *Client, wake: ?Wake) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.wake = wake;
    }

    fn notify(self: *Client) void {
        self.mutex.lock();
        const wake = self.wake;
        self.mutex.unlock();
        if (wake) |value| value.callback(value.context);
    }

    pub fn connect(self: *Client, socket_path: []const u8) !void {
        if (self.connection != null) return error.AlreadyConnected;
        if (socket_path.len == 0) return error.InvalidArgument;

        const path = try self.allocator.dupe(u8, socket_path);
        errdefer self.allocator.free(path);
        const context = try self.allocator.create(PathContext);
        errdefer self.allocator.destroy(context);
        context.* = .{ .path = path };

        var bytes: [16]u8 = undefined;
        std.c.arc4random_buf(&bytes, bytes.len);
        var machine = std.mem.readInt(u128, &bytes, .little);
        if (machine == 0) machine = 1;
        const connection = self.app.add(.{
            .machine = machine,
            .connector = .{ .context = context, .connect = connectUnix },
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidArgument,
        };
        self.connection = connection;
        self.path_context = context;
        try self.start();
    }

    fn start(self: *Client) Error!void {
        if (self.thread != null) return;
        self.failed.store(false, .release);
        self.running.store(true, .release);
        errdefer self.running.store(false, .release);
        self.thread = try std.Thread.spawn(.{}, runThread, .{self});
    }

    fn stop(self: *Client) void {
        if (self.thread) |thread| {
            self.running.store(false, .release);
            thread.join();
            self.thread = null;
        }
    }

    fn runThread(self: *Client) void {
        while (self.running.load(.acquire)) {
            self.applyPending();
            const before = if (self.connection) |connection| connection.generation() else 0;
            self.app.step(50) catch {
                self.failed.store(true, .release);
                break;
            };
            self.flushInput();
            const after = if (self.connection) |connection| connection.generation() else before;
            if (after != before) self.notify();
        }
    }

    pub fn attach(self: *Client, pane_id: u128, size: abi.ViewSize) !u64 {
        const connection = self.connection orelse return error.NotConnected;
        const view = try viewSize(size);
        const options = connection_mod.AttachOptions{ .pane_id = pane_id, .view_size = view };
        if (self.thread == null) {
            try connection.setAttach(options, connection_mod.monotonicMs());
        } else {
            self.mutex.lock();
            self.pending_attach = options;
            self.pending_detach = false;
            self.mutex.unlock();
        }
        self.pane_id = pane_id;
        self.view_size = view;
        self.attached = true;
        self.handle +%= 1;
        if (self.handle == 0) self.handle = 1;
        self.notify();
        return self.handle;
    }

    pub fn detach(self: *Client, stream_id: u64) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (self.thread == null) {
            try connection.setAttach(null, connection_mod.monotonicMs());
        } else {
            self.mutex.lock();
            self.pending_attach = null;
            self.pending_detach = true;
            self.mutex.unlock();
        }
        self.attached = false;
        self.notify();
    }

    /// Fetch the full-history snapshot after a READY-only catch-up.
    pub fn requestHistory(self: *Client, stream_id: u64) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (self.thread == null) {
            try connection.requestHistory();
        } else {
            self.mutex.lock();
            self.pending_history = true;
            self.mutex.unlock();
        }
        self.notify();
    }

    pub fn setViewSize(self: *Client, stream_id: u64, size: abi.ViewSize) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        const view = try viewSize(size);
        const options = connection_mod.AttachOptions{ .pane_id = self.pane_id, .view_size = view };
        if (self.thread == null) {
            try connection.setAttach(options, connection_mod.monotonicMs());
        } else {
            self.mutex.lock();
            self.pending_attach = options;
            self.pending_detach = false;
            self.mutex.unlock();
        }
        self.view_size = view;
        self.notify();
    }

    pub fn sendText(self: *Client, stream_id: u64, bytes: []const u8) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (self.thread == null) {
            try connection.sendInput(bytes);
            return;
        }
        self.mutex.lock();
        defer self.mutex.unlock();
        if (bytes.len > protocol.limits.pending_input_per_pane_max -| self.pending_input.items.len)
            return error.LimitExceeded;
        try self.pending_input.appendSlice(self.allocator, bytes);
    }

    fn applyPending(self: *Client) void {
        self.mutex.lock();
        const attach_request = self.pending_attach;
        const detach_request = self.pending_detach;
        const history_request = self.pending_history;
        self.pending_attach = null;
        self.pending_detach = false;
        self.pending_history = false;
        self.mutex.unlock();

        const connection = self.connection orelse return;
        if (detach_request) {
            connection.setAttach(null, connection_mod.monotonicMs()) catch {};
        } else if (attach_request) |options| {
            connection.setAttach(options, connection_mod.monotonicMs()) catch {};
        } else if (history_request) {
            connection.requestHistory() catch {};
        }
    }

    fn flushInput(self: *Client) void {
        self.mutex.lock();
        if (self.pending_input.items.len == 0) {
            self.mutex.unlock();
            return;
        }
        const bytes = self.allocator.dupe(u8, self.pending_input.items) catch {
            self.mutex.unlock();
            return;
        };
        self.pending_input.clearRetainingCapacity();
        self.mutex.unlock();
        defer self.allocator.free(bytes);

        const connection = self.connection orelse return;
        connection.sendInput(bytes) catch {};
    }

    pub fn acquireFrame(self: *Client, stream_id: u64, allocator: std.mem.Allocator) !*Frame {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;

        self.frame_mutex.lock();
        defer self.frame_mutex.unlock();
        if (!try connection.beginFrame(self.render)) return error.NotFound;
        try self.render.end();
        var source = try self.render.copy(allocator);
        errdefer source.deinit();
        try self.render.clean();

        const frame = try allocator.create(Frame);
        errdefer allocator.destroy(frame);
        self.frame_sequence +%= 1;
        frame.* = .{
            .source = source,
            .abi = makeAbiFrame(source, self.frame_sequence),
        };
        return frame;
    }

    pub fn setSelection(self: *Client, stream_id: u64, selection: abi.Selection) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        if (selection.size < @sizeOf(abi.Selection)) return error.InvalidArgument;
        if (selection.kind > 4) return error.InvalidArgument;
        self.selection = selection;
        self.notify();
    }

    pub fn selectionText(self: *Client, stream_id: u64, allocator: std.mem.Allocator) ![]u8 {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        if (self.selection.kind == 0) return allocator.alloc(u8, 0);
        if (self.selection.start_col < 0 or self.selection.start_row < 0 or
            self.selection.end_col < 0 or self.selection.end_row < 0)
            return error.InvalidArgument;
        if (self.selection.start_col > std.math.maxInt(u16) or
            self.selection.end_col > std.math.maxInt(u16) or
            self.selection.start_row > std.math.maxInt(u16) or
            self.selection.end_row > std.math.maxInt(u16))
            return error.InvalidArgument;

        const connection = self.connection orelse return error.NotConnected;
        const start_col: u16 = @intCast(self.selection.start_col);
        const start_row: u16 = @intCast(self.selection.start_row);
        const end_col: u16 = @intCast(self.selection.end_col);
        const end_row: u16 = @intCast(self.selection.end_row);
        const range = terminal.TextRange{
            .start = .{ .column = @min(start_col, end_col), .row = @min(start_row, end_row) },
            .end = .{ .column = @max(start_col, end_col), .row = @max(start_row, end_row) },
            .rectangle = self.selection.kind == 4,
        };
        return (try connection.formatText(allocator, .{
            .format = .plain,
            .max_bytes = protocol.limits.frame_payload_max,
            .range = range,
        })) orelse error.NotFound;
    }

    /// Read the explicit OSC 8 URI at one viewport cell. A cell with no link
    /// returns null; the app never guesses a target from displayed text.
    pub fn hyperlinkUri(
        self: *Client,
        stream_id: u64,
        allocator: std.mem.Allocator,
        column: u16,
        row: u32,
    ) !?[]u8 {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        return try connection.hyperlinkUri(allocator, column, row);
    }

    pub fn search(
        self: *Client,
        stream_id: u64,
        allocator: std.mem.Allocator,
        needle: []const u8,
        flags: u32,
    ) !abi.SearchResult {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        if (needle.len == 0) return error.InvalidArgument;
        const connection = self.connection orelse return error.NotConnected;
        const text = (try connection.formatText(allocator, .{
            .format = .plain,
            .max_bytes = protocol.limits.scrollback_per_pane_max,
            .range = null,
        })) orelse return error.NotFound;
        defer allocator.free(text);

        var matches: u32 = 0;
        var first: u32 = 0;
        var selected: u32 = 0;
        const case_sensitive = flags & 1 != 0;
        var offset: usize = 0;
        while (offset <= text.len) {
            const found = if (case_sensitive)
                std.mem.indexOf(u8, text[offset..], needle)
            else
                indexOfIgnoreCase(text[offset..], needle);
            const relative = found orelse break;
            const absolute = offset + relative;
            if (matches == 0) first = @intCast(absolute);
            selected = @intCast(absolute);
            matches +|= 1;
            offset = absolute + 1;
        }
        if (flags & 2 != 0 and matches != 0) selected = first;
        return .{
            .size = @sizeOf(abi.SearchResult),
            .matches = matches,
            .first_offset = first,
            .selected_offset = selected,
        };
    }

    pub fn scroll(self: *Client, stream_id: u64, kind: u32, value: i32) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (!try connection.scroll(kind, value)) return error.NotFound;
        self.notify();
    }
};

fn connectUnix(context: *anyopaque, allocator: std.mem.Allocator) transport_mod.ConnectError!transport_mod.Transport {
    const path: *PathContext = @ptrCast(@alignCast(context));
    return transport_mod.connectUnix(allocator, path.path);
}

pub fn viewSize(size: abi.ViewSize) Error!attach_mod.ViewSize {
    if (size.size < @sizeOf(abi.ViewSize)) return error.InvalidArgument;
    const value = attach_mod.ViewSize{
        .cols = size.cols,
        .rows = size.rows,
        .cell_w = size.cell_width,
        .cell_h = size.cell_height,
    };
    value.validate() catch return error.InvalidArgument;
    return value;
}

fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (haystack.len < needle.len) return null;
    var index: usize = 0;
    while (index + needle.len <= haystack.len) : (index += 1) {
        var matched = true;
        for (needle, 0..) |byte, offset| {
            if (std.ascii.toLower(haystack[index + offset]) != std.ascii.toLower(byte)) {
                matched = false;
                break;
            }
        }
        if (matched) return index;
    }
    return null;
}

fn slicePtr(comptime T: type, slice: []const T) [*c]const T {
    return if (slice.len == 0) null else slice.ptr;
}

pub fn makeAbiFrame(source: terminal.RenderFrame, sequence: u64) abi.Frame {
    return .{
        .size = @sizeOf(abi.Frame),
        .abi_version = abi.abi_version,
        .cols = source.cols,
        .rows = source.rows,
        .cursor_col = source.cursor.column,
        .cursor_row = source.cursor.row,
        .cursor_style = source.cursor.style,
        .cursor_visible = @intFromBool(source.cursor.visible),
        .cursor_blinking = @intFromBool(source.cursor.blinking),
        .default_fg = source.default_fg,
        .default_bg = source.default_bg,
        .cursor_color = source.cursor_color,
        .cursor_color_default = @intFromBool(source.cursor_color_default),
        .dirty_row_count = @intCast(source.dirty_rows.len),
        .row_count = source.rows,
        .sequence = sequence,
        .row_ids = slicePtr(abi.RowId, source.row_ids),
        .dirty_rows = slicePtr(u32, source.dirty_rows),
        .cells = slicePtr(abi.Cell, source.cells),
        .grapheme_count = @intCast(source.graphemes.len),
        .graphemes = slicePtr(abi.Grapheme, source.graphemes),
        .codepoint_count = @intCast(source.codepoints.len),
        .codepoints = slicePtr(u32, source.codepoints),
        .image_count = @intCast(source.images.len),
        .images = slicePtr(abi.Image, source.images),
        .image_bytes = 0,
        .image_data = null,
    };
}

test {
    _ = @import("abi.zig");
    _ = @import("c-api-test.zig");
}
