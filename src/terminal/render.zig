//! Immutable copies of the engine's render state for C ABI consumers.
//!
//! The engine exposes a two-phase update: `begin` is the only phase that
//! touches the terminal, and `end` plus every read afterwards work on
//! render-state memory alone. A caller synchronizing with terminal writes can
//! therefore hold its lock for `begin` only and copy unlocked.
const std = @import("std");
const c = @import("engine_c");
const engine_result = @import("engine-result.zig");

const Error = engine_result.Error;
const check = engine_result.check;

/// Color encoding shared with `include/davinci_client.h`.
pub const color_default: u32 = 0xFFFF_FFFF;
pub const color_palette_bit: u32 = 0x8000_0000;

pub const cell_flag_wide: u8 = 1 << 0;
pub const cell_flag_wide_tail: u8 = 1 << 1;
pub const cell_flag_selected: u8 = 1 << 2;
pub const cell_flag_hyperlink: u8 = 1 << 3;
pub const cell_flag_prompt: u8 = 1 << 4;
pub const cell_flag_input: u8 = 1 << 5;

/// One cell in the fixed 16-byte frame layout.
pub const Cell = extern struct {
    text: u32,
    fg: u32,
    bg: u32,
    style: u16,
    width: u8,
    flags: u8,
};

/// The engine's opaque row identity, kept byte-for-byte.
pub const RowId = extern struct {
    bits: [2]u64,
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

pub const Image = extern struct {
    size: usize,
    id: u32,
    row: i32,
    col: i32,
    width: u32,
    height: u32,
    layer: u32,
    z: i32,
    data_offset: u32,
    data_length: u32,
};

pub const Cursor = struct {
    column: u16,
    row: u16,
    style: u8,
    visible: bool,
    blinking: bool,
};

/// An owned, immutable frame. Every slice belongs to `allocator`.
pub const Frame = struct {
    allocator: std.mem.Allocator,
    cols: u16,
    rows: u16,
    cursor: Cursor,
    default_fg: u32,
    default_bg: u32,
    cursor_color: u32,
    cursor_color_default: bool,
    row_ids: []RowId,
    dirty_rows: []u32,
    cells: []Cell,
    graphemes: []Grapheme,
    codepoints: []u32,
    images: []Image,

    pub fn deinit(self: *Frame) void {
        const allocator = self.allocator;
        allocator.free(self.row_ids);
        allocator.free(self.dirty_rows);
        allocator.free(self.cells);
        allocator.free(self.graphemes);
        allocator.free(self.codepoints);
        allocator.free(self.images);
        self.* = undefined;
    }

    pub fn cellAt(self: *const Frame, column: u16, row: u16) *const Cell {
        return &self.cells[@as(usize, row) * self.cols + column];
    }
};

pub fn initSized(comptime T: type) T {
    var value: T = std.mem.zeroes(T);
    value.size = @sizeOf(T);
    return value;
}

fn rgb(value: c.GhosttyColorRgb) u32 {
    return (@as(u32, value.r) << 16) | (@as(u32, value.g) << 8) | @as(u32, value.b);
}

fn colorOr(
    cells: c.GhosttyRenderStateRowCells,
    data: c.GhosttyRenderStateRowCellsData,
    fallback: u32,
) Error!u32 {
    var value: c.GhosttyColorRgb = undefined;
    const result = c.ghostty_render_state_row_cells_get(cells, data, &value);
    return switch (result) {
        c.GHOSTTY_SUCCESS => rgb(value),
        c.GHOSTTY_NO_VALUE => fallback,
        else => errorFrom(result),
    };
}

/// Keeps the program's colour intent: an unset colour stays `color_default`
/// and a palette colour stays an index, so the viewer's own theme draws
/// them. Resolving them here would bake in the engine's built-in theme,
/// which is not what the viewer shows. A cell with no style colour can
/// still carry a background of its own (an erase with a colour set), which
/// the engine reports as a resolved value.
fn cellColor(
    cells: c.GhosttyRenderStateRowCells,
    color: c.GhosttyStyleColor,
    data: c.GhosttyRenderStateRowCellsData,
    fallback: u32,
) Error!u32 {
    return switch (color.tag) {
        c.GHOSTTY_STYLE_COLOR_PALETTE => color_palette_bit | @as(u32, color.value.palette),
        c.GHOSTTY_STYLE_COLOR_RGB => rgb(color.value.rgb),
        else => colorOr(cells, data, fallback),
    };
}
fn cellBgColor(
    cells: c.GhosttyRenderStateRowCells,
    raw: c.GhosttyCell,
    color: c.GhosttyStyleColor,
    fallback: u32,
) Error!u32 {
    if (color.tag == c.GHOSTTY_STYLE_COLOR_NONE) {
        var content_tag: c.GhosttyCellContentTag = undefined;
        try check(c.ghostty_cell_get(
            raw,
            c.GHOSTTY_CELL_DATA_CONTENT_TAG,
            &content_tag,
        ));

        if (content_tag == c.GHOSTTY_CELL_CONTENT_BG_COLOR_PALETTE) {
            var palette: c.GhosttyColorPaletteIndex = undefined;
            try check(c.ghostty_cell_get(
                raw,
                c.GHOSTTY_CELL_DATA_COLOR_PALETTE,
                &palette,
            ));
            return color_palette_bit | @as(u32, palette);
        }
    }

    return cellColor(
        cells,
        color,
        c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR,
        fallback,
    );
}
fn errorFrom(result: c.GhosttyResult) Error {
    check(result) catch |err| return err;
    return error.UnexpectedEngineResult;
}

fn boolOr(cells: c.GhosttyRenderStateRowCells, data: c.GhosttyRenderStateRowCellsData) Error!bool {
    var value = false;
    const result = c.ghostty_render_state_row_cells_get(cells, data, &value);
    return switch (result) {
        c.GHOSTTY_SUCCESS => value,
        c.GHOSTTY_NO_VALUE => false,
        else => errorFrom(result),
    };
}

const CopiedCluster = struct {
    base: u32 = 0,
    offset: u32 = 0,
    length: u32 = 0,
};

fn copyGraphemes(
    cells: c.GhosttyRenderStateRowCells,
    codepoints: *std.ArrayList(u32),
    allocator: std.mem.Allocator,
) Error!CopiedCluster {
    var count: u32 = 0;
    try check(c.ghostty_render_state_row_cells_get(
        cells,
        c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN,
        &count,
    ));
    if (count == 0) return .{};

    var stack: [16]u32 = undefined;
    var buffer = c.GhosttyCodepointBuffer{
        .ptr = &stack,
        .cap = stack.len,
        .len = 0,
    };
    var result = c.ghostty_render_state_row_cells_get(
        cells,
        c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF,
        &buffer,
    );
    if (result == c.GHOSTTY_OUT_OF_SPACE) {
        const heap = try allocator.alloc(u32, buffer.len);
        defer allocator.free(heap);
        buffer = .{ .ptr = heap.ptr, .cap = heap.len, .len = 0 };
        result = c.ghostty_render_state_row_cells_get(
            cells,
            c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF,
            &buffer,
        );
        try check(result);
        if (buffer.len == 1) return .{ .base = heap[0], .length = 1 };
        const start: u32 = @intCast(codepoints.items.len);
        try codepoints.appendSlice(allocator, heap[0..buffer.len]);
        return .{ .base = heap[0], .offset = start, .length = @intCast(buffer.len) };
    }
    try check(result);
    if (buffer.len == 1) return .{ .base = stack[0], .length = 1 };
    const start: u32 = @intCast(codepoints.items.len);
    try codepoints.appendSlice(allocator, stack[0..buffer.len]);
    return .{ .base = stack[0], .offset = start, .length = @intCast(buffer.len) };
}

fn copyCell(
    cells: c.GhosttyRenderStateRowCells,
    cell_index: u32,
    default_fg: u32,
    default_bg: u32,
    graphemes: *std.ArrayList(Grapheme),
    codepoints: *std.ArrayList(u32),
    allocator: std.mem.Allocator,
) Error!Cell {
    var flags: u8 = 0;
    var style: c.GhosttyStyle = std.mem.zeroes(c.GhosttyStyle);
    if (try boolOr(cells, c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_HAS_STYLING)) {
        try check(c.ghostty_render_state_row_cells_get(
            cells,
            c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE,
            &style,
        ));
    }
    if (try boolOr(cells, c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED))
        flags |= cell_flag_selected;

    var raw: c.GhosttyCell = undefined;
    try check(c.ghostty_render_state_row_cells_get(
        cells,
        c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW,
        &raw,
    ));
    var wide: c.GhosttyCellWide = c.GHOSTTY_CELL_WIDE_NARROW;
    try check(c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_WIDE, &wide));
    var hyperlink = false;
    try check(c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_HAS_HYPERLINK, &hyperlink));
    if (hyperlink) flags |= cell_flag_hyperlink;
    var semantic: c.GhosttyCellSemanticContent = c.GHOSTTY_CELL_SEMANTIC_OUTPUT;
    try check(c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_SEMANTIC_CONTENT, &semantic));
    switch (semantic) {
        c.GHOSTTY_CELL_SEMANTIC_PROMPT => flags |= cell_flag_prompt,
        c.GHOSTTY_CELL_SEMANTIC_INPUT => flags |= cell_flag_input,
        else => {},
    }

    const width: u8 = switch (wide) {
        c.GHOSTTY_CELL_WIDE_NARROW => 1,
        c.GHOSTTY_CELL_WIDE_WIDE => 2,
        c.GHOSTTY_CELL_WIDE_SPACER_TAIL => 0,
        c.GHOSTTY_CELL_WIDE_SPACER_HEAD => 0,
        else => 1,
    };
    if (wide == c.GHOSTTY_CELL_WIDE_WIDE or wide == c.GHOSTTY_CELL_WIDE_SPACER_TAIL)
        flags |= cell_flag_wide;
    if (wide == c.GHOSTTY_CELL_WIDE_SPACER_TAIL)
        flags |= cell_flag_wide_tail;

    const cluster = try copyGraphemes(cells, codepoints, allocator);
    var text: u32 = 0;
    if (cluster.length != 0) {
        text = cluster.base;
        if (cluster.length > 1) {
            try graphemes.append(allocator, .{
                .size = @sizeOf(Grapheme),
                .cell = cell_index,
                .offset = cluster.offset,
                .length = cluster.length,
            });
        }
    }

    return .{
        .text = text,
        .fg = try cellColor(cells, style.fg_color, c.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, default_fg),
        .bg = try cellBgColor(cells, raw, style.bg_color, default_bg),
        .style = style.flags,
        .width = width,
        .flags = flags,
    };
}

/// Copy the current render state. The state must have completed an update.
pub fn copy(
    state: c.GhosttyRenderState,
    rows: c.GhosttyRenderStateRowIterator,
    cells: c.GhosttyRenderStateRowCells,
    images_iter: c.GhosttyRenderStateImageIterator,
    allocator: std.mem.Allocator,
) Error!Frame {
    var columns: u16 = undefined;
    var row_count: u16 = undefined;
    try check(c.ghostty_render_state_get(state, c.GHOSTTY_RENDER_STATE_DATA_COLS, &columns));
    try check(c.ghostty_render_state_get(state, c.GHOSTTY_RENDER_STATE_DATA_ROWS, &row_count));
    if (columns == 0 or row_count == 0) return error.InvalidValue;

    var cursor = initSized(c.GhosttyRenderStateCursor);
    try check(c.ghostty_render_state_get(state, c.GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor));
    var colors = initSized(c.GhosttyRenderStateColors);
    try check(c.ghostty_render_state_get(state, c.GHOSTTY_RENDER_STATE_DATA_COLORS, &colors));

    var frame: Frame = .{
        .allocator = allocator,
        .cols = columns,
        .rows = row_count,
        .cursor = .{
            .column = cursor.viewport_x,
            .row = cursor.viewport_y,
            .style = @intCast(cursor.visual_style),
            .visible = cursor.visible and cursor.viewport_has_value,
            .blinking = cursor.blinking,
        },
        // The viewer's theme supplies the defaults; see `cellColor`.
        .default_fg = color_default,
        .default_bg = color_default,
        .cursor_color = if (colors.cursor_has_value) rgb(colors.cursor) else rgb(colors.foreground),
        .cursor_color_default = !colors.cursor_has_value,
        .row_ids = &.{},
        .dirty_rows = &.{},
        .cells = &.{},
        .graphemes = &.{},
        .codepoints = &.{},
        .images = &.{},
    };
    errdefer frame.deinit();

    frame.row_ids = try allocator.alloc(RowId, row_count);
    frame.cells = try allocator.alloc(Cell, @as(usize, columns) * row_count);
    @memset(frame.cells, std.mem.zeroes(Cell));

    var dirty = std.ArrayList(u32).empty;
    defer dirty.deinit(allocator);
    var graphemes = std.ArrayList(Grapheme).empty;
    defer graphemes.deinit(allocator);
    var codepoints = std.ArrayList(u32).empty;
    defer codepoints.deinit(allocator);

    var row_iter = rows;
    try check(c.ghostty_render_state_get(
        state,
        c.GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
        @ptrCast(&row_iter),
    ));
    var row_cells = cells;
    while (c.ghostty_render_state_row_iterator_next(row_iter)) {
        var y: u16 = undefined;
        try check(c.ghostty_render_state_row_get(
            row_iter,
            c.GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y,
            &y,
        ));
        if (y >= row_count) return error.InvalidValue;
        var id: c.GhosttyRenderStateRowId = undefined;
        try check(c.ghostty_render_state_row_get(
            row_iter,
            c.GHOSTTY_RENDER_STATE_ROW_DATA_ID,
            &id,
        ));
        frame.row_ids[y] = .{ .bits = id.bits };
        var row_dirty = false;
        try check(c.ghostty_render_state_row_get(
            row_iter,
            c.GHOSTTY_RENDER_STATE_ROW_DATA_DIRTY,
            &row_dirty,
        ));
        if (row_dirty) try dirty.append(allocator, y);
        try check(c.ghostty_render_state_row_get(
            row_iter,
            c.GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
            @ptrCast(&row_cells),
        ));

        var x: u16 = 0;
        while (x < columns) : (x += 1) {
            try check(c.ghostty_render_state_row_cells_select(row_cells, x));
            const index = @as(u32, y) * columns + x;
            frame.cells[index] = try copyCell(
                row_cells,
                index,
                frame.default_fg,
                frame.default_bg,
                &graphemes,
                &codepoints,
                allocator,
            );
        }
    }

    frame.dirty_rows = try dirty.toOwnedSlice(allocator);
    frame.graphemes = try graphemes.toOwnedSlice(allocator);
    frame.codepoints = try codepoints.toOwnedSlice(allocator);

    var images = std.ArrayList(Image).empty;
    defer images.deinit(allocator);
    var image_iter = images_iter;
    try check(c.ghostty_render_state_get(
        state,
        c.GHOSTTY_RENDER_STATE_DATA_IMAGE_ITERATOR,
        @ptrCast(&image_iter),
    ));
    while (c.ghostty_render_state_image_iterator_next(image_iter)) {
        var image: Image = .{
            .size = @sizeOf(Image),
            .id = 0,
            .row = 0,
            .col = 0,
            .width = 0,
            .height = 0,
            .layer = 0,
            .z = 0,
            .data_offset = 0,
            .data_length = 0,
        };
        var id: u32 = 0;
        var row: i32 = 0;
        var col: i32 = 0;
        var width: u32 = 0;
        var height: u32 = 0;
        var layer: u32 = 0;
        var z: i32 = 0;
        try check(c.ghostty_render_state_image_get(image_iter, c.GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_ID, &id));
        try check(c.ghostty_render_state_image_get(image_iter, c.GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_ROW, &row));
        try check(c.ghostty_render_state_image_get(image_iter, c.GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_COL, &col));
        try check(c.ghostty_render_state_image_get(image_iter, c.GHOSTTY_RENDER_STATE_IMAGE_DATA_GRID_COLS, &width));
        try check(c.ghostty_render_state_image_get(image_iter, c.GHOSTTY_RENDER_STATE_IMAGE_DATA_GRID_ROWS, &height));
        try check(c.ghostty_render_state_image_get(image_iter, c.GHOSTTY_RENDER_STATE_IMAGE_DATA_LAYER, &layer));
        try check(c.ghostty_render_state_image_get(image_iter, c.GHOSTTY_RENDER_STATE_IMAGE_DATA_Z, &z));
        image.id = id;
        image.row = row;
        image.col = col;
        image.width = width;
        image.height = height;
        image.layer = layer;
        image.z = z;
        try images.append(allocator, image);
    }
    frame.images = try images.toOwnedSlice(allocator);

    return frame;
}
