//! Synthetic terminal scripts for the mirror differential suite. Every byte is
//! generated here; no recording or private terminal data is used.
const std = @import("std");
const terminal = @import("terminal");

pub const Boundary = enum { none, utf8, csi, osc, image, synchronized };

pub const boundaries = [_]Boundary{ .utf8, .csi, .osc, .image, .synchronized };

const Fragment = struct {
    bytes: []const u8,
    boundary: Boundary = .none,
};

// Fragments exercise plain text, wide cells, modes, screens, regions,
// hyperlinks and direct images. Boundary fragments carry at least one token
// that can be split at an interior byte.
const fragments = [_]Fragment{
    .{ .bytes = "hello world\r\n" },
    .{ .bytes = "tail without newline" },
    .{ .bytes = "café naïve résumé\r\n", .boundary = .utf8 },
    .{ .bytes = "日本語のテキスト ＡＢＣ\r\n", .boundary = .utf8 },
    .{ .bytes = "emoji 😀🎉 combined e\xcc\x81\r\n", .boundary = .utf8 },
    .{ .bytes = "\x1b[1;31mred\x1b[0m \x1b[4munderline\x1b[0m\r\n", .boundary = .csi },
    .{ .bytes = "\x1b[38;2;12;34;56;48;5;208mtruecolor\x1b[0m\r\n" },
    .{ .bytes = "\x1b[2J\x1b[H\x1b[3;7Hmoved" },
    .{ .bytes = "\x1b[K\x1b[L\x1b[M" },
    .{ .bytes = "\x1b[1;5r\x1b[2;4Hregion\r\nscrolling\x1b[3;1Htext" },
    .{ .bytes = "\x1b[?6h\x1b[2;3Horigin\x1b[?6l" },
    .{ .bytes = "\x1b[?1049h\x1b[Halternate screen\r\n" },
    .{ .bytes = "\x1b[?1049lmain screen\r\n" },
    .{ .bytes = "\x1b[?47h\x1b[Hlegacy alt\x1b[?47l" },
    .{ .bytes = "\x1b]2;window title\x07" },
    .{ .bytes = "\x1b]7;file:///tmp/davinci\x07" },
    .{ .bytes = "\x1b]8;id=1;https://example.test/a\x1b\\linked\x1b]8;;\x1b\\\r\n", .boundary = .osc },
    .{ .bytes = "\x1b]9;notice body\x07" },
    .{ .bytes = "\x1b]133;A\x07prompt\x1b]133;B\x07" },
    .{ .bytes = "\x1b_Ga=t,f=24,s=1,v=1,i=1;AQID\x1b\\", .boundary = .image },
    .{ .bytes = "\x1b_Ga=t,f=24,s=1,v=1,i=2;BAUG\x1b\\", .boundary = .image },
    .{ .bytes = "\x1b[?2026h\x1b[31msynchronized\x1b[0m\r\n", .boundary = .synchronized },
    .{ .bytes = "\x1b[?2026l" },
    .{ .bytes = "\x1b[?1h\x1b[?66h\x1b[>1u" },
    .{ .bytes = "\x1b[?1000h\x1b[?1006h\x1b[?1004h\x1b[?2004h" },
    .{ .bytes = "\x1b[4h\x1b[?7l\x1b[2 q\x1b[?25l" },
    .{ .bytes = "\x1b[?7h\x1b[?25h\x1b[?5h\x1b[?5l" },
    .{ .bytes = "\x1b[?1048h\x1b[?1049h\x1b[?1049l\x1b[?1048l" },
    .{ .bytes = "\x1b[1;1H\x1b[2K\x1b[1S\x1b[1T" },
    .{ .bytes = "wide ＡＢＣＤＥ and narrow abcdef\r\n" },
    .{ .bytes = "\x1b[6n\x1b[c\x1b[>0q" },
};

/// Return the first byte offset strictly inside the fragment's boundary token.
fn boundarySplit(bytes: []const u8, boundary: Boundary) ?usize {
    switch (boundary) {
        .none => return null,
        .utf8 => {
            for (bytes, 0..) |byte, index| {
                if (byte >= 0xc0 and index + 1 < bytes.len) return index + 1;
            }
        },
        .csi => {
            if (std.mem.indexOf(u8, bytes, "\x1b[")) |start| {
                const offset = start + 2;
                if (offset + 1 < bytes.len) return offset + 1;
            }
        },
        .osc => {
            if (std.mem.indexOf(u8, bytes, "\x1b]")) |start| {
                const offset = start + 2;
                if (offset + 1 < bytes.len) return offset + 1;
            }
        },
        .image => {
            if (std.mem.indexOf(u8, bytes, "\x1b_G")) |start| {
                if (std.mem.indexOfScalarPos(u8, bytes, start, ';')) |semicolon| {
                    if (semicolon + 1 < bytes.len - 1) return semicolon + 1;
                }
            }
        },
        .synchronized => {
            const begin = "\x1b[?2026h";
            if (std.mem.indexOf(u8, bytes, begin)) |start| {
                const offset = start + begin.len;
                if (offset + 1 < bytes.len) return offset + 1;
            }
        },
    }
    return null;
}

pub const Op = union(enum) {
    write: []const u8,
    resize: terminal.GridSize,
    reset,
};

pub const Case = struct {
    allocator: std.mem.Allocator,
    initial: terminal.Size,
    ops: []Op,
    cut: usize,
    boundary: Boundary,

    pub fn deinit(self: *Case) void {
        self.allocator.free(self.ops);
        self.* = undefined;
    }
};

const Hazard = struct {
    cut: usize,
    boundary: Boundary,
};

pub fn generate(allocator: std.mem.Allocator, random: std.Random, forced: ?Boundary) !Case {
    var ops: std.ArrayList(Op) = .empty;
    errdefer ops.deinit(allocator);
    var hazards: std.ArrayList(Hazard) = .empty;
    defer hazards.deinit(allocator);

    const initial = terminal.Size{ .grid = .{
        .columns = random.intRangeAtMost(u16, 6, 48),
        .rows = random.intRangeAtMost(u16, 3, 14),
    } };
    var grid = initial.grid;

    var remaining = random.intRangeAtMost(usize, 4, 16);
    var forced_done = forced == null;
    while (remaining > 0) : (remaining -= 1) {
        const choice = random.intRangeAtMost(u8, 0, 9);
        if (choice <= 5) {
            const fragment_index = if (!forced_done)
                randomFragmentFor(forced.?, random)
            else
                random.intRangeAtMost(usize, 0, fragments.len - 1);
            const fragment = fragments[fragment_index];
            const boundary = if (!forced_done) forced.? else fragment.boundary;
            forced_done = true;

            const split = boundarySplit(fragment.bytes, boundary) orelse {
                try ops.append(allocator, .{ .write = fragment.bytes });
                continue;
            };
            if (split == 0 or split >= fragment.bytes.len) {
                try ops.append(allocator, .{ .write = fragment.bytes });
                continue;
            }
            try ops.append(allocator, .{ .write = fragment.bytes[0..split] });
            try hazards.append(allocator, .{ .cut = ops.items.len, .boundary = boundary });

            // Interleave a resize with a partial sequence sometimes. Ordering
            // is explicit in the script, so both roles see the same events.
            if (random.intRangeAtMost(u8, 0, 3) == 0) {
                grid = randomGrid(random);
                try ops.append(allocator, .{ .resize = grid });
            }
            try ops.append(allocator, .{ .write = fragment.bytes[split..] });
        } else if (choice <= 8) {
            grid = randomGrid(random);
            try ops.append(allocator, .{ .resize = grid });
        } else {
            try ops.append(allocator, .{ .reset = {} });
        }
    }

    // A cut before the first or after the last operation is a valid empty
    // prefix or a plain live mirror.
    const cut = if (forced != null and hazards.items.len != 0)
        hazards.items[random.intRangeAtMost(usize, 0, hazards.items.len - 1)].cut
    else
        random.intRangeAtMost(usize, 0, ops.items.len);
    const boundary = if (forced) |value| value else .none;

    return .{
        .allocator = allocator,
        .initial = initial,
        .ops = try ops.toOwnedSlice(allocator),
        .cut = cut,
        .boundary = boundary,
    };
}

fn randomFragmentFor(boundary: Boundary, random: std.Random) usize {
    var matches: [fragments.len]usize = undefined;
    var count: usize = 0;
    for (fragments, 0..) |fragment, index| {
        if (fragment.boundary == boundary) {
            matches[count] = index;
            count += 1;
        }
    }
    std.debug.assert(count != 0);
    return matches[random.intRangeAtMost(usize, 0, count - 1)];
}

fn randomGrid(random: std.Random) terminal.GridSize {
    return .{
        .columns = random.intRangeAtMost(u16, 4, 64),
        .rows = random.intRangeAtMost(u16, 2, 20),
    };
}
