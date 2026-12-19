//! Zig mirror of include/davinci_client.h. Layout is asserted here and again
//! from C and Swift, so a change to the contract cannot drift silently.
const std = @import("std");
const terminal = @import("terminal");

pub const abi_version: u32 = 1;

pub const Status = enum(c_int) {
    ok = 0,
    invalid_argument = 1,
    out_of_memory = 2,
    not_connected = 3,
    not_found = 4,
    unavailable = 5,
    limit_exceeded = 6,
    protocol_error = 7,
    io_error = 8,
};

pub const ViewSize = extern struct {
    size: usize,
    cols: u16,
    rows: u16,
    cell_width: u16,
    cell_height: u16,
};

pub const Key = extern struct {
    size: usize,
    action: u8,
    flags: u8,
    mods: u16,
    consumed_mods: u16,
    reserved: [2]u8,
    key: u32,
    unshifted: u32,
    text: [*c]const u8,
    text_len: usize,
};

pub const Mouse = extern struct {
    size: usize,
    action: u8,
    button: u8,
    mods: u16,
    x: f32,
    y: f32,
};

pub const Selection = extern struct {
    size: usize,
    start_col: i32,
    start_row: i32,
    end_col: i32,
    end_row: i32,
    kind: u32,
};

pub const SearchResult = extern struct {
    size: usize,
    matches: u32,
    first_offset: u32,
    selected_offset: u32,
};

/// Shared with the render copy; the C header fixes this at 16 bytes.
pub const Cell = terminal.RenderCell;
pub const RowId = terminal.RenderRowId;
pub const Grapheme = terminal.RenderGrapheme;
pub const Image = terminal.RenderImage;

pub const color_default: u32 = terminal.render_color_default;
pub const color_palette: u32 = 0x8000_0000;

pub const mouse_mode_tracking_1000: u32 = 1 << 0;
pub const mouse_mode_tracking_1002: u32 = 1 << 1;
pub const mouse_mode_tracking_1003: u32 = 1 << 2;
pub const mouse_mode_sgr_1006: u32 = 1 << 3;
pub const mouse_modes_valid: u32 = 1 << 4;
pub const mouse_tracking_mask: u32 =
    mouse_mode_tracking_1000 | mouse_mode_tracking_1002 | mouse_mode_tracking_1003;

pub const Frame = extern struct {
    size: usize,
    abi_version: u32,
    cols: u32,
    rows: u32,
    cursor_col: u32,
    cursor_row: u32,
    cursor_style: u32,
    cursor_visible: u32,
    cursor_blinking: u32,
    default_fg: u32,
    default_bg: u32,
    cursor_color: u32,
    cursor_color_default: u32,
    dirty_row_count: u32,
    row_count: u32,
    sequence: u64,
    row_ids: [*c]const RowId,
    dirty_rows: [*c]const u32,
    cells: [*c]const Cell,
    grapheme_count: u32,
    graphemes: [*c]const Grapheme,
    codepoint_count: u32,
    codepoints: [*c]const u32,
    image_count: u32,
    images: [*c]const Image,
    image_bytes: usize,
    image_data: [*c]const u8,
    mouse_modes: u32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(Cell) == 16);
    std.debug.assert(@offsetOf(Cell, "text") == 0);
    std.debug.assert(@offsetOf(Cell, "fg") == 4);
    std.debug.assert(@offsetOf(Cell, "bg") == 8);
    std.debug.assert(@offsetOf(Cell, "style") == 12);
    std.debug.assert(@offsetOf(Cell, "width") == 14);
    std.debug.assert(@offsetOf(Cell, "flags") == 15);

    std.debug.assert(@sizeOf(RowId) == 16);
    std.debug.assert(@offsetOf(Frame, "size") == 0);
    std.debug.assert(@offsetOf(Frame, "sequence") == 64);
    std.debug.assert(@offsetOf(Frame, "row_ids") == 72);
    std.debug.assert(@offsetOf(Frame, "mouse_modes") == 160);
    std.debug.assert(@sizeOf(ViewSize) == 16);
    std.debug.assert(@offsetOf(ViewSize, "cols") == 8);
}

test "ABI structs have the documented sizes" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 16), @sizeOf(Cell));
    try testing.expectEqual(@as(usize, 16), @sizeOf(RowId));
    try testing.expectEqual(@as(usize, 24), @sizeOf(Grapheme));
    try testing.expectEqual(@as(usize, 48), @sizeOf(Image));
    try testing.expectEqual(@as(usize, 16), @sizeOf(ViewSize));
    try testing.expectEqual(@as(usize, 40), @sizeOf(Key));
    try testing.expectEqual(@as(usize, 24), @sizeOf(Mouse));
    try testing.expectEqual(@as(usize, 32), @sizeOf(Selection));
    try testing.expectEqual(@as(usize, 24), @sizeOf(SearchResult));
    try testing.expectEqual(@as(usize, 168), @sizeOf(Frame));
    try testing.expectEqual(@as(usize, 160), @offsetOf(Frame, "mouse_modes"));
    try testing.expectEqual(@as(u32, 0x7), mouse_tracking_mask);
    try testing.expectEqual(@as(u32, 0x8), mouse_mode_sgr_1006);
    try testing.expectEqual(@as(u32, 0x10), mouse_modes_valid);
}
