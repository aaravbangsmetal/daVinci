//! Client model: sessions own a mirror and a render state. The connection
//! layer (P6.1) feeds output and resizes through `Session`, while the C ABI
//! acquires immutable frames without holding a terminal lock during the copy.
const std = @import("std");
const terminal = @import("terminal");
const protocol = @import("protocol");
const abi = @import("abi.zig");

/// Zig 0.17's std threading surface no longer provides a blocking mutex;
/// the client links libc, so use pthread directly.
pub const Mutex = struct {
    inner: std.c.pthread_mutex_t = std.c.PTHREAD_MUTEX_INITIALIZER,

    pub fn lock(self: *Mutex) void {
        _ = std.c.pthread_mutex_lock(&self.inner);
    }

    pub fn unlock(self: *Mutex) void {
        _ = std.c.pthread_mutex_unlock(&self.inner);
    }
};

pub const Error = error{
    InvalidArgument,
    NotFound,
    OutOfMemory,
    OutOfSpace,
    LimitExceeded,
    TerminalFailed,
    ProcessingFailed,
    NoValue,
} || terminal.Error;

const terminal_limits: terminal.Limits = .{
    .continuation_bytes = protocol.limits.parser_continuation_max,
    .scrollback_bytes = protocol.limits.scrollback_per_pane_max,
    .image_bytes = protocol.limits.image_data_per_pane_max,
};

pub const Wake = struct {
    context: ?*anyopaque,
    callback: *const fn (?*anyopaque) callconv(.c) void,
};

pub const Frame = struct {
    abi: abi.Frame,
    source: terminal.RenderFrame,

    pub fn deinit(self: *Frame) void {
        self.source.deinit();
        self.* = undefined;
    }
};

pub const Session = struct {
    allocator: std.mem.Allocator,
    client: *Client,
    stream_id: u64,
    pane_id: [16]u8,
    size: terminal.Size,
    terminal_mutex: Mutex = .{},
    acquire_mutex: Mutex = .{},
    mirror: *terminal.Mirror,
    render: *terminal.RenderState,
    sequence: u64 = 0,
    selection: abi.Selection = .{
        .size = @sizeOf(abi.Selection),
        .start_col = 0,
        .start_row = 0,
        .end_col = 0,
        .end_row = 0,
        .kind = 0,
    },
    pub fn deinit(self: *Session) void {
        self.render.deinit();
        self.mirror.deinit();
        self.* = undefined;
    }

    pub fn write(self: *Session, bytes: []const u8) Error!void {
        self.terminal_mutex.lock();
        const result = self.mirror.write(bytes);
        if (result) |_| {
            self.sequence +%= 1;
        } else |_| {}
        self.terminal_mutex.unlock();
        try result;
        self.client.notify();
    }

    pub fn resize(self: *Session, size: abi.ViewSize) Error!void {
        const value = try terminalSize(size);
        self.terminal_mutex.lock();
        const result = self.mirror.resize(value);
        if (result) |_| {
            self.size = value;
            self.sequence +%= 1;
        } else |_| {}
        self.terminal_mutex.unlock();
        try result;
        self.client.notify();
    }

    pub fn reset(self: *Session) Error!void {
        self.terminal_mutex.lock();
        const result = self.mirror.reset();
        if (result) |_| {
            self.sequence +%= 1;
        } else |_| {}
        self.terminal_mutex.unlock();
        try result;
        self.client.notify();
    }

    /// Copy the current screen without holding the terminal lock during the
    /// copy. Only one copier runs at a time because the render state is
    /// reused.
    pub fn acquireFrame(self: *Session, allocator: std.mem.Allocator) Error!*Frame {
        self.acquire_mutex.lock();
        defer self.acquire_mutex.unlock();

        self.terminal_mutex.lock();
        self.render.begin(self.mirror) catch |err| {
            self.terminal_mutex.unlock();
            return err;
        };
        const sequence = self.sequence;
        self.terminal_mutex.unlock();

        try self.render.end();
        var source = try self.render.copy(allocator);
        errdefer source.deinit();
        try self.render.clean();

        const frame = try allocator.create(Frame);
        errdefer allocator.destroy(frame);
        frame.* = .{
            .source = source,
            .abi = makeAbiFrame(source, sequence),
        };
        return frame;
    }

    pub fn setSelection(self: *Session, selection: abi.Selection) Error!void {
        if (selection.size < @sizeOf(abi.Selection)) return error.InvalidArgument;
        if (selection.kind > 4) return error.InvalidArgument;
        self.terminal_mutex.lock();
        self.selection = selection;
        self.terminal_mutex.unlock();
        self.client.notify();
    }

    pub fn selectionText(self: *Session, allocator: std.mem.Allocator) Error![]u8 {
        self.terminal_mutex.lock();
        defer self.terminal_mutex.unlock();
        if (self.selection.kind == 0) return allocator.alloc(u8, 0);
        if (self.selection.start_col < 0 or self.selection.start_row < 0 or
            self.selection.end_col < 0 or self.selection.end_row < 0)
            return error.InvalidArgument;
        if (self.selection.start_col > std.math.maxInt(u16) or
            self.selection.end_col > std.math.maxInt(u16) or
            self.selection.start_row > std.math.maxInt(u16) or
            self.selection.end_row > std.math.maxInt(u16))
            return error.InvalidArgument;

        const start_col: u16 = @intCast(self.selection.start_col);
        const start_row: u16 = @intCast(self.selection.start_row);
        const end_col: u16 = @intCast(self.selection.end_col);
        const end_row: u16 = @intCast(self.selection.end_row);
        const range = terminal.TextRange{
            .start = .{ .column = @min(start_col, end_col), .row = @min(start_row, end_row) },
            .end = .{ .column = @max(start_col, end_col), .row = @max(start_row, end_row) },
            .rectangle = self.selection.kind == 4,
        };
        return self.mirror.formatText(allocator, .{
            .format = .plain,
            .max_bytes = protocol.limits.frame_payload_max,
            .range = range,
        });
    }

    pub fn search(
        self: *Session,
        allocator: std.mem.Allocator,
        needle: []const u8,
        flags: u32,
    ) Error!abi.SearchResult {
        if (needle.len == 0) return error.InvalidArgument;
        self.terminal_mutex.lock();
        const text = self.mirror.formatText(allocator, .{
            .format = .plain,
            .max_bytes = protocol.limits.scrollback_per_pane_max,
            .range = null,
        }) catch |err| {
            self.terminal_mutex.unlock();
            return err;
        };
        self.terminal_mutex.unlock();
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

    pub fn scroll(self: *Session, kind: u32, value: i32) Error!void {
        if (value == std.math.minInt(i32)) return error.InvalidArgument;
        self.terminal_mutex.lock();
        const result = switch (kind) {
            0 => self.mirror.scrollBy(if (value > 0) -value else value),
            1 => self.mirror.scrollBy(if (value < 0) -value else value),
            2 => self.mirror.scrollTop(),
            3 => self.mirror.scrollBottom(),
            4 => if (value < 0) error.InvalidArgument else self.mirror.scrollTo(@intCast(value)),
            else => error.InvalidArgument,
        };
        if (result) |_| {
            self.sequence +%= 1;
        } else |_| {}
        self.terminal_mutex.unlock();
        try result;
        self.client.notify();
    }
};

pub const Client = struct {
    allocator: std.mem.Allocator,
    mutex: Mutex = .{},
    wake: ?Wake = null,
    sessions: std.ArrayList(*Session) = .empty,
    next_stream: u64 = 1,

    pub fn init(allocator: std.mem.Allocator, wake: ?Wake) !*Client {
        const self = try allocator.create(Client);
        self.* = .{ .allocator = allocator, .wake = wake };
        return self;
    }

    pub fn deinit(self: *Client) void {
        for (self.sessions.items) |session| {
            session.deinit();
            self.allocator.destroy(session);
        }
        self.sessions.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn setWake(self: *Client, wake: ?Wake) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.wake = wake;
    }

    pub fn notify(self: *Client) void {
        self.mutex.lock();
        const wake = self.wake;
        self.mutex.unlock();
        if (wake) |value| value.callback(value.context);
    }

    pub fn attach(self: *Client, pane_id: [16]u8, size: abi.ViewSize) !*Session {
        const value = try terminalSize(size);
        const session = try self.allocator.create(Session);
        errdefer self.allocator.destroy(session);
        const mirror = try terminal.Mirror.init(self.allocator, value, terminal_limits);
        errdefer mirror.deinit();
        const render = try terminal.RenderState.init(self.allocator);
        errdefer render.deinit();

        session.* = .{
            .allocator = self.allocator,
            .client = self,
            .stream_id = 0,
            .pane_id = pane_id,
            .size = value,
            .mirror = mirror,
            .render = render,
        };

        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.next_stream == std.math.maxInt(u64)) return error.LimitExceeded;
        session.stream_id = self.next_stream;
        self.next_stream += 1;
        try self.sessions.append(self.allocator, session);
        return session;
    }

    pub fn find(self: *Client, stream_id: u64) ?*Session {
        if (stream_id == 0) return null;
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.sessions.items) |session| {
            if (session.stream_id == stream_id) return session;
        }
        return null;
    }

    pub fn detach(self: *Client, stream_id: u64) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.sessions.items, 0..) |session, index| {
            if (session.stream_id != stream_id) continue;
            _ = self.sessions.swapRemove(index);
            session.deinit();
            self.allocator.destroy(session);
            return true;
        }
        return false;
    }

    pub fn frameCount(self: *Client) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.sessions.items.len;
    }
};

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

pub fn terminalSize(size: abi.ViewSize) Error!terminal.Size {
    if (size.size < @sizeOf(abi.ViewSize)) return error.InvalidArgument;
    if (size.cols < protocol.limits.columns_min or size.cols > protocol.limits.columns_max)
        return error.InvalidArgument;
    if (size.rows < protocol.limits.rows_min or size.rows > protocol.limits.rows_max)
        return error.InvalidArgument;
    return .{
        .grid = .{ .columns = size.cols, .rows = size.rows },
        .cell_width_px = size.cell_width,
        .cell_height_px = size.cell_height,
    };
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
}
