const std = @import("std");
const root = @import("root.zig");
const render = @import("render.zig");

const testing = std.testing;
const test_size: root.Size = .{ .grid = .{ .columns = 20, .rows = 4 } };
const test_limits: root.Limits = .{
    .continuation_bytes = 64 * 1024,
    .scrollback_bytes = 1024 * 1024,
    .image_bytes = 1024 * 1024,
};

fn copyFrame(mirror: *root.Mirror, state: *root.RenderState) !root.RenderFrame {
    try state.begin(mirror);
    try state.end();
    return state.copy(testing.allocator);
}

test "render copy carries cells, styles, cursor and row identities" {
    const mirror = try root.Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    try mirror.write("plain \x1b[1;31;44mbold\x1b[0m Ａ e\xcc\x81\r\nsecond");

    const state = try root.RenderState.init(testing.allocator);
    defer state.deinit();
    var frame = try copyFrame(mirror, state);
    defer frame.deinit();

    try testing.expectEqual(@as(u16, 20), frame.cols);
    try testing.expectEqual(@as(u16, 4), frame.rows);
    try testing.expectEqual(@as(u16, 6), frame.cursor.column);
    try testing.expectEqual(@as(u16, 1), frame.cursor.row);
    try testing.expect(frame.cursor.visible);

    const plain = frame.cellAt(0, 0);
    try testing.expectEqual(@as(u32, 'p'), plain.text);
    try testing.expectEqual(@as(u8, 1), plain.width);
    const bold = frame.cellAt(6, 0);
    try testing.expectEqual(@as(u32, 'b'), bold.text);
    try testing.expect(bold.style != 0);
    try testing.expect(bold.fg != frame.default_fg);

    // Wide character occupies two cells, with a tail spacer.
    const wide = frame.cellAt(11, 0);
    try testing.expectEqual(@as(u8, 2), wide.width);
    try testing.expect(wide.flags & render.cell_flag_wide != 0);
    const tail = frame.cellAt(12, 0);
    try testing.expectEqual(@as(u8, 0), tail.width);
    try testing.expect(tail.flags & render.cell_flag_wide_tail != 0);

    // A combining mark is a side-table cluster keyed by cell index.
    try testing.expectEqual(@as(usize, 1), frame.graphemes.len);
    const cluster = frame.graphemes[0];
    try testing.expectEqual(@as(u32, 14), cluster.cell);
    try testing.expectEqual(@as(u32, 2), cluster.length);
    try testing.expectEqual(@as(u32, 'e'), frame.codepoints[cluster.offset]);
    try testing.expectEqual(@as(u32, 0x0301), frame.codepoints[cluster.offset + 1]);

    try testing.expect(frame.dirty_rows.len >= 2);
    try testing.expect(frame.row_ids[0].bits[0] != 0 or frame.row_ids[0].bits[1] != 0);
    try testing.expect(!std.mem.eql(u64, &frame.row_ids[0].bits, &frame.row_ids[1].bits));
}

test "render copy keeps default and palette colours for the viewer's theme" {
    const mirror = try root.Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    // Plain, ANSI red on blue, 256-colour 236 background, then truecolor.
    try mirror.write("a\x1b[31;44mb\x1b[0m\x1b[48;5;236mc\x1b[0m\x1b[38;2;1;2;3md");

    const state = try root.RenderState.init(testing.allocator);
    defer state.deinit();
    var frame = try copyFrame(mirror, state);
    defer frame.deinit();

    try testing.expectEqual(render.color_default, frame.default_fg);
    try testing.expectEqual(render.color_default, frame.default_bg);

    const plain = frame.cellAt(0, 0);
    try testing.expectEqual(render.color_default, plain.fg);
    try testing.expectEqual(render.color_default, plain.bg);

    const ansi = frame.cellAt(1, 0);
    try testing.expectEqual(render.color_palette_bit | 1, ansi.fg);
    try testing.expectEqual(render.color_palette_bit | 4, ansi.bg);

    const indexed = frame.cellAt(2, 0);
    try testing.expectEqual(render.color_default, indexed.fg);
    try testing.expectEqual(render.color_palette_bit | 236, indexed.bg);

    const direct = frame.cellAt(3, 0);
    try testing.expectEqual(@as(u32, 0x010203), direct.fg);
    try testing.expectEqual(render.color_default, direct.bg);
}

// Regression test for issue #379:
// Erased cells should preserve their palette background colours.
test "render copy preserves palette colours for erased cells" {
    const mirror = try root.Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();

    // Erase using a 256-colour background.
    try mirror.write("\x1b[48;5;236mabc\r\x1b[K");

    // Erase using an ANSI background on the next row.
    try mirror.write("\r\n\x1b[44mxyz\r\x1b[K");

    const state = try root.RenderState.init(testing.allocator);
    defer state.deinit();
    var frame = try copyFrame(mirror, state);
    defer frame.deinit();

    const indexed_erase = frame.cellAt(0, 0);
    try testing.expectEqual(
        render.color_palette_bit | 236,
        indexed_erase.bg,
    );

    const ansi_erase = frame.cellAt(0, 1);
    try testing.expectEqual(
        render.color_palette_bit | 4,
        ansi_erase.bg,
    );
}

test "clean makes the next copy report only new dirt" {
    const mirror = try root.Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    try mirror.write("one\r\ntwo");
    const state = try root.RenderState.init(testing.allocator);
    defer state.deinit();

    var first = try copyFrame(mirror, state);
    defer first.deinit();
    try state.clean();

    var clean_frame = try copyFrame(mirror, state);
    defer clean_frame.deinit();
    try testing.expectEqual(@as(usize, 0), clean_frame.dirty_rows.len);

    try mirror.write("\r\nthree");
    var next = try copyFrame(mirror, state);
    defer next.deinit();
    try testing.expect(next.dirty_rows.len >= 1);
    var saw_row_two = false;
    for (next.dirty_rows) |row| saw_row_two = saw_row_two or row == 2;
    try testing.expect(saw_row_two);
    try state.clean();
}

test "reusing a render state replaces the previous frame" {
    const mirror = try root.Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    const state = try root.RenderState.init(testing.allocator);
    defer state.deinit();

    try mirror.write("a");
    var first = try copyFrame(mirror, state);
    defer first.deinit();
    try state.clean();

    try mirror.write("b");
    var second = try copyFrame(mirror, state);
    defer second.deinit();
    try testing.expectEqual(@as(u32, 'a'), first.cellAt(0, 0).text);
    try testing.expectEqual(@as(u32, 'b'), second.cellAt(1, 0).text);
    try state.clean();
}

fn exerciseCopy(allocator: std.mem.Allocator) !void {
    const mirror = try root.Mirror.init(allocator, test_size, test_limits);
    defer mirror.deinit();
    try mirror.write("styled \x1b[1;32mgreen\x1b[0m e\xcc\x81 А\r\nsecond");
    const state = try root.RenderState.init(allocator);
    defer state.deinit();
    try state.begin(mirror);
    try state.end();
    var frame = try state.copy(allocator);
    defer frame.deinit();
    try state.clean();
}

test "render copy cleans up after allocation failure at every site" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseCopy, .{});
}
