//! Pane rectangles and directional neighbors derived from the shared split tree.

const tree = @import("state.zig");
const Id = @import("id.zig").Id;

pub const Size = struct { width: u32, height: u32 };

pub const Rect = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
};

pub const PaneRect = struct { pane: Id, rect: Rect };

// 144 fractional bits keep both children distinct through 32 splits at the
// minimum ratio. The remaining bits hold the ratio and viewport products.
const Coordinate = u192;
const fraction_bits = 144;
const unit: Coordinate = 1 << fraction_bits;
const ratio_bits = 28;

const Range = struct {
    start: Coordinate,
    end: Coordinate,

    fn split(self: Range, ratio: f32) [2]Range {
        // Every f32 in the accepted ratio range is a multiple of 2^-28.
        const weight: u32 = @intFromFloat(@as(f64, ratio) * (1 << ratio_bits));
        const divider = self.start + ((self.end - self.start) * weight >> ratio_bits);
        return .{ .{ .start = self.start, .end = divider }, .{ .start = divider, .end = self.end } };
    }
};

const Bounds = struct {
    x: Range = .{ .start = 0, .end = unit },
    y: Range = .{ .start = 0, .end = unit },

    fn children(self: Bounds, split: tree.Split) [2]Bounds {
        switch (split.axis) {
            .horizontal => {
                const x = self.x.split(split.ratio);
                return .{ .{ .x = x[0], .y = self.y }, .{ .x = x[1], .y = self.y } };
            },
            .vertical => {
                const y = self.y.split(split.ratio);
                return .{ .{ .x = self.x, .y = y[0] }, .{ .x = self.x, .y = y[1] } };
            },
        }
    }
};

/// Writes visible panes in first-child-first tree order. Shared edges are
/// rounded down once in viewport coordinates, so rectangles tile exactly.
/// A pane can occupy zero pixels. An undersized buffer is left untouched.
pub fn layout(tab: *const tree.Tab, size: Size, output: []PaneRect) error{BufferTooSmall}![]const PaneRect {
    const count = if (tab.zoomed) 1 else tree.countPanes(tab.root);
    if (output.len < count) return error.BufferTooSmall;
    if (tab.zoomed) {
        output[0] = .{ .pane = tab.focus, .rect = .{ .x = 0, .y = 0, .width = size.width, .height = size.height } };
    } else {
        var remaining = output[0..count];
        writeLayout(tab.root, .{}, size, &remaining);
    }
    return output[0..count];
}

fn writeLayout(node: *const tree.Node, bounds: Bounds, size: Size, output: *[]PaneRect) void {
    switch (node.body) {
        .pane => {
            const x = pixel(bounds.x.start, size.width);
            const y = pixel(bounds.y.start, size.height);
            output.*[0] = .{ .pane = node.id, .rect = .{
                .x = x,
                .y = y,
                .width = pixel(bounds.x.end, size.width) - x,
                .height = pixel(bounds.y.end, size.height) - y,
            } };
            output.* = output.*[1..];
        },
        .split => |split| {
            const children = bounds.children(split);
            writeLayout(split.first, children[0], size, output);
            writeLayout(split.second, children[1], size, output);
        },
    }
}

fn pixel(coordinate: Coordinate, extent: u32) u32 {
    return @intCast((coordinate * extent) >> fraction_bits);
}

/// Finds an edge-sharing neighbor in the unzoomed layout. Prefer the
/// largest shared edge, then the closest center along that edge. Exact
/// ties follow tree order. Corner contact alone and wrapping are excluded.
pub fn neighbor(tab: *const tree.Tab, from: Id, direction: tree.Direction) ?Id {
    const source = findBounds(tab.root, .{}, from) orelse return null;
    var search: Search = .{
        .direction = direction,
        .edge = switch (direction) {
            .left => source.x.start,
            .right => source.x.end,
            .up => source.y.start,
            .down => source.y.end,
        },
        .across = if (direction.axis() == .horizontal) source.y else source.x,
    };
    search.visit(tab.root, .{});
    return if (search.best) |best| best.pane else null;
}

fn findBounds(node: *const tree.Node, bounds: Bounds, pane: Id) ?Bounds {
    switch (node.body) {
        .pane => return if (node.id == pane) bounds else null,
        .split => |split| {
            const children = bounds.children(split);
            return findBounds(split.first, children[0], pane) orelse findBounds(split.second, children[1], pane);
        },
    }
}

const Search = struct {
    direction: tree.Direction,
    edge: Coordinate,
    across: Range,
    best: ?struct { pane: Id, overlap: Coordinate, distance: Coordinate } = null,

    fn visit(self: *Search, node: *const tree.Node, bounds: Bounds) void {
        const along, const across = if (self.direction.axis() == .horizontal)
            .{ bounds.x, bounds.y }
        else
            .{ bounds.y, bounds.x };
        const start = @max(self.across.start, across.start);
        const end = @min(self.across.end, across.end);
        if (start >= end) return;

        const toward_start = self.direction == .left or self.direction == .up;
        if (toward_start) {
            if (self.edge <= along.start or self.edge > along.end) return;
        } else {
            if (self.edge < along.start or self.edge >= along.end) return;
        }
        switch (node.body) {
            .pane => {
                if (self.edge != (if (toward_start) along.end else along.start)) return;
                const overlap = end - start;
                const center = across.start + across.end;
                const source_center = self.across.start + self.across.end;
                const distance = @max(center, source_center) - @min(center, source_center);
                if (self.best) |best| {
                    if (overlap < best.overlap or (overlap == best.overlap and distance >= best.distance)) return;
                }
                self.best = .{ .pane = node.id, .overlap = overlap, .distance = distance };
            },
            .split => |split| {
                const children = bounds.children(split);
                self.visit(split.first, children[0]);
                self.visit(split.second, children[1]);
            },
        }
    }
};
