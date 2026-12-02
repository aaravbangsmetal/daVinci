const std = @import("std");
const tree = @import("state.zig");
const limits = @import("limits.zig");
const Id = @import("id.zig").Id;

const testing = std.testing;
const Tag = std.meta.Tag(tree.Action);

const Inspector = struct {
    seen: std.AutoHashMapUnmanaged(Id, void) = .empty,
    hash: std.hash.Wyhash = undefined,
    panes: [limits.max_panes]Id = undefined,
    splits: [limits.max_panes - 1]Id = undefined,
    browsers: [limits.max_panes]Id = undefined,
    pane_count: usize = 0,
    split_count: usize = 0,
    browser_count: usize = 0,
    owned_bytes: usize = 0,

    fn deinit(self: *Inspector) void {
        self.seen.deinit(testing.allocator);
    }

    /// Validates the shape and fingerprints the logical state in tree order.
    fn inspect(self: *Inspector, state: *const tree.State) !u64 {
        self.seen.clearRetainingCapacity();
        self.hash = std.hash.Wyhash.init(0);
        self.pane_count = 0;
        self.split_count = 0;
        self.browser_count = 0;
        self.owned_bytes = state.windows.capacity * @sizeOf(*tree.Window) +
            state.events.capacity * @sizeOf(tree.Event);

        // Closing records are inline, so only their detached layout is owned.
        // Fixed order and at most one per kind keep the bound predictable.
        var closing_count: usize = 0;
        for (state.closing.slice()) |maybe| {
            const record = maybe orelse continue;
            closing_count += 1;
            self.add(record.deadline_ms);
            self.add(record.serial);
            self.add(std.meta.activeTag(record.content));
            switch (record.content) {
                .window => |entry| {
                    self.add(entry.index);
                    _ = try self.visitWindow(entry.item);
                },
                .tab => |entry| {
                    self.add(entry.window);
                    self.add(entry.window_index);
                    self.add(entry.index);
                    self.add(entry.selected);
                    try self.visitTab(entry.item);
                },
                .pane => |entry| {
                    self.add(entry.tab);
                    self.add(entry.window);
                    self.add(entry.window_index);
                    self.add(entry.sibling);
                    self.add(entry.neighbor);
                    self.add(entry.direction);
                    self.add(@as(u32, @bitCast(entry.ratio)));
                    self.add(entry.focus);
                    self.add(entry.zoomed);
                    _ = try self.visit(entry.item, null, 0, Id.none);
                },
            }
        }
        try testing.expect(closing_count <= tree.closing.kind_count);
        try testing.expectEqual(state.closing_pane_count, self.pane_count);
        try testing.expect(self.pane_count + state.pane_count <= limits.max_panes);
        self.pane_count = 0;
        self.split_count = 0;
        self.browser_count = 0;

        try testing.expect(state.windows.items.len <= limits.max_windows);
        self.add(state.windows.items.len);
        var tab_count: usize = 0;
        for (state.windows.items) |window| tab_count += try self.visitWindow(window);
        try testing.expect(tab_count <= limits.max_tabs);
        try testing.expectEqual(tab_count, state.tab_count);
        try testing.expectEqual(self.pane_count, state.pane_count);
        try testing.expectEqual(self.pane_count, self.split_count + tab_count);
        return self.hash.final();
    }

    fn visitWindow(self: *Inspector, window: *const tree.Window) !usize {
        self.owned_bytes += @sizeOf(tree.Window) + window.tabs.capacity * @sizeOf(*tree.Tab);
        try self.visitId(window.id);
        try self.addText(window.title, limits.max_title_bytes);
        try testing.expect(window.tabs.items.len > 0);
        self.add(window.tabs.items.len);
        self.add(window.active);
        var active_found = false;
        for (window.tabs.items) |tab| {
            active_found = active_found or tab.id == window.active;
            try self.visitTab(tab);
        }
        try testing.expect(active_found);
        return window.tabs.items.len;
    }

    fn visitTab(self: *Inspector, tab: *const tree.Tab) !void {
        self.owned_bytes += @sizeOf(tree.Tab);
        try self.visitId(tab.id);
        try self.addText(tab.title, limits.max_title_bytes);
        self.add(tab.focus);
        self.add(tab.zoomed);
        try testing.expect(!tab.zoomed or tab.root.body == .split);
        try testing.expect(try self.visit(tab.root, null, 0, tab.focus));
    }

    /// Returns whether the focused ID names a pane in this subtree.
    fn visit(self: *Inspector, node: *const tree.Node, parent: ?*const tree.Node, depth: usize, focus: Id) !bool {
        try testing.expectEqual(parent, node.parent);
        try testing.expect(depth <= limits.max_split_depth);
        // A shared node, back edge, or reused ID fails before further recursion.
        try self.visitId(node.id);
        self.owned_bytes += @sizeOf(tree.Node);
        self.add(std.meta.activeTag(node.body));
        switch (node.body) {
            .split => |split| {
                try testing.expect(split.ratio >= limits.min_ratio and split.ratio <= limits.max_ratio);
                try testing.expect(self.split_count < self.splits.len);
                self.splits[self.split_count] = node.id;
                self.split_count += 1;
                self.add(split.axis);
                self.add(@as(u32, @bitCast(split.ratio)));
                const first = try self.visit(split.first, node, depth + 1, focus);
                const second = try self.visit(split.second, node, depth + 1, focus);
                return first or second;
            },
            .pane => |pane| {
                try testing.expect(self.pane_count < self.panes.len);
                self.panes[self.pane_count] = node.id;
                self.pane_count += 1;
                try self.addText(pane.title, limits.max_title_bytes);
                try self.addText(pane.cwd, limits.max_path_bytes);
                self.add(std.meta.activeTag(pane.content));
                if (pane.content == .browser) {
                    self.browsers[self.browser_count] = node.id;
                    self.browser_count += 1;
                    try self.addText(pane.content.browser.url, limits.max_url_bytes);
                }
                return node.id == focus;
            },
        }
    }

    fn visitId(self: *Inspector, id: Id) !void {
        try testing.expect(id != Id.none);
        const result = try self.seen.getOrPut(testing.allocator, id);
        try testing.expect(!result.found_existing);
        self.add(id);
    }

    fn add(self: *Inspector, value: anytype) void {
        std.hash.autoHash(&self.hash, value);
    }

    fn addText(self: *Inspector, value: []const u8, max: usize) !void {
        try testing.expect(value.len <= max);
        self.owned_bytes += value.len;
        self.add(value.len);
        self.hash.update(value);
    }
};

fn choose(random: std.Random, comptime T: type, items: []const T) ?T {
    if (items.len == 0) return null;
    return items[random.uintLessThan(usize, items.len)];
}

fn nextAction(random: std.Random, state: *const tree.State, inspector: *const Inspector, now_ms: u64) tree.Action {
    const destination = choose(random, *tree.Window, state.windows.items);
    const source = choose(random, *tree.Window, state.windows.items);
    const tab = if (source) |window| choose(random, *tree.Tab, window.tabs.items) else null;
    const window_id = if (destination) |window| window.id else Id.none;
    const tab_id = if (tab) |item| item.id else Id.none;
    const pane_id = choose(random, Id, inspector.panes[0..inspector.pane_count]) orelse Id.none;
    const target_id = choose(random, Id, inspector.panes[0..inspector.pane_count]) orelse Id.none;
    const split_id = choose(random, Id, inspector.splits[0..inspector.split_count]) orelse Id.none;
    const browser_id = choose(random, Id, inspector.browsers[0..inspector.browser_count]) orelse pane_id;
    const invalid = random.int(u4) == 0;
    const text = choose(random, []const u8, &.{ "", "workspace", "terminal", "デバッグ" }).?;
    const pane: tree.NewPane = .{
        .content = if (random.boolean()) .terminal else .{ .browser = "about:blank" },
        .cwd = if (random.boolean()) "" else "/tmp",
    };
    const tab_count = if (destination) |window| window.tabs.items.len else 0;
    const move_slots = if (source == destination and tab_count > 0) tab_count else tab_count + 1;
    const tag: Tag = if (tab == null and !invalid and random.boolean()) .create_window else random.enumValue(Tag);

    return switch (tag) {
        .create_window => .{ .create_window = .{ .title = if (invalid) "\xff" else text, .pane = pane } },
        .close_window => .{ .close_window = .{ .window = if (invalid) Id.none else window_id, .now_ms = now_ms } },
        .new_tab => .{ .new_tab = .{ .window = window_id, .index = if (invalid) tab_count + 1 else random.uintLessThan(usize, tab_count + 1), .title = text, .pane = pane } },
        .close_tab => .{ .close_tab = .{ .tab = if (invalid) Id.none else tab_id, .now_ms = now_ms } },
        .move_tab => .{ .move_tab = .{ .tab = tab_id, .window = window_id, .index = if (invalid) move_slots else random.uintLessThan(usize, move_slots) } },
        .select_tab => .{ .select_tab = .{ .tab = if (invalid) Id.none else tab_id } },
        .split_pane => .{ .split_pane = .{ .pane = if (invalid) Id.none else pane_id, .direction = random.enumValue(tree.Direction), .new_pane = pane } },
        .close_pane => .{ .close_pane = .{ .pane = if (invalid) Id.none else pane_id, .now_ms = now_ms } },
        .undo_close => .{ .undo_close = .{ .now_ms = now_ms, .closed_id = if (invalid) Id.none else null } },
        .set_ratio => .{ .set_ratio = .{ .split = split_id, .ratio = if (invalid) std.math.inf(f32) else random.float(f32) * 2 - 0.5 } },
        .focus_pane => .{ .focus_pane = .{ .pane = if (invalid) Id.none else pane_id } },
        .focus_direction => .{ .focus_direction = .{ .tab = tab_id, .direction = random.enumValue(tree.Direction) } },
        .equalize => .{ .equalize = .{ .tab = tab_id } },
        .set_zoom => .{ .set_zoom = .{ .tab = tab_id, .zoomed = random.boolean() } },
        .move_pane => .{ .move_pane = .{ .pane = pane_id, .target = target_id, .direction = random.enumValue(tree.Direction) } },
        .swap_panes => .{ .swap_panes = .{ .first = pane_id, .second = target_id } },
        .rename_window => .{ .rename_window = .{ .window = window_id, .title = if (invalid) "\xff" else text } },
        .rename_tab => .{ .rename_tab = .{ .tab = tab_id, .title = if (invalid) "\xff" else text } },
        .set_pane_title => .{ .set_pane_title = .{ .pane = pane_id, .title = if (invalid) "\xff" else text } },
        .set_pane_cwd => .{ .set_pane_cwd = .{ .pane = pane_id, .cwd = if (invalid) "\x00" else pane.cwd } },
        .set_pane_url => .{ .set_pane_url = .{ .pane = browser_id, .url = if (invalid) "\x00" else "https://example.test/" } },
    };
}

pub fn runSequences(seed_count: usize, actions_per_seed: usize) !void {
    for (0..seed_count) |seed| {
        errdefer std.debug.print("layout property seed {d}\n", .{seed});
        try runSeed(seed, actions_per_seed);
    }
}

fn runSeed(seed: u64, actions: usize) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var allocation_counter = testing.FailingAllocator.init(testing.allocator, .{});
    var state = tree.State.init(allocation_counter.allocator(), random);
    defer state.deinit();
    var inspector: Inspector = .{};
    defer inspector.deinit();

    var fingerprint = try inspector.inspect(&state);
    var applied: std.EnumSet(Tag) = .empty;
    var rejected: usize = 0;
    for (0..actions) |index| {
        const now_ms = index * 500;
        if (state.nextCloseDeadline()) |deadline| {
            if (deadline <= now_ms) {
                var expiry: tree.closing.TerminationBatch = .{};
                state.expire(now_ms, &expiry);
                fingerprint = try inspector.inspect(&state);
            }
        }
        const action = nextAction(random, &state, &inspector, now_ms);
        errdefer std.debug.print("layout property action {d} ({t})\n", .{ index, std.meta.activeTag(action) });
        const revision = state.revision;
        if (state.apply(action)) |_| {
            applied.insert(std.meta.activeTag(action));
            try testing.expectEqual(revision + 1, state.revision);
            fingerprint = try inspector.inspect(&state);
        } else |err| {
            switch (err) {
                error.OutOfMemory, error.RevisionExhausted => return err,
                else => rejected += 1,
            }
            try testing.expectEqual(revision, state.revision);
            try testing.expectEqual(fingerprint, try inspector.inspect(&state));
        }
        try testing.expectEqual(inspector.owned_bytes, allocation_counter.allocated_bytes - allocation_counter.freed_bytes);
    }
    try testing.expectEqual(std.EnumSet(Tag).len, applied.count());
    try testing.expect(rejected > 0);
}

test "seeded layout actions preserve ownership, bounds, focus, and revision" {
    try runSequences(2, 2_500);
}

test "allocation failures leave tree and revision unchanged" {
    try testing.checkAllAllocationFailures(testing.allocator, allocationWorkflow, .{});
}

fn allocationWorkflow(allocator: std.mem.Allocator) !void {
    var prng = std.Random.DefaultPrng.init(10);
    var state = tree.State.init(allocator, prng.random());
    defer state.deinit();
    var inspector: Inspector = .{};
    defer inspector.deinit();
    const pane: tree.NewPane = .{ .content = .{ .browser = "about:blank" }, .cwd = "/tmp" };

    try applyChecked(&state, &inspector, .{ .create_window = .{ .title = "source", .tab_title = "first", .pane = pane } });
    const source = state.windows.items[0];
    const tab = source.tabs.items[0];
    const browser = tab.focus;
    try applyChecked(&state, &inspector, .{ .create_window = .{ .title = "destination" } });
    const destination = state.windows.items[1];
    try applyChecked(&state, &inspector, .{ .new_tab = .{ .window = source.id, .title = "extra", .pane = pane } });
    // Make the move exercise destination-list allocation.
    for (destination.tabs.items.len..destination.tabs.capacity) |_| {
        try applyChecked(&state, &inspector, .{ .new_tab = .{ .window = destination.id } });
    }
    try applyChecked(&state, &inspector, .{ .move_tab = .{ .tab = tab.id, .window = destination.id, .index = 0 } });
    for (0..8) |_| {
        try applyChecked(&state, &inspector, .{ .split_pane = .{ .pane = browser, .direction = .left, .new_pane = pane } });
    }
    try applyChecked(&state, &inspector, .{ .rename_window = .{ .window = destination.id, .title = "renamed window" } });
    try applyChecked(&state, &inspector, .{ .rename_tab = .{ .tab = tab.id, .title = "renamed tab" } });
    try applyChecked(&state, &inspector, .{ .set_pane_title = .{ .pane = browser, .title = "browser" } });
    try applyChecked(&state, &inspector, .{ .set_pane_cwd = .{ .pane = browser, .cwd = "/opt" } });
    try applyChecked(&state, &inspector, .{ .set_pane_url = .{ .pane = browser, .url = "https://example.test/" } });
    try applyChecked(&state, &inspector, .{ .equalize = .{ .tab = tab.id } });
    try applyChecked(&state, &inspector, .{ .set_zoom = .{ .tab = tab.id, .zoomed = true } });
    try applyChecked(&state, &inspector, .{ .focus_direction = .{ .tab = tab.id, .direction = .left } });
    try applyChecked(&state, &inspector, .{ .close_pane = .{ .pane = tab.focus, .now_ms = 0 } });
    try applyChecked(&state, &inspector, .{ .undo_close = .{ .now_ms = 0 } });
    try applyChecked(&state, &inspector, .{ .close_pane = .{ .pane = tab.focus, .now_ms = 0 } });
    const other = source.tabs.items[0].focus;
    try applyChecked(&state, &inspector, .{ .move_pane = .{ .pane = browser, .target = other, .direction = .down } });
    try applyChecked(&state, &inspector, .{ .swap_panes = .{ .first = other, .second = browser } });
    try applyChecked(&state, &inspector, .{ .close_window = .{ .window = destination.id, .now_ms = 0 } });
    try applyChecked(&state, &inspector, .{ .close_window = .{ .window = source.id, .now_ms = 0 } });
}

fn applyChecked(state: *tree.State, inspector: *Inspector, action: tree.Action) !void {
    const prior = try inspector.inspect(state);
    const revision = state.revision;
    _ = state.apply(action) catch |err| {
        try testing.expectEqual(error.OutOfMemory, err);
        try testing.expectEqual(revision, state.revision);
        try testing.expectEqual(prior, try inspector.inspect(state));
        return err;
    };
    try testing.expectEqual(revision + 1, state.revision);
    _ = try inspector.inspect(state);
}
