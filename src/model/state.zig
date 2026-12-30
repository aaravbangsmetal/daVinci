//! The window tree and its reducer.
//!
//! `State.apply` takes an action and either applies all of it, bumps
//! `revision` by one and returns the events it caused, or returns an error and
//! leaves the tree and revision exactly as they were. Each action validates,
//! then allocates everything it needs, then commits with steps that cannot
//! fail. Running out of memory is an error like any other.
//!
//! IDs use the `std.Random` given to `init`. The daemon passes a
//! cryptographic source; tests pass a seeded one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const limits = @import("limits.zig");
const identifiers = @import("id.zig");
const geometry = @import("geometry.zig");
pub const closing = @import("closing.zig");
const Id = identifiers.Id;

/// How a split arranges its two children.
pub const Axis = enum {
    /// Side by side; `first` is on the left.
    horizontal,
    /// Stacked; `first` is on top.
    vertical,
};

/// A direction for placing or focusing a pane.
pub const Direction = enum {
    left,
    right,
    up,
    down,

    pub fn axis(self: Direction) Axis {
        return switch (self) {
            .left, .right => .horizontal,
            .up, .down => .vertical,
        };
    }

    /// True when the new pane becomes the split's first child.
    fn newIsFirst(self: Direction) bool {
        return self == .left or self == .up;
    }
};

pub const PaneKind = enum { terminal, browser, screen };

pub const Content = union(PaneKind) {
    terminal,
    browser: Browser,
    screen: Screen,
};

pub const Browser = struct {
    url: []const u8,
};

pub const Screen = struct {
    host: []const u8,
};

pub const Pane = struct {
    content: Content,
    title: []const u8,
    cwd: []const u8,
};

pub const Split = struct {
    axis: Axis,
    /// Share of the split's size given to `first`, in [0.05, 0.95].
    ratio: f32,
    first: *Node,
    second: *Node,
};

/// A split or a pane. A pane's ID is its node's ID.
pub const Node = struct {
    id: Id,
    parent: ?*Node,
    body: Body,

    pub const Body = union(enum) {
        split: Split,
        pane: Pane,
    };
};

pub const Tab = struct {
    id: Id,
    title: []const u8,
    root: *Node,
    /// The tab's focused pane.
    focus: Id,
    /// Show only the focused pane, using the whole viewport.
    zoomed: bool = false,
};

pub const Window = struct {
    id: Id,
    title: []const u8,
    /// Never empty.
    tabs: std.ArrayList(*Tab),
    /// The window's selected tab.
    active: Id,
};

/// Contents of a pane being created.
pub const NewPane = struct {
    content: NewContent = .terminal,
    cwd: []const u8 = "",
};

pub const NewContent = union(PaneKind) {
    terminal,
    browser: []const u8,
    screen: []const u8,
};

pub const Action = union(enum) {
    create_window: struct { title: []const u8 = "", tab_title: []const u8 = "", pane: NewPane = .{} },
    close_window: struct { window: Id, now_ms: u64 },
    /// Inserts at `index`, or after the last tab when null, and selects it.
    new_tab: struct { window: Id, index: ?usize = null, title: []const u8 = "", pane: NewPane = .{} },
    /// Closing a window's last tab closes the window.
    close_tab: struct { tab: Id, now_ms: u64 },
    /// Moves a tab to `index` in `window`, which may be its own window, and
    /// selects it. Moving a window's last tab out closes that window.
    move_tab: struct { tab: Id, window: Id, index: usize },
    select_tab: struct { tab: Id },
    /// Replaces `pane` with a split holding it and a new pane, and focuses
    /// the new pane.
    split_pane: struct { pane: Id, direction: Direction, new_pane: NewPane = .{} },
    /// The sibling takes the closed pane's place. Closing a tab's last pane
    /// closes the tab.
    close_pane: struct { pane: Id, now_ms: u64 },
    /// Restores the most recent unexpired close, or the identified record.
    undo_close: struct { now_ms: u64, closed_id: ?Id = null },
    /// Non-finite ratios are rejected; others are clamped to [0.05, 0.95].
    set_ratio: struct { split: Id, ratio: f32 },
    /// Focuses the pane and selects its tab.
    focus_pane: struct { pane: Id },
    /// Focuses a neighbor of the tab's current pane if one exists.
    focus_direction: struct { tab: Id, direction: Direction },
    /// Balance tracks on each axis within this tab's existing topology.
    equalize: struct { tab: Id },
    /// Fill the tab with its focused pane. A single pane is already full size.
    set_zoom: struct { tab: Id, zoomed: bool },
    /// Move a pane beside a target pane, which may belong to another tab.
    /// A move changes focus to that pane and closes any emptied tab or window.
    /// Dropping a pane on itself or in its current position does nothing.
    move_pane: struct { pane: Id, target: Id, direction: Direction },
    /// Exchange the positions of two panes in one tab. Focus follows the ID.
    swap_panes: struct { first: Id, second: Id },
    rename_window: struct { window: Id, title: []const u8 },
    rename_tab: struct { tab: Id, title: []const u8 },
    set_pane_title: struct { pane: Id, title: []const u8 },
    set_pane_cwd: struct { pane: Id, cwd: []const u8 },
    set_pane_url: struct { pane: Id, url: []const u8 },
};

/// What an applied action changed. Read titles, paths and URLs from the
/// state right after `apply`. An action that changes nothing, such as
/// focusing the focused pane, has no events but still counts as a revision.
pub const Event = union(enum) {
    window_created: struct { window: Id },
    window_closed: struct { window: Id },
    window_renamed: struct { window: Id },
    tab_created: struct { window: Id, tab: Id, index: usize },
    tab_closed: struct { window: Id, tab: Id },
    tab_moved: struct { tab: Id, from: Id, to: Id, index: usize },
    tab_selected: struct { window: Id, tab: Id },
    tab_renamed: struct { tab: Id },
    pane_created: struct { tab: Id, pane: Id, kind: PaneKind },
    /// Emitted for every pane removed, including those in a closed tab or
    /// window, before that tab's or window's own event.
    pane_closed: struct { tab: Id, pane: Id },
    /// A retained layout is visible again. Read its placement from State.
    /// The daemon keeps using the same pane content and process.
    close_restored: closing.Restored,
    /// The split topology, pane positions or zoom changed in the tab.
    layout_changed: struct { tab: Id },
    /// The pane changed tabs without closing or creating its underlying content.
    pane_moved: struct { pane: Id, from: Id, to: Id },
    ratio_changed: struct { split: Id },
    focus_changed: struct { tab: Id, pane: Id },
    pane_title_changed: struct { pane: Id },
    pane_cwd_changed: struct { pane: Id },
    pane_url_changed: struct { pane: Id },
};

pub const Error = error{
    UnknownWindow,
    UnknownTab,
    UnknownPane,
    UnknownSplit,
    DifferentTabs,
    TooManyWindows,
    TooManyTabs,
    TooManyPanes,
    SplitTooDeep,
    TitleTooLong,
    PathTooLong,
    UrlTooLong,
    /// Text is not valid UTF-8, or a path or URL contains NUL.
    InvalidText,
    InvalidRatio,
    InvalidIndex,
    NotBrowser,
    RevisionExhausted,
    NothingToUndo,
    Stopped,
    OutOfMemory,
};

pub const WindowRef = struct { window: *Window, index: usize };
pub const TabRef = struct { window: *Window, window_index: usize, tab: *Tab, index: usize };
pub const NodeRef = struct { window: *Window, window_index: usize, tab: *Tab, tab_index: usize, node: *Node };

/// Owns windows, each window's tabs, and each tab's tree and text. Parent
/// pointers borrow from that tree. Callers inspect these objects and mutate
/// them through apply. References are only valid while their objects are
/// live. Detached records own the removed objects until undo, expiry or stop.
pub const State = struct {
    gpa: Allocator,
    id_generator: identifiers.Generator,
    /// Number of actions applied.
    revision: u64 = 0,
    windows: std.ArrayList(*Window) = .empty,
    tab_count: usize = 0,
    pane_count: usize = 0,
    events: std.ArrayList(Event) = .empty,
    /// At most one detached layout per scope kind. Inline, never grows.
    closing: closing.Slots = .{},
    closing_pane_count: usize = 0,
    /// Terminal IDs freed during the last apply because a same-kind close
    /// replaced an older record. The caller terminates them.
    released: closing.TerminationBatch = .{},
    stopped: bool = false,

    pub fn init(gpa: Allocator, random: std.Random) State {
        return .{ .gpa = gpa, .id_generator = identifiers.Generator.init(random) };
    }

    pub fn deinit(self: *State) void {
        for (self.windows.items) |window| self.destroyWindow(window);
        for (self.closing.slice()) |maybe| if (maybe) |record| self.destroyClosing(record);
        self.windows.deinit(self.gpa);
        self.events.deinit(self.gpa);
        self.* = undefined;
    }

    /// Terminal IDs released by the last apply. Valid until the next apply.
    pub fn releasedTerminals(self: *const State) []const Id {
        return self.released.items();
    }

    /// Applies `action`. The returned events stay valid until the next call.
    pub fn apply(self: *State, action: Action) Error![]const Event {
        if (self.stopped) return error.Stopped;
        if (self.revision == std.math.maxInt(u64)) return error.RevisionExhausted;
        self.events.clearRetainingCapacity();
        self.released.len = 0;
        switch (action) {
            .create_window => |a| try self.createWindow(a.title, a.tab_title, a.pane),
            .close_window => |a| try self.closeWindow(a.window, a.now_ms),
            .new_tab => |a| try self.newTab(a.window, a.index, a.title, a.pane),
            .close_tab => |a| try self.closeTab(a.tab, a.now_ms),
            .move_tab => |a| try self.moveTab(a.tab, a.window, a.index),
            .select_tab => |a| try self.selectTab(a.tab),
            .split_pane => |a| try self.splitPane(a.pane, a.direction, a.new_pane),
            .close_pane => |a| try self.closePane(a.pane, a.now_ms),
            .undo_close => |a| try self.undoClose(a.closed_id, a.now_ms),
            .set_ratio => |a| try self.setRatio(a.split, a.ratio),
            .focus_pane => |a| try self.focusPane(a.pane),
            .focus_direction => |a| try self.focusDirection(a.tab, a.direction),
            .equalize => |a| try self.equalize(a.tab),
            .set_zoom => |a| try self.setZoom(a.tab, a.zoomed),
            .move_pane => |a| try self.movePane(a.pane, a.target, a.direction),
            .swap_panes => |a| try self.swapPanes(a.first, a.second),
            .rename_window => |a| try self.renameWindow(a.window, a.title),
            .rename_tab => |a| try self.renameTab(a.tab, a.title),
            .set_pane_title => |a| try self.setPaneText(a.pane, .title, a.title),
            .set_pane_cwd => |a| try self.setPaneText(a.pane, .cwd, a.cwd),
            .set_pane_url => |a| try self.setPaneText(a.pane, .url, a.url),
        }
        self.revision += 1;
        return self.events.items;
    }

    pub fn findWindow(self: *const State, id: Id) ?WindowRef {
        for (self.windows.items, 0..) |window, i| {
            if (window.id == id) return .{ .window = window, .index = i };
        }
        return null;
    }

    pub fn findTab(self: *const State, id: Id) ?TabRef {
        for (self.windows.items, 0..) |window, wi| {
            for (window.tabs.items, 0..) |tab, ti| {
                if (tab.id == id) return .{ .window = window, .window_index = wi, .tab = tab, .index = ti };
            }
        }
        return null;
    }

    /// Finds a split or pane.
    pub fn findNode(self: *const State, id: Id) ?NodeRef {
        for (self.windows.items, 0..) |window, wi| {
            for (window.tabs.items, 0..) |tab, ti| {
                if (findInTree(tab.root, id)) |node| {
                    return .{ .window = window, .window_index = wi, .tab = tab, .tab_index = ti, .node = node };
                }
            }
        }
        return null;
    }

    pub fn findPane(self: *const State, id: Id) ?NodeRef {
        const ref = self.findNode(id) orelse return null;
        return if (ref.node.body == .pane) ref else null;
    }

    fn reserveEvents(self: *State, n: usize) Error!void {
        try self.events.ensureUnusedCapacity(self.gpa, n);
    }

    fn emit(self: *State, event: Event) void {
        self.events.appendAssumeCapacity(event);
    }

    // Window actions.

    fn createWindow(self: *State, title: []const u8, tab_title: []const u8, spec: NewPane) Error!void {
        if (self.windows.items.len >= limits.max_windows) return error.TooManyWindows;
        if (self.tab_count >= limits.max_tabs) return error.TooManyTabs;
        if (self.pane_count + self.closing_pane_count >= limits.max_panes) return error.TooManyPanes;
        try checkTitle(title);
        try checkTitle(tab_title);
        try checkNewPane(spec);
        const ids = self.id_generator.forRevision(3, self.revision);
        try self.reserveEvents(3);
        try self.windows.ensureUnusedCapacity(self.gpa, 1);

        const pane = try self.newPaneNode(ids[2], spec);
        errdefer self.destroyTree(pane);
        const tab = try self.newTabShell(ids[1], tab_title, pane);
        errdefer self.destroyTabShell(tab);
        const window = try self.gpa.create(Window);
        errdefer self.gpa.destroy(window);
        const owned_title = try self.gpa.dupe(u8, title);
        errdefer self.gpa.free(owned_title);
        window.* = .{ .id = ids[0], .title = owned_title, .tabs = .empty, .active = tab.id };
        try window.tabs.append(self.gpa, tab);

        self.windows.appendAssumeCapacity(window);
        self.tab_count += 1;
        self.pane_count += 1;
        self.emit(.{ .window_created = .{ .window = window.id } });
        self.emit(.{ .tab_created = .{ .window = window.id, .tab = tab.id, .index = 0 } });
        self.emit(.{ .pane_created = .{ .tab = tab.id, .pane = pane.id, .kind = std.meta.activeTag(spec.content) } });
    }

    fn closeWindow(self: *State, id: Id, now_ms: u64) Error!void {
        const ref = self.findWindow(id) orelse return error.UnknownWindow;
        var panes: usize = 0;
        for (ref.window.tabs.items) |tab| panes += countPanes(tab.root);
        try self.reserveEvents(1 + ref.window.tabs.items.len + panes);
        self.retain(.{ .window = .{ .item = ref.window, .index = ref.index } }, now_ms, panes);
        _ = self.windows.orderedRemove(ref.index);
        self.tab_count -= ref.window.tabs.items.len;
        for (ref.window.tabs.items) |tab| self.emitTabClosed(ref.window, tab);
        self.emit(.{ .window_closed = .{ .window = id } });
    }

    fn renameWindow(self: *State, id: Id, title: []const u8) Error!void {
        const ref = self.findWindow(id) orelse return error.UnknownWindow;
        try checkTitle(title);
        try self.reserveEvents(1);
        const owned = try self.gpa.dupe(u8, title);
        self.gpa.free(ref.window.title);
        ref.window.title = owned;
        self.emit(.{ .window_renamed = .{ .window = id } });
    }

    // Tab actions.

    fn newTab(self: *State, window_id: Id, index: ?usize, title: []const u8, spec: NewPane) Error!void {
        const window = (self.findWindow(window_id) orelse return error.UnknownWindow).window;
        const at = index orelse window.tabs.items.len;
        if (at > window.tabs.items.len) return error.InvalidIndex;
        if (self.tab_count >= limits.max_tabs) return error.TooManyTabs;
        if (self.pane_count + self.closing_pane_count >= limits.max_panes) return error.TooManyPanes;
        try checkTitle(title);
        try checkNewPane(spec);
        const ids = self.id_generator.forRevision(2, self.revision);
        try self.reserveEvents(3);
        try window.tabs.ensureUnusedCapacity(self.gpa, 1);

        const pane = try self.newPaneNode(ids[1], spec);
        errdefer self.destroyTree(pane);
        const tab = try self.newTabShell(ids[0], title, pane);

        window.tabs.insertAssumeCapacity(at, tab);
        window.active = tab.id;
        self.tab_count += 1;
        self.pane_count += 1;
        self.emit(.{ .tab_created = .{ .window = window.id, .tab = tab.id, .index = at } });
        self.emit(.{ .pane_created = .{ .tab = tab.id, .pane = pane.id, .kind = std.meta.activeTag(spec.content) } });
        self.emit(.{ .tab_selected = .{ .window = window.id, .tab = tab.id } });
    }

    fn closeTab(self: *State, id: Id, now_ms: u64) Error!void {
        const ref = self.findTab(id) orelse return error.UnknownTab;
        const window = ref.window;
        if (window.tabs.items.len == 1) return self.closeWindow(window.id, now_ms);
        const panes = countPanes(ref.tab.root);
        try self.reserveEvents(panes + 2);
        self.retain(.{ .tab = .{
            .item = ref.tab,
            .window = window.id,
            .window_index = ref.window_index,
            .index = ref.index,
            .selected = window.active == id,
        } }, now_ms, panes);
        _ = window.tabs.orderedRemove(ref.index);
        self.tab_count -= 1;
        self.emitTabClosed(window, ref.tab);
        if (window.active == id) {
            self.commitSelect(window, window.tabs.items[@min(ref.index, window.tabs.items.len - 1)].id);
        }
    }

    fn moveTab(self: *State, id: Id, to_id: Id, index: usize) Error!void {
        const ref = self.findTab(id) orelse return error.UnknownTab;
        const to = self.findWindow(to_id) orelse return error.UnknownWindow;
        const from = ref.window;
        const same = from == to.window;
        const max_index = if (same) from.tabs.items.len - 1 else to.window.tabs.items.len;
        if (index > max_index) return error.InvalidIndex;
        try self.reserveEvents(3);
        if (!same) try to.window.tabs.ensureUnusedCapacity(self.gpa, 1);

        _ = from.tabs.orderedRemove(ref.index);
        to.window.tabs.insertAssumeCapacity(index, ref.tab);
        self.emit(.{ .tab_moved = .{ .tab = id, .from = from.id, .to = to.window.id, .index = index } });
        if (to.window.active != id) {
            to.window.active = id;
            self.emit(.{ .tab_selected = .{ .window = to.window.id, .tab = id } });
        }
        if (same) return;
        if (from.tabs.items.len == 0) {
            // `to` is not `from`, so removing `from` cannot move `to`'s tabs.
            _ = self.windows.orderedRemove(ref.window_index);
            self.emit(.{ .window_closed = .{ .window = from.id } });
            self.destroyWindow(from);
        } else if (from.active == id) {
            const next = from.tabs.items[@min(ref.index, from.tabs.items.len - 1)];
            from.active = next.id;
            self.emit(.{ .tab_selected = .{ .window = from.id, .tab = next.id } });
        }
    }

    fn selectTab(self: *State, id: Id) Error!void {
        const ref = self.findTab(id) orelse return error.UnknownTab;
        try self.reserveEvents(1);
        if (ref.window.active == id) return;
        ref.window.active = id;
        self.emit(.{ .tab_selected = .{ .window = ref.window.id, .tab = id } });
    }

    fn renameTab(self: *State, id: Id, title: []const u8) Error!void {
        const ref = self.findTab(id) orelse return error.UnknownTab;
        try checkTitle(title);
        try self.reserveEvents(1);
        const owned = try self.gpa.dupe(u8, title);
        self.gpa.free(ref.tab.title);
        ref.tab.title = owned;
        self.emit(.{ .tab_renamed = .{ .tab = id } });
    }

    // Pane actions.

    fn splitPane(self: *State, id: Id, direction: Direction, spec: NewPane) Error!void {
        const ref = self.findPane(id) orelse return error.UnknownPane;
        if (self.pane_count + self.closing_pane_count >= limits.max_panes) return error.TooManyPanes;
        if (depth(ref.node) + 1 > limits.max_split_depth) return error.SplitTooDeep;
        try checkNewPane(spec);
        const ids = self.id_generator.forRevision(2, self.revision);
        try self.reserveEvents(3);

        const added = try self.newPaneNode(ids[1], spec);
        errdefer self.destroyTree(added);
        const split = try self.gpa.create(Node);

        insertSplit(ref.tab, ref.node, added, split, ids[0], direction);
        ref.tab.focus = added.id;
        ref.tab.zoomed = false;
        self.pane_count += 1;
        self.emit(.{ .pane_created = .{ .tab = ref.tab.id, .pane = added.id, .kind = std.meta.activeTag(spec.content) } });
        self.emit(.{ .layout_changed = .{ .tab = ref.tab.id } });
        self.emit(.{ .focus_changed = .{ .tab = ref.tab.id, .pane = added.id } });
    }

    fn insertSplit(tab: *Tab, old: *Node, added: *Node, split: *Node, split_id: Id, direction: Direction) void {
        const new_first = direction.newIsFirst();
        split.* = .{ .id = split_id, .parent = old.parent, .body = .{ .split = .{
            .axis = direction.axis(),
            .ratio = 0.5,
            .first = if (new_first) added else old,
            .second = if (new_first) old else added,
        } } };
        childSlot(tab, old).* = split;
        old.parent = split;
        added.parent = split;
    }

    fn closePane(self: *State, id: Id, now_ms: u64) Error!void {
        const ref = self.findPane(id) orelse return error.UnknownPane;
        const tab = ref.tab;
        const parent = ref.node.parent orelse return self.closeTab(tab.id, now_ms);
        const split = parent.body.split;
        const first = split.first == ref.node;
        const sibling = if (first) split.second else split.first;
        const direction: Direction = switch (split.axis) {
            .horizontal => if (first) .left else .right,
            .vertical => if (first) .up else .down,
        };
        try self.reserveEvents(3);
        self.retain(.{ .pane = .{
            .item = ref.node,
            .tab = tab.id,
            .window = ref.window.id,
            .window_index = ref.window_index,
            .sibling = sibling.id,
            .neighbor = (if (first) firstPane(sibling) else lastPane(sibling)).id,
            .direction = direction,
            .ratio = split.ratio,
            .focus = tab.focus,
            .zoomed = tab.zoomed,
        } }, now_ms, 1);

        const next = self.detachPane(ref, parent);
        self.emit(.{ .pane_closed = .{ .tab = tab.id, .pane = id } });
        self.emit(.{ .layout_changed = .{ .tab = tab.id } });
        if (tab.focus == id) {
            tab.zoomed = false;
            self.commitFocus(tab, next.id);
        }
        if (tab.root.body == .pane) tab.zoomed = false;
    }

    /// Promote the sibling and return its nearest pane for focus repair.
    fn detachPane(self: *State, ref: NodeRef, parent: *Node) *Node {
        const split = parent.body.split;
        const removed_first = split.first == ref.node;
        const sibling = if (removed_first) split.second else split.first;
        childSlot(ref.tab, parent).* = sibling;
        sibling.parent = parent.parent;
        ref.node.parent = null;
        self.gpa.destroy(parent);
        return if (removed_first) firstPane(sibling) else lastPane(sibling);
    }

    fn setRatio(self: *State, id: Id, ratio: f32) Error!void {
        const ref = self.findNode(id) orelse return error.UnknownSplit;
        if (ref.node.body != .split) return error.UnknownSplit;
        if (!std.math.isFinite(ratio)) return error.InvalidRatio;
        try self.reserveEvents(1);
        ref.node.body.split.ratio = std.math.clamp(ratio, limits.min_ratio, limits.max_ratio);
        self.emit(.{ .ratio_changed = .{ .split = id } });
    }

    fn focusPane(self: *State, id: Id) Error!void {
        const ref = self.findPane(id) orelse return error.UnknownPane;
        try self.reserveEvents(3);
        if (ref.tab.focus != id and ref.tab.zoomed) {
            ref.tab.zoomed = false;
            self.emit(.{ .layout_changed = .{ .tab = ref.tab.id } });
        }
        self.commitFocus(ref.tab, id);
        self.commitSelect(ref.window, ref.tab.id);
    }

    fn commitFocus(self: *State, tab: *Tab, id: Id) void {
        if (tab.focus == id) return;
        tab.focus = id;
        self.emit(.{ .focus_changed = .{ .tab = tab.id, .pane = id } });
    }

    fn commitSelect(self: *State, window: *Window, id: Id) void {
        if (window.active == id) return;
        window.active = id;
        self.emit(.{ .tab_selected = .{ .window = window.id, .tab = id } });
    }

    fn focusDirection(self: *State, id: Id, direction: Direction) Error!void {
        const tab = (self.findTab(id) orelse return error.UnknownTab).tab;
        const next = geometry.neighbor(tab, tab.focus, direction) orelse return;
        try self.focusPane(next);
    }

    fn setZoom(self: *State, id: Id, zoomed: bool) Error!void {
        const tab = (self.findTab(id) orelse return error.UnknownTab).tab;
        if (tab.zoomed == zoomed or tab.root.body == .pane) return;
        try self.reserveEvents(1);
        tab.zoomed = zoomed;
        self.emit(.{ .layout_changed = .{ .tab = id } });
    }

    fn equalize(self: *State, id: Id) Error!void {
        const tab = (self.findTab(id) orelse return error.UnknownTab).tab;
        try self.reserveEvents(countPanes(tab.root) - 1);
        _ = self.equalizeSubtree(tab.root);
    }

    const Tracks = struct { columns: usize, rows: usize };

    fn equalizeSubtree(self: *State, node: *Node) Tracks {
        if (node.body == .pane) return .{ .columns = 1, .rows = 1 };
        const split = &node.body.split;
        const first = self.equalizeSubtree(split.first);
        const second = self.equalizeSubtree(split.second);
        // Tracks add on the split axis and share space on the other axis.
        const tracks: Tracks = switch (split.axis) {
            .horizontal => .{ .columns = first.columns + second.columns, .rows = @max(first.rows, second.rows) },
            .vertical => .{ .columns = @max(first.columns, second.columns), .rows = first.rows + second.rows },
        };
        const share, const total = switch (split.axis) {
            .horizontal => .{ first.columns, tracks.columns },
            .vertical => .{ first.rows, tracks.rows },
        };
        const ratio = @as(f32, @floatFromInt(share)) / @as(f32, @floatFromInt(total));
        const clamped = std.math.clamp(ratio, limits.min_ratio, limits.max_ratio);
        if (split.ratio != clamped) {
            split.ratio = clamped;
            self.emit(.{ .ratio_changed = .{ .split = node.id } });
        }
        return tracks;
    }

    fn movePane(self: *State, id: Id, target_id: Id, direction: Direction) Error!void {
        const source = self.findPane(id) orelse return error.UnknownPane;
        const target = self.findPane(target_id) orelse return error.UnknownPane;
        if (source.node == target.node) return;
        const parent = source.node.parent;
        var target_depth = depth(target.node);
        if (parent) |p| {
            const split = p.body.split;
            if (p == target.node.parent and split.axis == direction.axis() and
                (split.first == source.node) == direction.newIsFirst()) return;
            // Promotion shortens the target's path only inside this split.
            if (hasAncestor(target.node, p)) target_depth -= 1;
        }
        if (target_depth >= limits.max_split_depth) return error.SplitTooDeep;
        try self.reserveEvents(6);
        const split = try self.gpa.create(Node);
        const ids = self.id_generator.forRevision(1, self.revision);

        const same_tab = source.tab == target.tab;
        if (parent) |p| {
            const next = self.detachPane(source, p);
            if (!same_tab) {
                source.tab.zoomed = false;
                self.emit(.{ .layout_changed = .{ .tab = source.tab.id } });
                if (source.tab.focus == id) self.commitFocus(source.tab, next.id);
            }
        }
        insertSplit(target.tab, target.node, source.node, split, ids[0], direction);
        target.tab.zoomed = false;
        if (!same_tab) self.emit(.{ .pane_moved = .{ .pane = id, .from = source.tab.id, .to = target.tab.id } });
        self.emit(.{ .layout_changed = .{ .tab = target.tab.id } });
        self.commitFocus(target.tab, id);
        self.commitSelect(target.window, target.tab.id);
        if (parent == null) self.removeEmptyTab(source);
    }

    /// Frees the shells left by moving a tab's only pane.
    fn removeEmptyTab(self: *State, source: NodeRef) void {
        const window = source.window;
        const id = source.tab.id;
        _ = window.tabs.orderedRemove(source.tab_index);
        self.emit(.{ .tab_closed = .{ .window = window.id, .tab = id } });
        self.destroyTabShell(source.tab);
        self.tab_count -= 1;
        if (window.tabs.items.len == 0) {
            _ = self.windows.orderedRemove(source.window_index);
            self.emit(.{ .window_closed = .{ .window = window.id } });
            self.destroyWindow(window);
        } else if (window.active == id) {
            const next = window.tabs.items[@min(source.tab_index, window.tabs.items.len - 1)];
            self.commitSelect(window, next.id);
        }
    }

    fn swapPanes(self: *State, first_id: Id, second_id: Id) Error!void {
        const first = self.findPane(first_id) orelse return error.UnknownPane;
        const second = self.findPane(second_id) orelse return error.UnknownPane;
        if (first.tab != second.tab) return error.DifferentTabs;
        if (first.node == second.node) return;
        try self.reserveEvents(1);
        // Take both slots before writing either, including for siblings.
        const first_slot = childSlot(first.tab, first.node);
        const second_slot = childSlot(second.tab, second.node);
        std.mem.swap(*Node, first_slot, second_slot);
        std.mem.swap(?*Node, &first.node.parent, &second.node.parent);
        self.emit(.{ .layout_changed = .{ .tab = first.tab.id } });
    }

    const PaneText = enum { title, cwd, url };

    fn setPaneText(self: *State, id: Id, comptime field: PaneText, text: []const u8) Error!void {
        const ref = self.findPane(id) orelse return error.UnknownPane;
        const pane = &ref.node.body.pane;
        switch (field) {
            .title => try checkTitle(text),
            .cwd => try checkPath(text),
            .url => {
                if (pane.content != .browser) return error.NotBrowser;
                try checkUrl(text);
            },
        }
        try self.reserveEvents(1);
        const owned = try self.gpa.dupe(u8, text);
        const slot = switch (field) {
            .title => &pane.title,
            .cwd => &pane.cwd,
            .url => &pane.content.browser.url,
        };
        self.gpa.free(slot.*);
        slot.* = owned;
        self.emit(switch (field) {
            .title => .{ .pane_title_changed = .{ .pane = id } },
            .cwd => .{ .pane_cwd_changed = .{ .pane = id } },
            .url => .{ .pane_url_changed = .{ .pane = id } },
        });
    }

    // Closing records.

    /// Moves a detached layout into its scope's slot. A previous record of the
    /// same kind is finalized first so its terminals cannot be stranded.
    fn retain(self: *State, content: closing.Record.Content, now_ms: u64, panes: usize) void {
        const slot = self.closing.get(std.meta.activeTag(content));
        if (slot.*) |old| {
            self.closing_pane_count -= old.paneCount();
            old.collectTerminals(&self.released);
            self.destroyClosing(old);
        }
        slot.* = .{
            .deadline_ms = now_ms +| closing.grace_ms,
            .serial = self.revision,
            .content = content,
        };
        self.pane_count -= panes;
        self.closing_pane_count += panes;
    }

    fn undoClose(self: *State, id: ?Id, now_ms: u64) Error!void {
        var found: ?closing.Record = null;
        var found_index: usize = 0;
        for (self.closing.slice(), 0..) |maybe, index| {
            const record = maybe orelse continue;
            if (record.deadline_ms <= now_ms) continue;
            if (id) |want| {
                if (record.id() != want) continue;
            }
            if (found == null or record.serial > found.?.serial) {
                found = record;
                found_index = index;
            }
        }
        const record = found orelse return error.NothingToUndo;
        try self.restore(record);
        self.closing.entries[found_index] = null;
        self.emit(.{ .close_restored = .{ .id = record.id(), .kind = std.meta.activeTag(record.content) } });
    }

    fn restore(self: *State, record: closing.Record) Error!void {
        try self.reserveEvents(1);
        const panes = record.paneCount();
        switch (record.content) {
            .window => |entry| {
                if (self.windows.items.len >= limits.max_windows) return error.TooManyWindows;
                const tabs = entry.item.tabs.items.len;
                if (self.tab_count + tabs > limits.max_tabs) return error.TooManyTabs;
                const index = @min(entry.index, self.windows.items.len);
                try self.windows.insert(self.gpa, index, entry.item);
                self.tab_count += tabs;
            },
            .tab => |entry| {
                const window = self.restoreWindow(entry.window, entry.window_index);
                const window_id = if (window == null)
                    self.id_generator.forRevision(1, self.revision)[0]
                else
                    Id.none;
                try self.restoreTab(entry.item, window, entry.index, entry.selected, window_id);
            },
            .pane => |entry| {
                if (self.findTab(entry.tab)) |ref| {
                    const root = ref.tab.root;
                    const preferred = findInTree(root, entry.sibling) orelse
                        findInTree(root, entry.neighbor) orelse root;
                    if (nearestSplitAnchor(preferred, entry.direction.newIsFirst())) |anchor| {
                        const split = try self.gpa.create(Node);
                        const split_id = self.id_generator.forRevision(1, self.revision)[0];
                        insertSplit(ref.tab, anchor, entry.item, split, split_id, entry.direction);
                        split.body.split.ratio = entry.ratio;
                        ref.tab.focus = if (findInTree(ref.tab.root, entry.focus) != null) entry.focus else entry.item.id;
                        ref.tab.zoomed = entry.zoomed and ref.tab.focus == entry.focus;
                    } else {
                        try self.restorePaneInTab(entry.item, ref.window, ref.index + 1);
                    }
                } else {
                    try self.restorePaneInTab(entry.item, self.restoreWindow(entry.window, entry.window_index), null);
                }
            },
        }
        self.closing_pane_count -= panes;
        self.pane_count += panes;
    }

    fn restoreWindow(self: *State, id: Id, index: usize) ?*Window {
        if (self.findWindow(id)) |ref| return ref.window;
        if (self.windows.items.len == 0) return null;
        return self.windows.items[@min(index, self.windows.items.len - 1)];
    }

    fn restorePaneInTab(self: *State, pane: *Node, window: ?*Window, index: ?usize) Error!void {
        const ids = self.id_generator.forRevision(2, self.revision);
        const tab = try self.newTabShell(ids[0], "", pane);
        errdefer self.destroyTabShell(tab);
        try self.restoreTab(tab, window, index, true, ids[1]);
    }

    fn restoreTab(self: *State, tab: *Tab, target: ?*Window, index: ?usize, select: bool, window_id: Id) Error!void {
        if (self.tab_count >= limits.max_tabs) return error.TooManyTabs;
        if (target) |window| {
            const at = @min(index orelse window.tabs.items.len, window.tabs.items.len);
            try window.tabs.insert(self.gpa, at, tab);
            if (select) window.active = tab.id;
        } else {
            try self.windows.ensureUnusedCapacity(self.gpa, 1);
            const window = try self.gpa.create(Window);
            errdefer self.gpa.destroy(window);
            window.* = .{ .id = window_id, .title = "", .tabs = .empty, .active = tab.id };
            try window.tabs.append(self.gpa, tab);
            self.windows.appendAssumeCapacity(window);
        }
        self.tab_count += 1;
    }

    pub fn nextCloseDeadline(self: *const State) ?u64 {
        var deadline: ?u64 = null;
        for (self.closing.slice()) |maybe| {
            const record = maybe orelse continue;
            deadline = @min(deadline orelse record.deadline_ms, record.deadline_ms);
        }
        return deadline;
    }

    /// Removes due records and hands off their terminal IDs. Expiry changes no
    /// live layout, so the revision is unchanged.
    pub fn expire(self: *State, now_ms: u64, batch: *closing.TerminationBatch) void {
        batch.len = 0;
        for (&self.closing.entries) |*maybe| {
            const record = maybe.* orelse continue;
            if (record.deadline_ms > now_ms) continue;
            maybe.* = null;
            self.closing_pane_count -= record.paneCount();
            record.collectTerminals(batch);
            self.destroyClosing(record);
        }
    }

    /// Ends model mutation and hands off every remaining terminal in layout
    /// order, followed by closing records. Transfers no OS resources. The
    /// daemon keeps pumping its process loop after this call.
    pub fn stop(self: *State, batch: *closing.TerminationBatch) void {
        batch.len = 0;
        self.stopped = true;
        for (self.windows.items) |window| {
            for (window.tabs.items) |tab| batch.appendTree(tab.root);
            self.destroyWindow(window);
        }
        self.windows.clearRetainingCapacity();
        self.tab_count = 0;
        self.pane_count = 0;
        for (self.released.items()) |id| batch.appendId(id);
        self.released.len = 0;
        for (&self.closing.entries) |*maybe| {
            const record = maybe.* orelse continue;
            maybe.* = null;
            record.collectTerminals(batch);
            self.destroyClosing(record);
        }
        self.closing_pane_count = 0;
        self.events.clearRetainingCapacity();
    }

    fn destroyClosing(self: *State, record: closing.Record) void {
        switch (record.content) {
            .window => |entry| self.destroyWindow(entry.item),
            .tab => |entry| self.destroyTab(entry.item),
            .pane => |entry| self.destroyPane(entry.item),
        }
    }

    // Construction and destruction.

    fn newPaneNode(self: *State, id: Id, spec: NewPane) Allocator.Error!*Node {
        const node = try self.gpa.create(Node);
        errdefer self.gpa.destroy(node);
        const cwd = try self.gpa.dupe(u8, spec.cwd);
        errdefer self.gpa.free(cwd);
        const content: Content = switch (spec.content) {
            .terminal => .terminal,
            .browser => |url| .{ .browser = .{ .url = try self.gpa.dupe(u8, url) } },
            .screen => |host| .{ .screen = .{ .host = try self.gpa.dupe(u8, host) } },
        };
        node.* = .{ .id = id, .parent = null, .body = .{ .pane = .{ .content = content, .title = "", .cwd = cwd } } };
        return node;
    }

    /// Does not take ownership of `root` on failure.
    fn newTabShell(self: *State, id: Id, title: []const u8, root: *Node) Allocator.Error!*Tab {
        const tab = try self.gpa.create(Tab);
        errdefer self.gpa.destroy(tab);
        tab.* = .{ .id = id, .title = try self.gpa.dupe(u8, title), .root = root, .focus = root.id };
        return tab;
    }

    fn emitTabClosed(self: *State, window: *Window, tab: *Tab) void {
        self.emitPanesClosed(tab, tab.root);
        self.emit(.{ .tab_closed = .{ .window = window.id, .tab = tab.id } });
    }

    fn emitPanesClosed(self: *State, tab: *Tab, node: *Node) void {
        switch (node.body) {
            .split => |s| {
                self.emitPanesClosed(tab, s.first);
                self.emitPanesClosed(tab, s.second);
            },
            .pane => self.emit(.{ .pane_closed = .{ .tab = tab.id, .pane = node.id } }),
        }
    }

    /// Frees a window and its owned layout.
    fn destroyWindow(self: *State, window: *Window) void {
        for (window.tabs.items) |tab| self.destroyTab(tab);
        window.tabs.deinit(self.gpa);
        self.gpa.free(window.title);
        self.gpa.destroy(window);
    }

    /// Frees a tab and its owned tree.
    fn destroyTab(self: *State, tab: *Tab) void {
        self.destroyTree(tab.root);
        self.destroyTabShell(tab);
    }

    fn destroyTabShell(self: *State, tab: *Tab) void {
        self.gpa.free(tab.title);
        self.gpa.destroy(tab);
    }

    /// Frees a subtree. Does not touch the counts.
    fn destroyTree(self: *State, node: *Node) void {
        switch (node.body) {
            .split => |s| {
                self.destroyTree(s.first);
                self.destroyTree(s.second);
                self.gpa.destroy(node);
            },
            .pane => self.destroyPane(node),
        }
    }

    fn destroyPane(self: *State, node: *Node) void {
        const pane = node.body.pane;
        switch (pane.content) {
            .terminal => {},
            .browser => |b| self.gpa.free(b.url),
            .screen => |screen| self.gpa.free(screen.host),
        }
        self.gpa.free(pane.title);
        self.gpa.free(pane.cwd);
        self.gpa.destroy(node);
    }
};

fn findInTree(node: *Node, id: Id) ?*Node {
    if (node.id == id) return node;
    return switch (node.body) {
        .split => |s| findInTree(s.first, id) orelse findInTree(s.second, id),
        .pane => null,
    };
}

pub fn countPanes(node: *const Node) usize {
    return switch (node.body) {
        .split => |s| countPanes(s.first) + countPanes(s.second),
        .pane => 1,
    };
}

/// Keep the old subtree together when it fits. Otherwise look in nearby
/// branches, starting at the old position and moving out toward the root.
fn nearestSplitAnchor(preferred: *Node, first: bool) ?*Node {
    const level = depth(preferred);
    if (level + subtreeDepth(preferred) < limits.max_split_depth) return preferred;
    if (edgeSplitAnchor(preferred, level, first)) |anchor| return anchor;

    var branch = preferred;
    var branch_level = level;
    while (branch.parent) |parent| {
        const split = parent.body.split;
        const is_first = split.first == branch;
        const sibling = if (is_first) split.second else split.first;
        if (edgeSplitAnchor(sibling, branch_level, is_first)) |anchor| return anchor;
        branch = parent;
        branch_level -= 1;
    }
    return null;
}

fn edgeSplitAnchor(node: *Node, level: usize, first: bool) ?*Node {
    if (level >= limits.max_split_depth) return null;
    return switch (node.body) {
        .pane => node,
        .split => |split| if (first)
            edgeSplitAnchor(split.first, level + 1, first) orelse edgeSplitAnchor(split.second, level + 1, first)
        else
            edgeSplitAnchor(split.second, level + 1, first) orelse edgeSplitAnchor(split.first, level + 1, first),
    };
}

fn subtreeDepth(node: *const Node) usize {
    return switch (node.body) {
        .pane => 0,
        .split => |split| 1 + @max(subtreeDepth(split.first), subtreeDepth(split.second)),
    };
}

/// Number of splits above `node`.
pub fn depth(node: *const Node) usize {
    var n: usize = 0;
    var at = node.parent;
    while (at) |p| : (at = p.parent) n += 1;
    return n;
}

pub fn firstPane(node: *Node) *Node {
    var at = node;
    while (at.body == .split) at = at.body.split.first;
    return at;
}

pub fn lastPane(node: *Node) *Node {
    var at = node;
    while (at.body == .split) at = at.body.split.second;
    return at;
}

fn childSlot(tab: *Tab, node: *Node) **Node {
    const p = node.parent orelse return &tab.root;
    const split = &p.body.split;
    return if (split.first == node) &split.first else &split.second;
}

fn hasAncestor(node: *const Node, ancestor: *const Node) bool {
    var at = node.parent;
    while (at) |p| : (at = p.parent) {
        if (p == ancestor) return true;
    }
    return false;
}

fn checkText(text: []const u8, max: usize, too_long: Error) Error!void {
    if (text.len > max) return too_long;
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidText;
}

fn checkTitle(text: []const u8) Error!void {
    try checkText(text, limits.max_title_bytes, error.TitleTooLong);
}

fn checkPath(text: []const u8) Error!void {
    try checkText(text, limits.max_path_bytes, error.PathTooLong);
    if (std.mem.indexOfScalar(u8, text, 0) != null) return error.InvalidText;
}

fn checkUrl(text: []const u8) Error!void {
    try checkText(text, limits.max_url_bytes, error.UrlTooLong);
    if (std.mem.indexOfScalar(u8, text, 0) != null) return error.InvalidText;
}

fn checkNewPane(spec: NewPane) Error!void {
    try checkPath(spec.cwd);
    switch (spec.content) {
        .terminal => {},
        .browser => |url| try checkUrl(url),
        .screen => |host| try checkUrl(host),
    }
}
