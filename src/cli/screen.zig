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
    /// One hash per row of its multi-codepoint clusters, which `Cell` omits.
    previous_clusters: []u64 = &.{},
    cols: u16 = 0,
    rows: u16 = 0,
    /// Outer terminal size. Another view can make the pane larger than this.
    viewport_cols: u16 = std.math.maxInt(u16),
    viewport_rows: u16 = std.math.maxInt(u16),
    started: bool = false,
    cursor_visible: bool = true,
    /// Last DECSCUSR parameter written; 0xFF before the first one.
    cursor_shape: u8 = 0xFF,

    pub fn init(allocator: std.mem.Allocator) Renderer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Renderer) void {
        self.allocator.free(self.previous);
        self.allocator.free(self.previous_clusters);
        self.* = undefined;
    }

    /// Set the outer terminal's size. It may have reflowed or dropped what was
    /// drawn, so the next frame is drawn in full even if the pane is unchanged.
    pub fn resize(self: *Renderer, cols: u16, rows: u16) void {
        self.viewport_cols = cols;
        self.viewport_rows = rows;
        self.invalidate();
    }

    /// Forget what the outer terminal shows.
    pub fn invalidate(self: *Renderer) void {
        self.started = false;
    }

    /// Append the escape sequences that turn the outer terminal's copy of the
    /// previous frame into `frame`. Only changed rows are written.
    pub fn draw(self: *Renderer, frame: Frame, out: *std.ArrayList(u8)) Error!void {
        const count = @as(usize, frame.cols) * frame.rows;
        if (frame.cols == 0 or frame.rows == 0 or frame.cells.len != count) return error.InvalidFrame;

        const full_redraw = !self.started or self.cols != frame.cols or self.rows != frame.rows;
        if (full_redraw) {
            try out.appendSlice(self.allocator, "\x1b[0m\x1b[2J");
            self.previous = try self.allocator.realloc(self.previous, count);
            self.previous_clusters = try self.allocator.realloc(self.previous_clusters, frame.rows);
            self.cols = frame.cols;
            self.rows = frame.rows;
            self.started = true;
        }

        const visible_cols = @min(frame.cols, self.viewport_cols);
        const visible_rows = @min(frame.rows, self.viewport_rows);
        var grapheme_index: usize = 0;
        var row: u16 = 0;
        while (row < visible_rows) : (row += 1) {
            const start = @as(usize, row) * frame.cols;
            const row_cells = frame.cells[start..][0..frame.cols];
            const old_cells = self.previous[start..][0..frame.cols];

            const first_grapheme = grapheme_index;
            while (grapheme_index < frame.graphemes.len and
                frame.graphemes[grapheme_index].cell < start + frame.cols)
            {
                grapheme_index += 1;
            }
            const row_graphemes = frame.graphemes[first_grapheme..grapheme_index];
            const clusters = try hashClusters(frame, row_graphemes, start);

            if (!full_redraw and clusters == self.previous_clusters[row] and
                std.mem.eql(u8, std.mem.sliceAsBytes(row_cells), std.mem.sliceAsBytes(old_cells))) continue;

            try self.drawRow(frame, row, row_cells[0..visible_cols], row_graphemes, out);
            @memcpy(old_cells, row_cells);
            self.previous_clusters[row] = clusters;
        }

        try self.writeCursor(frame, out);
    }

    fn drawRow(
        self: *Renderer,
        frame: Frame,
        row: u16,
        cells: []const Cell,
        graphemes: []const Grapheme,
        out: *std.ArrayList(u8),
    ) Error!void {
        try moveTo(out, self.allocator, row, 0);
        try out.appendSlice(self.allocator, "\x1b[0m");
        var current: Style = .{};
        var grapheme_index: usize = 0;
        for (cells, 0..) |cell, column| {
            if (cell.flags & cell_flag_wide_tail != 0) continue;

            const style: Style = .{
                .fg = cell.fg,
                .bg = cell.bg,
                .flags = cell.style,
            };
            if (!style.eql(current)) {
                try writeSgr(out, self.allocator, style, frame.default_fg, frame.default_bg);
                current = style;
            }

            const index = @as(usize, row) * frame.cols + column;
            while (grapheme_index < graphemes.len and graphemes[grapheme_index].cell < index) {
                grapheme_index += 1;
            }

            // A zero-width cell that is not a tail is the gap left before a
            // wide character that wrapped. A wide character cut by the edge
            // would wrap the outer terminal. Both are drawn as a blank.
            if (cell.text == 0 or cell.width == 0 or cell.width > cells.len - column) {
                try out.append(self.allocator, ' ');
            } else if (grapheme_index < graphemes.len and graphemes[grapheme_index].cell == index) {
                for (try clusterCodepoints(frame, graphemes[grapheme_index])) |codepoint| {
                    try writeCodepoint(out, self.allocator, codepoint);
                }
            } else {
                try writeCodepoint(out, self.allocator, cell.text);
            }
        }
    }

    fn writeCursor(self: *Renderer, frame: Frame, out: *std.ArrayList(u8)) Error!void {
        const cursor = frame.cursor;
        const visible = cursor.visible and
            cursor.column < @min(frame.cols, self.viewport_cols) and
            cursor.row < @min(frame.rows, self.viewport_rows);
        if (visible != self.cursor_visible) {
            try out.appendSlice(self.allocator, if (visible) "\x1b[?25h" else "\x1b[?25l");
            self.cursor_visible = visible;
        }
        if (!visible) return;

        const shape = cursorShape(cursor);
        if (shape != self.cursor_shape) {
            try out.print(self.allocator, "\x1b[{d} q", .{shape});
            self.cursor_shape = shape;
        }
        // Drawing a row moves the outer cursor, so an unmoved pane cursor
        // still has to be put back.
        try moveTo(out, self.allocator, cursor.row, cursor.column);
    }
};

/// The DECSCUSR parameter for an engine cursor style. There is no hollow
/// shape, so it is drawn as a block.
///
/// A steady block is also the engine's default, so it cannot be told apart
/// from a program that asked for nothing. 0 leaves the choice to the outer
/// terminal, as the app leaves it to its own cursor setting.
fn cursorShape(cursor: Cursor) u8 {
    if (cursor.style == 1 and !cursor.blinking) return 0;
    const blinking: u8 = switch (cursor.style) {
        0 => 5,
        2 => 3,
        else => 1,
    };
    return if (cursor.blinking) blinking else blinking + 1;
}

fn clusterCodepoints(frame: Frame, grapheme: Grapheme) Error![]const u32 {
    const end = @as(usize, grapheme.offset) + grapheme.length;
    if (end > frame.codepoints.len) return error.InvalidFrame;
    return frame.codepoints[grapheme.offset..end];
}

/// Hash a row's clusters by column and content. Offsets are left out because
/// they shift when an earlier row changes.
fn hashClusters(frame: Frame, graphemes: []const Grapheme, row_start: usize) Error!u64 {
    var hasher = std.hash.Wyhash.init(0);
    for (graphemes) |grapheme| {
        if (grapheme.cell < row_start) return error.InvalidFrame;
        const codepoints = try clusterCodepoints(frame, grapheme);
        const position = [2]u32{ @intCast(grapheme.cell - row_start), grapheme.length };
        hasher.update(std.mem.asBytes(&position));
        hasher.update(std.mem.sliceAsBytes(codepoints));
    }
    return hasher.final();
}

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

test "wide tails are skipped, graphemes are emitted" {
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
    try testing.expect(std.mem.indexOf(u8, out.items, "\x1b[4 q") != null);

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

/// A renderer and its output, for tests that draw several frames.
const Session = struct {
    renderer: Renderer,
    out: std.ArrayList(u8) = .empty,

    fn init() Session {
        return .{ .renderer = Renderer.init(testing.allocator) };
    }

    fn deinit(self: *Session) void {
        self.renderer.deinit();
        self.out.deinit(testing.allocator);
    }

    /// The bytes for this frame alone, valid until the next draw.
    fn draw(self: *Session, frame: Frame) ![]const u8 {
        self.out.clearRetainingCapacity();
        try self.renderer.draw(frame, &self.out);
        return self.out.items;
    }
};

test "the cursor returns to its place after another row is drawn" {
    var session = Session.init();
    defer session.deinit();
    var cells: [6]Cell = @splat(Cell{});
    var frame = blankFrame(&cells, 2, 3);
    frame.cursor = .{ .column = 1, .row = 2 };
    _ = try session.draw(frame);

    cells[0].text = 'x';
    try testing.expectEqualStrings("\x1b[1;1H\x1b[0mx \x1b[3;2H", try session.draw(frame));
}

test "a cursor shown again is placed after rows drawn while it was hidden" {
    var session = Session.init();
    defer session.deinit();
    var cells: [4]Cell = @splat(Cell{});
    var frame = blankFrame(&cells, 2, 2);
    _ = try session.draw(frame);

    frame.cursor.visible = false;
    cells[2].text = 'x';
    _ = try session.draw(frame);

    frame.cursor.visible = true;
    try testing.expectEqualStrings("\x1b[?25h\x1b[1;1H", try session.draw(frame));
}

test "engine cursor styles map to terminal cursor shapes" {
    const cases = [_]struct { style: u8, blinking: u8, steady: u8 }{
        .{ .style = 0, .blinking = 5, .steady = 6 },
        .{ .style = 1, .blinking = 1, .steady = 0 },
        .{ .style = 2, .blinking = 3, .steady = 4 },
        .{ .style = 3, .blinking = 1, .steady = 2 },
    };
    for (cases) |case| {
        try testing.expectEqual(case.blinking, cursorShape(.{ .column = 0, .row = 0, .style = case.style, .blinking = true }));
        try testing.expectEqual(case.steady, cursorShape(.{ .column = 0, .row = 0, .style = case.style, .blinking = false }));
    }
}

test "a pane larger than the outer terminal is clipped" {
    var session = Session.init();
    defer session.deinit();
    session.renderer.resize(2, 1);
    var cells: [6]Cell = @splat(Cell{});
    cells[0].text = 'a';
    // A wide character whose second half is past the edge.
    cells[1] = .{ .text = 0x4E00, .width = 2, .flags = cell_flag_wide };
    cells[2] = .{ .width = 0, .flags = cell_flag_wide | cell_flag_wide_tail };
    cells[3].text = 'z';
    var frame = blankFrame(&cells, 3, 2);
    frame.cursor = .{ .column = 0, .row = 1 };
    try testing.expectEqualStrings(
        "\x1b[0m\x1b[2J\x1b[1;1H\x1b[0ma \x1b[?25l",
        try session.draw(frame),
    );
}

test "an outer resize redraws an unchanged pane" {
    var session = Session.init();
    defer session.deinit();
    var cells: [2]Cell = @splat(Cell{});
    cells[0].text = 'a';
    const frame = blankFrame(&cells, 2, 1);
    _ = try session.draw(frame);
    session.renderer.resize(80, 24);
    const bytes = try session.draw(frame);
    try testing.expect(std.mem.startsWith(u8, bytes, "\x1b[0m\x1b[2J"));
    try testing.expect(std.mem.indexOf(u8, bytes, "a ") != null);
}

test "a changed combining mark redraws only its row" {
    var session = Session.init();
    defer session.deinit();
    var cells: [2]Cell = @splat(Cell{});
    cells[1].text = 'e';
    var codepoints = [_]u32{ 'e', 0x0301 };
    var frame = blankFrame(&cells, 1, 2);
    frame.graphemes = &.{.{ .size = @sizeOf(Grapheme), .cell = 1, .offset = 0, .length = 2 }};
    frame.codepoints = &codepoints;
    _ = try session.draw(frame);
    try testing.expectEqualStrings("\x1b[1;1H", try session.draw(frame));

    codepoints[1] = 0x0300;
    try testing.expectEqualStrings("\x1b[2;1H\x1b[0me\u{0300}\x1b[1;1H", try session.draw(frame));
}

test "the gap before a wrapped wide character clears the old glyph" {
    var session = Session.init();
    defer session.deinit();
    var cells: [2]Cell = @splat(Cell{});
    cells[0].text = 'a';
    cells[1].text = 'b';
    const frame = blankFrame(&cells, 2, 1);
    _ = try session.draw(frame);
    cells[1] = .{ .width = 0 };
    try testing.expectEqualStrings("\x1b[1;1H\x1b[0ma \x1b[1;1H", try session.draw(frame));
}
