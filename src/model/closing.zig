//! Layout retained after a user close. These records own no OS resources.
//!
//! Retention is bounded: each scope kind has one slot, so at most a window,
//! a tab and a pane are held at once. Closing again in the same scope replaces
//! the older record and hands its terminal IDs back to the caller.

const std = @import("std");
const tree = @import("state.zig");
const limits = @import("limits.zig");
const Id = @import("id.zig").Id;

pub const grace_ms: u64 = 30 * std.time.ms_per_s;

pub const Kind = enum { window, tab, pane };

pub const kind_count = @typeInfo(Kind).@"enum".field_names.len;

pub const Restored = struct {
    id: Id,
    kind: Kind,
};

pub const Record = struct {
    deadline_ms: u64,
    /// Revision of the close that retained it. Larger is more recent.
    serial: u64,
    content: Content,

    pub const Content = union(Kind) {
        window: struct { item: *tree.Window, index: usize },
        tab: struct { item: *tree.Tab, window: Id, window_index: usize, index: usize, selected: bool },
        pane: struct {
            item: *tree.Node,
            tab: Id,
            window: Id,
            window_index: usize,
            sibling: Id,
            neighbor: Id,
            direction: tree.Direction,
            ratio: f32,
            focus: Id,
            zoomed: bool,
        },
    };

    pub fn id(self: Record) Id {
        return switch (self.content) {
            inline else => |entry| entry.item.id,
        };
    }
    pub fn paneCount(self: Record) usize {
        return switch (self.content) {
            .window => |entry| blk: {
                var total: usize = 0;
                for (entry.item.tabs.items) |tab| total += tree.countPanes(tab.root);
                break :blk total;
            },
            .tab => |entry| tree.countPanes(entry.item.root),
            .pane => 1,
        };
    }

    pub fn collectTerminals(self: Record, batch: *TerminationBatch) void {
        switch (self.content) {
            .window => |entry| for (entry.item.tabs.items) |tab| batch.appendTree(tab.root),
            .tab => |entry| batch.appendTree(entry.item.root),
            .pane => |entry| batch.appendTree(entry.item),
        }
    }
};

/// One optional record per scope kind, stored inline so retention never grows.
pub const Slots = struct {
    entries: [kind_count]?Record = .{ null, null, null },

    pub fn get(self: *Slots, kind: Kind) *?Record {
        return &self.entries[@backingInt(kind)];
    }

    pub fn read(self: *const Slots, kind: Kind) ?Record {
        return self.entries[@backingInt(kind)];
    }

    pub fn slice(self: *const Slots) []const ?Record {
        return &self.entries;
    }
};

/// Terminal IDs handed off to the daemon. Browser panes have no PTY.
pub const TerminationBatch = struct {
    ids: [limits.max_panes]Id = undefined,
    len: usize = 0,

    pub fn items(self: *const TerminationBatch) []const Id {
        return self.ids[0..self.len];
    }

    pub fn appendId(self: *TerminationBatch, id: Id) void {
        std.debug.assert(self.len < self.ids.len);
        self.ids[self.len] = id;
        self.len += 1;
    }

    pub fn appendTree(self: *TerminationBatch, node: *const tree.Node) void {
        switch (node.body) {
            .split => |split| {
                self.appendTree(split.first);
                self.appendTree(split.second);
            },
            .pane => |pane| if (pane.content == .terminal) self.appendId(node.id),
        }
    }
};
