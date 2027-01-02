//! Immutable, owned copy of the live model. Encoding belongs on the disk worker.

const std = @import("std");
const model = @import("model");
const Allocator = std.mem.Allocator;

pub const version: u8 = 1;
pub const max_file_bytes = 24 * 1024 * 1024;

const IdText = [model.Id.hex_len]u8;

const Window = struct {
    id: IdText,
    title: []const u8,
    active: IdText,
    tabs: []const Tab,
};

const Tab = struct {
    id: IdText,
    title: []const u8,
    focus: IdText,
    zoomed: bool,
    nodes: []const Node,
};

const Split = struct { axis: model.Axis, ratio: f32 };
const Pane = struct {
    kind: model.PaneKind,
    title: []const u8,
    cwd: []const u8,
    url: ?[]const u8,
};

const Node = struct {
    id: IdText,
    body: union(enum) { split: Split, pane: Pane },

    pub fn jsonStringify(self: Node, json: *std.json.Stringify) !void {
        switch (self.body) {
            .split => |split| try json.write(.{ .id = self.id, .split = split }),
            .pane => |pane| try json.write(.{ .id = self.id, .pane = pane }),
        }
    }
};

/// Invoked only for a browser pane, on the model owner. Return true only
/// when its URL may be persisted.
pub const SaveBrowserUrl = struct {
    context: ?*const anyopaque = null,
    allows: *const fn (?*const anyopaque, model.Id) bool,
};

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    windows: []const Window,

    /// The backing allocator must support releasing the copy on the worker.
    /// The caller must keep the model and classification stable during capture.
    pub fn capture(gpa: Allocator, state: *const model.State, urls: SaveBrowserUrl) Allocator.Error!Snapshot {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const windows = try a.alloc(Window, state.windows.items.len);
        for (windows, state.windows.items) |*out, window| {
            const tabs = try a.alloc(Tab, window.tabs.items.len);
            for (tabs, window.tabs.items) |*saved, tab| {
                const nodes = try a.alloc(Node, 2 * model.countPanes(tab.root) - 1);
                var next: usize = 0;
                try copyTree(a, nodes, &next, tab.root, urls);
                saved.* = .{
                    .id = tab.id.toHex(),
                    .title = try a.dupe(u8, tab.title),
                    .focus = tab.focus.toHex(),
                    .zoomed = tab.zoomed,
                    .nodes = nodes,
                };
            }
            out.* = .{
                .id = window.id.toHex(),
                .title = try a.dupe(u8, window.title),
                .active = window.active.toHex(),
                .tabs = tabs,
            };
        }
        return .{ .arena = arena, .windows = windows };
    }

    pub fn deinit(self: *Snapshot) void {
        self.arena.deinit();
        self.* = undefined;
    }

    /// The caller owns the returned bytes.
    pub fn encode(self: *const Snapshot, gpa: Allocator) Allocator.Error![]u8 {
        return std.json.Stringify.valueAlloc(gpa, .{ .version = version, .windows = self.windows }, .{});
    }
};

fn copyTree(
    a: Allocator,
    nodes: []Node,
    next: *usize,
    node: *const model.Node,
    urls: SaveBrowserUrl,
) Allocator.Error!void {
    const out = &nodes[next.*];
    next.* += 1;
    out.id = node.id.toHex();
    switch (node.body) {
        .split => |split| {
            out.body = .{ .split = .{ .axis = split.axis, .ratio = split.ratio } };
            try copyTree(a, nodes, next, split.first, urls);
            try copyTree(a, nodes, next, split.second, urls);
        },
        .pane => |pane| {
            const url = switch (pane.content) {
                .terminal => null,
                .browser => |browser| if (urls.allows(urls.context, node.id)) try a.dupe(u8, browser.url) else null,
                .screen => |screen| try a.dupe(u8, screen.host),
            };
            out.body = .{ .pane = .{
                .kind = std.meta.activeTag(pane.content),
                .title = try a.dupe(u8, pane.title),
                .cwd = try a.dupe(u8, pane.cwd),
                .url = url,
            } };
        },
    }
}
