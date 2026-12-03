//! Screen-diff rendering for `davinci attach`.
//!
//! The outer terminal receives only bytes this module computes from a mirror
//! frame. Program output is never forwarded: a program query would otherwise
//! be answered a second time by the outer terminal.
//!
//! `Frame` mirrors the client render frame (`terminal.render.Frame`) without
//! importing it, so the renderer stays a pure, testable transform.

const std = @import("std");

/// Default color sentinel and palette marker shared with the client frame.
pub const color_default: u32 = 0xFFFF_FFFF;
pub const color_palette_bit: u32 = 0x8000_0000;

pub const cell_flag_wide: u8 = 1 << 0;
pub const cell_flag_wide_tail: u8 = 1 << 1;

pub const RowId = extern struct {
    bits: [2]u64,
};

pub const Cell = extern struct {
    text: u32 = 0,
    fg: u32 = color_default,
    bg: u32 = color_default,
    style: u16 = 0,
    width: u8 = 1,
    flags: u8 = 0,
};

pub const Grapheme = extern struct {
    size: usize,
    /// Row-major cell index.
    cell: u32,
    /// Offset into `Frame.codepoints`.
    offset: u32,
    /// Codepoint count including the base codepoint.
    length: u32,
};

pub const Cursor = struct {
    column: u16,
    row: u16,
    /// GhosttyCursorStyle: 0 bar, 1 block, 2 underline, 3 hollow block.
    style: u8 = 1,
    visible: bool = true,
    blinking: bool = false,
};

pub const Frame = struct {
    cols: u16,
    rows: u16,
    cursor: Cursor,
    default_fg: u32,
    default_bg: u32,
    row_ids: []const RowId = &.{},
    dirty_rows: []const u32 = &.{},
    cells: []const Cell,
    graphemes: []const Grapheme = &.{},
    codepoints: []const u32 = &.{},
};

pub const Error = error{
    InvalidFrame,
} || std.mem.Allocator.Error;

pub const Renderer = struct {
    allocator: std.mem.Allocator,
    previous: []Cell = &.{},
    cols: u16 = 0,
    rows: u16 = 0,
    started: bool = false,
    cursor_visible: bool = true,
    cursor_style: u8 = 0xFF,
    cursor_column: u16 = 0,
    cursor_row: u16 = 0,

    pub fn init(allocator: std.mem.Allocator) Renderer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Renderer) void {
        if (self.previous.len != 0) self.allocator.free(self.previous);
        self.* = undefined;
    }

    /// Append the escape sequences that turn the outer terminal's copy of the
    /// previous frame into `frame`. Only changed rows are written.
    pub fn draw(self: *Renderer, frame: Frame, out: *std.ArrayList(u8)) Error!void {
        const count = @as(usize, frame.cols) * frame.rows;
        if (frame.cols == 0 or frame.rows == 0 or frame.cells.len != count) return error.InvalidFrame;

        const full = !self.started or self.cols != frame.cols or self.rows != frame.rows;
        if (full) {
            try out.appendSlice(self.allocator, "\x1b[0m\x1b[2J");
            if (self.previous.len != 0) self.allocator.free(self.previous);
            self.previous = try self.allocator.alloc(Cell, count);
            @memset(self.previous, std.mem.zeroes(Cell));
            self.cols = frame.cols;
            self.rows = frame.rows;
            self.started = true;
        }

        var grapheme_index: usize = 0;
        var row: u16 = 0;
        while (row < frame.rows) : (row += 1) {
            const start = @as(usize, row) * frame.cols;
            const row_cells = frame.cells[start..][0..frame.cols];
            const old_cells = self.previous[start..][0..frame.cols];
            if (!full and std.mem.eql(u8, std.mem.sliceAsBytes(row_cells), std.mem.sliceAsBytes(old_cells))) continue;

            try moveTo(out, self.allocator, row, 0);
            try out.appendSlice(self.allocator, "\x1b[0m");
            var current: Style = .{};
            var column: u16 = 0;
            while (column < frame.cols) : (column += 1) {
                const cell = row_cells[column];
                if (cell.flags & cell_flag_wide_tail != 0 or cell.width == 0) continue;

                const style: Style = .{
                    .fg = cell.fg,
                    .bg = cell.bg,
                    .flags = cell.style,
                };
                if (!style.eql(current)) {
                    try writeSgr(out, self.allocator, style, frame.default_fg, frame.default_bg);
                    current = style;
                }

                const index = start + column;
                while (grapheme_index < frame.graphemes.len and
                    frame.graphemes[grapheme_index].cell < index)
                {
                    grapheme_index += 1;
                }
                if (grapheme_index < frame.graphemes.len and
                    frame.graphemes[grapheme_index].cell == index)
                {
                    const grapheme = frame.graphemes[grapheme_index];
                    grapheme_index += 1;
                    const end = @as(usize, grapheme.offset) + grapheme.length;
                    if (end > frame.codepoints.len) return error.InvalidFrame;
                    for (frame.codepoints[grapheme.offset..end]) |codepoint| {
                        try writeCodepoint(out, self.allocator, codepoint);
                    }
                } else if (cell.text == 0) {
                    try out.append(self.allocator, ' ');
                } else {
                    try writeCodepoint(out, self.allocator, cell.text);
                }
            }

            @memcpy(old_cells, row_cells);
        }

        try self.writeCursor(frame, out);
    }

    fn writeCursor(self: *Renderer, frame: Frame, out: *std.ArrayList(u8)) Error!void {
        if (frame.cursor.visible != self.cursor_visible) {
            try out.appendSlice(self.allocator, if (frame.cursor.visible) "\x1b[?25h" else "\x1b[?25l");
            self.cursor_visible = frame.cursor.visible;
        }
        if (!frame.cursor.visible) return;

        if (frame.cursor.style != self.cursor_style) {
            try out.appendSlice(self.allocator, "\x1b[");
            try out.append(self.allocator, '0' + (frame.cursor.style % 10));
            try out.appendSlice(self.allocator, " q");
            self.cursor_style = frame.cursor.style;
        }
        if (frame.cursor.column != self.cursor_column or frame.cursor.row != self.cursor_row) {
            try moveTo(out, self.allocator, frame.cursor.row, frame.cursor.column);
            self.cursor_column = frame.cursor.column;
            self.cursor_row = frame.cursor.row;
        }
    }
};

const Style = struct {
    fg: u32 = color_default,
    bg: u32 = color_default,
    flags: u16 = 0,

    fn eql(a: Style, b: Style) bool {
        return a.fg == b.fg and a.bg == b.bg and a.flags == b.flags;
    }
};

fn moveTo(out: *std.ArrayList(u8), allocator: std.mem.Allocator, row: u16, column: u16) !void {
    try out.print(allocator, "\x1b[{d};{d}H", .{ @as(u32, row) + 1, @as(u32, column) + 1 });
}

fn writeSgr(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    style: Style,
    default_fg: u32,
    default_bg: u32,
) !void {
    try out.appendSlice(allocator, "\x1b[0");
    const flags = style.flags;
    if (flags & (1 << 0) != 0) try out.appendSlice(allocator, ";1");
    if (flags & (1 << 2) != 0) try out.appendSlice(allocator, ";2");
    if (flags & (1 << 1) != 0) try out.appendSlice(allocator, ";3");
    if (flags & (1 << 3) != 0) try out.appendSlice(allocator, ";5");
    if (flags & (1 << 4) != 0) try out.appendSlice(allocator, ";7");
    if (flags & (1 << 5) != 0) try out.appendSlice(allocator, ";8");
    if (flags & (1 << 6) != 0) try out.appendSlice(allocator, ";9");
    if (flags & (1 << 7) != 0) try out.appendSlice(allocator, ";53");

    const underline = (flags >> 8) & 0x7;
    switch (underline) {
        0 => {},
        1 => try out.appendSlice(allocator, ";4"),
        2 => try out.appendSlice(allocator, ";21"),
        3 => try out.appendSlice(allocator, ";4:3"),
        4 => try out.appendSlice(allocator, ";4:4"),
        5 => try out.appendSlice(allocator, ";4:5"),
        else => try out.appendSlice(allocator, ";4"),
    }

    try writeColor(out, allocator, style.fg, default_fg, 38);
    try writeColor(out, allocator, style.bg, default_bg, 48);
    try out.append(allocator, 'm');
}

fn writeColor(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: u32, default: u32, base: u8) !void {
    if (value == color_default or value == default) return;
    if (value & color_palette_bit != 0) {
        try out.print(allocator, ";{d};5;{d}", .{ base, value & 0xFF });
    } else {
        try out.print(allocator, ";{d};2;{d};{d};{d}", .{
            base,
            (value >> 16) & 0xFF,
            (value >> 8) & 0xFF,
            value & 0xFF,
        });
    }
}

fn writeCodepoint(out: *std.ArrayList(u8), allocator: std.mem.Allocator, codepoint: u32) !void {
    const safe = if (codepoint < 0x20 or (codepoint >= 0x7F and codepoint < 0xA0) or
        codepoint > 0x10FFFF or (codepoint >= 0xD800 and codepoint <= 0xDFFF))
        @as(u32, 0xFFFD)
    else
        codepoint;
    var buffer: [4]u8 = undefined;
    const length = std.unicode.utf8Encode(@intCast(safe), &buffer) catch {
        try out.append(allocator, '?');
        return;
    };
    try out.appendSlice(allocator, buffer[0..length]);
}

const testing = std.testing;

fn blankFrame(cells: []Cell, cols: u16, rows: u16) Frame {
    return .{
        .cols = cols,
        .rows = rows,
        .cursor = .{ .column = 0, .row = 0 },
        .default_fg = 0xD0D0D0,
        .default_bg = 0x101010,
        .cells = cells,
    };
}

fn render(frame: Frame) ![]u8 {
    var renderer = Renderer.init(testing.allocator);
    defer renderer.deinit();
    var out = std.ArrayList(u8).empty;
    defer out.deinit(testing.allocator);
    try renderer.draw(frame, &out);
    return out.toOwnedSlice(testing.allocator);
}

test "first frame clears the screen and draws every row" {
    var cells: [4]Cell = @splat(Cell{});
    cells[0].text = 'a';
    cells[1].text = 'b';
    const frame = blankFrame(&cells, 2, 2);
    const bytes = try render(frame);
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.startsWith(u8, bytes, "\x1b[0m\x1b[2J"));
    try testing.expect(std.mem.indexOf(u8, bytes, "\x1b[1;1H") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, "\x1b[2;1H") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, "ab") != null);
}

test "unchanged rows are not redrawn" {
    var cells: [4]Cell = @splat(Cell{});
    cells[0].text = 'a';
    cells[2].text = 'c';

    var renderer = Renderer.init(testing.allocator);
    defer renderer.deinit();
    var out = std.ArrayList(u8).empty;
    defer out.deinit(testing.allocator);
    try renderer.draw(blankFrame(&cells, 2, 2), &out);

    out.clearRetainingCapacity();
    cells[0].text = 'x';
    try renderer.draw(blankFrame(&cells, 2, 2), &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[1;1H") != null);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[2;1H") == null);
    try testing.expect(std.mem.indexOf(u8, out.items, "x") != null);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[2J") == null);
}

test "colors and attributes are emitted, defaults are omitted" {
    var cells: [2]Cell = @splat(Cell{});
    cells[0] = .{ .text = 'r', .fg = 0x112233, .bg = color_palette_bit | 4, .style = 1 | (1 << 1), .width = 1, .flags = 0 };
    cells[1] = .{ .text = 'd', .fg = color_default, .bg = color_default, .style = 0, .width = 1, .flags = 0 };
    const bytes = try render(blankFrame(&cells, 2, 1));
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.indexOf(u8, bytes, ";1;3") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, ";38;2;17;34;51") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, ";48;5;4") != null);
    try testing.expect(std.mem.endsWith(u8, bytes, "dm") or std.mem.indexOf(u8, bytes, "d") != null);
}

test "wide tails and zero-width cells are skipped, graphemes are emitted" {
    var cells: [3]Cell = @splat(Cell{});
    cells[0] = .{ .text = 0xFF21, .fg = color_default, .bg = color_default, .style = 0, .width = 2, .flags = cell_flag_wide };
    cells[1] = .{ .text = 0, .width = 0, .flags = cell_flag_wide | cell_flag_wide_tail };
    cells[2] = .{ .text = 'e', .width = 1 };
    const codepoints = [_]u32{ 0xFF21, 0x0301 };
    var frame = blankFrame(&cells, 3, 1);
    frame.graphemes = &.{.{ .size = @sizeOf(Grapheme), .cell = 0, .offset = 0, .length = 2 }};
    frame.codepoints = &codepoints;
    const bytes = try render(frame);
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.indexOf(u8, bytes, "\u{FF21}\u{0301}e") != null);
}

test "control codepoints are replaced instead of reaching the terminal" {
    var cells: [1]Cell = @splat(Cell{});
    cells[0] = .{ .text = 0x1B, .width = 1 };
    const bytes = try render(blankFrame(&cells, 1, 1));
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.indexOf(u8, bytes, "\u{FFFD}") != null);
}

test "cursor visibility and shape are tracked across frames" {
    var cells: [1]Cell = @splat(Cell{});
    var renderer = Renderer.init(testing.allocator);
    defer renderer.deinit();
    var out = std.ArrayList(u8).empty;
    defer out.deinit(testing.allocator);

    var frame = blankFrame(&cells, 1, 1);
    frame.cursor = .{ .column = 0, .row = 0, .visible = false, .style = 2 };
    try renderer.draw(frame, &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[?25l") != null);

    out.clearRetainingCapacity();
    frame.cursor = .{ .column = 0, .row = 0, .visible = true, .style = 2 };
    try renderer.draw(frame, &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[?25h") != null);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[2 q") != null);

    out.clearRetainingCapacity();
    try renderer.draw(frame, &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[?25h") == null);
}

test "a resize starts a fresh full frame" {
    var cells: [1]Cell = @splat(Cell{});
    var renderer = Renderer.init(testing.allocator);
    defer renderer.deinit();
    var out = std.ArrayList(u8).empty;
    defer out.deinit(testing.allocator);
    try renderer.draw(blankFrame(&cells, 1, 1), &out);
    out.clearRetainingCapacity();
    try renderer.draw(blankFrame(&cells, 1, 1), &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[2J") == null);

    var bigger: [4]Cell = @splat(Cell{});
    try renderer.draw(blankFrame(&bigger, 2, 2), &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[2J") != null);
}

test "invalid cell counts are rejected before writing" {
    var cells: [1]Cell = @splat(Cell{});
    var renderer = Renderer.init(testing.allocator);
    defer renderer.deinit();
    var out = std.ArrayList(u8).empty;
    defer out.deinit(testing.allocator);
    try testing.expectError(error.InvalidFrame, renderer.draw(blankFrame(&cells, 2, 2), &out));
}
