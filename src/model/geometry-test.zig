const std = @import("std");
const geometry = @import("geometry.zig");
const tree = @import("state.zig");
const limits = @import("limits.zig");
const Id = @import("id.zig").Id;
const testing = std.testing;

fn apply(state: *tree.State, action: tree.Action) !void {
    _ = try state.apply(action);
}

fn split(state: *tree.State, tab: *const tree.Tab, pane: Id, direction: tree.Direction) !Id {
    try apply(state, .{ .split_pane = .{ .pane = pane, .direction = direction } });
    return tab.focus;
}

test "directional focus follows shared edges on an uneven grid" {
    var prng = std.Random.DefaultPrng.init(1);
    var state = tree.State.init(testing.allocator, prng.random());
    defer state.deinit();
    try apply(&state, .{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const a = tab.focus;
    const c = try split(&state, tab, a, .right);
    const b = try split(&state, tab, a, .down);
    const d = try split(&state, tab, c, .down);
    const left = tab.root.body.split.first.id;
    const right = tab.root.body.split.second.id;
    try apply(&state, .{ .set_ratio = .{ .split = left, .ratio = 0.25 } });
    try apply(&state, .{ .set_ratio = .{ .split = right, .ratio = 0.625 } });

    // B shares equal edge lengths with C and D; D's center is nearer.
    try testing.expectEqual(@as(?Id, d), geometry.neighbor(tab, b, .right));
    // C shares more of its left edge with B than with A.
    try testing.expectEqual(@as(?Id, b), geometry.neighbor(tab, c, .left));
    try testing.expectEqual(@as(?Id, c), geometry.neighbor(tab, a, .right));
    try testing.expectEqual(@as(?Id, a), geometry.neighbor(tab, b, .up));
    try testing.expectEqual(@as(?Id, d), geometry.neighbor(tab, c, .down));
    try testing.expectEqual(@as(?Id, null), geometry.neighbor(tab, d, .right));
    try testing.expectEqual(@as(?Id, null), geometry.neighbor(tab, right, .left));

    // Corner contact excludes B when C and A share the same lower edge.
    try apply(&state, .{ .set_ratio = .{ .split = right, .ratio = 0.25 } });
    try testing.expectEqual(@as(?Id, a), geometry.neighbor(tab, c, .left));
    try testing.expectEqual(@as(?Id, b), geometry.neighbor(tab, d, .left));

    try apply(&state, .{ .set_zoom = .{ .tab = tab.id, .zoomed = true } });
    const before = state.revision;
    const edge = try state.apply(.{ .focus_direction = .{ .tab = tab.id, .direction = .right } });
    try testing.expectEqual(@as(usize, 0), edge.len);
    try testing.expectEqual(before + 1, state.revision);
    try testing.expect(tab.zoomed);
    const moved = try state.apply(.{ .focus_direction = .{ .tab = tab.id, .direction = .left } });
    try testing.expectEqual(@as(usize, 2), moved.len);
    try testing.expectEqual(tab.id, moved[0].layout_changed.tab);
    try testing.expectEqual(b, moved[1].focus_changed.pane);
    try testing.expectEqual(b, tab.focus);
    try testing.expect(!tab.zoomed);
}

test "geometry tiles odd, zero and maximum viewports and honors zoom" {
    var prng = std.Random.DefaultPrng.init(2);
    var state = tree.State.init(testing.allocator, prng.random());
    defer state.deinit();
    try apply(&state, .{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const a = tab.focus;
    const b = try split(&state, tab, a, .right);
    const c = try split(&state, tab, b, .down);

    // Both right hand panes share half of A's edge. Tree order breaks the tie.
    try testing.expectEqual(@as(?Id, b), geometry.neighbor(tab, a, .right));

    const sentinel: geometry.PaneRect = .{ .pane = Id.none, .rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 } };
    var panes: [3]geometry.PaneRect = @splat(sentinel);
    try testing.expectError(error.BufferTooSmall, geometry.layout(tab, .{ .width = 9, .height = 7 }, panes[0..2]));
    for (panes) |pane| try testing.expectEqual(sentinel, pane);
    const expected = [_]geometry.PaneRect{
        .{ .pane = a, .rect = .{ .x = 0, .y = 0, .width = 4, .height = 7 } },
        .{ .pane = b, .rect = .{ .x = 4, .y = 0, .width = 5, .height = 3 } },
        .{ .pane = c, .rect = .{ .x = 4, .y = 3, .width = 5, .height = 4 } },
    };
    try testing.expectEqualSlices(geometry.PaneRect, &expected, try geometry.layout(tab, .{ .width = 9, .height = 7 }, &panes));

    for (try geometry.layout(tab, .{ .width = 0, .height = 0 }, &panes)) |pane| {
        try testing.expectEqual(sentinel.rect, pane.rect);
    }
    const max = std.math.maxInt(u32);
    _ = try geometry.layout(tab, .{ .width = max, .height = max }, &panes);
    try testing.expectEqual(max, panes[2].rect.x + panes[2].rect.width);
    try testing.expectEqual(max, panes[2].rect.y + panes[2].rect.height);

    try apply(&state, .{ .set_zoom = .{ .tab = tab.id, .zoomed = true } });
    const zoomed = try geometry.layout(tab, .{ .width = 9, .height = 7 }, panes[0..1]);
    try testing.expectEqual(@as(usize, 1), zoomed.len);
    try testing.expectEqual(geometry.PaneRect{ .pane = c, .rect = .{ .x = 0, .y = 0, .width = 9, .height = 7 } }, zoomed[0]);
    try apply(&state, .{ .close_pane = .{ .pane = c, .now_ms = 0 } });
    const expanded = try geometry.layout(tab, .{ .width = 9, .height = 7 }, &panes);
    try testing.expectEqual(@as(usize, 2), expanded.len);
    try testing.expectEqual(geometry.PaneRect{ .pane = b, .rect = .{ .x = 4, .y = 0, .width = 5, .height = 7 } }, expanded[1]);
}

test "equalize balances tracks and preserves topology" {
    var prng = std.Random.DefaultPrng.init(3);
    var state = tree.State.init(testing.allocator, prng.random());
    defer state.deinit();
    try apply(&state, .{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const a = tab.focus;
    const b = try split(&state, tab, a, .right);
    _ = try split(&state, tab, b, .right);
    const root = tab.root;
    const inner = root.body.split.second;
    try apply(&state, .{ .set_ratio = .{ .split = inner.id, .ratio = 0.9 } });
    const events = try state.apply(.{ .equalize = .{ .tab = tab.id } });
    try testing.expectEqual(@as(usize, 2), events.len);
    try testing.expectEqual(inner.id, events[0].ratio_changed.split);
    try testing.expectEqual(root.id, events[1].ratio_changed.split);
    try testing.expectEqual(root, tab.root);
    try testing.expectEqual(inner, tab.root.body.split.second);
    try testing.expectEqual(@as(f32, 1.0 / 3.0), root.body.split.ratio);
    try testing.expectEqual(@as(f32, 0.5), inner.body.split.ratio);
    try testing.expectEqual(@as(usize, 0), (try state.apply(.{ .equalize = .{ .tab = tab.id } })).len);
}

test "move and swap preserve pane identity, focus and counts" {
    var prng = std.Random.DefaultPrng.init(4);
    var state = tree.State.init(testing.allocator, prng.random());
    defer state.deinit();
    try apply(&state, .{ .create_window = .{ .pane = .{ .content = .{ .browser = "about:blank" } } } });
    const source = state.windows.items[0];
    const browser = source.tabs.items[0].focus;
    const source_id = source.id;
    const source_tab_id = source.tabs.items[0].id;
    const browser_node = state.findPane(browser).?.node;
    try apply(&state, .{ .create_window = .{} });
    const target = state.windows.items[1].tabs.items[0];
    const a = target.focus;
    const b = try split(&state, target, a, .right);
    try testing.expectError(error.DifferentTabs, state.apply(.{ .swap_panes = .{ .first = browser, .second = a } }));

    const events = try state.apply(.{ .move_pane = .{ .pane = browser, .target = b, .direction = .down } });
    try testing.expectEqual(@as(usize, 5), events.len);
    try testing.expectEqual(source_tab_id, events[0].pane_moved.from);
    try testing.expectEqual(target.id, events[0].pane_moved.to);
    try testing.expectEqual(browser, events[0].pane_moved.pane);
    try testing.expectEqual(source_tab_id, events[3].tab_closed.tab);
    try testing.expectEqual(source_id, events[4].window_closed.window);
    try testing.expectEqual(@as(usize, 1), state.windows.items.len);
    try testing.expectEqual(@as(usize, 1), state.tab_count);
    try testing.expectEqual(@as(usize, 3), state.pane_count);
    try testing.expectEqual(browser_node, state.findPane(browser).?.node);
    try testing.expectEqualStrings("about:blank", browser_node.body.pane.content.browser.url);

    // Swap between parents, then swap siblings. Focus stays on the browser ID.
    const old_parent = browser_node.parent;
    try apply(&state, .{ .swap_panes = .{ .first = a, .second = browser } });
    try testing.expectEqual(browser_node, target.root.body.split.first);
    try testing.expectEqual(old_parent, state.findPane(a).?.node.parent);
    try apply(&state, .{ .swap_panes = .{ .first = a, .second = b } });
    try testing.expectEqual(@as(?Id, b), geometry.neighbor(target, a, .down));
    try testing.expectEqual(browser, target.focus);
    try testing.expectEqual(@as(usize, 0), (try state.apply(.{ .move_pane = .{ .pane = a, .target = b, .direction = .up } })).len);
    try apply(&state, .{ .move_pane = .{ .pane = b, .target = browser, .direction = .left } });
    try testing.expectEqual(@as(?Id, browser), geometry.neighbor(target, b, .right));
    try testing.expectEqual(b, target.focus);
}

test "extreme ratios retain neighbors at maximum depth and moves validate after promotion" {
    var prng = std.Random.DefaultPrng.init(5);
    var state = tree.State.init(testing.allocator, prng.random());
    defer state.deinit();
    try apply(&state, .{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const first = tab.focus;
    var last = first;
    var previous = first;
    for (0..limits.max_split_depth) |_| {
        previous = last;
        last = try split(&state, tab, last, .right);
        const parent = state.findPane(last).?.node.parent.?;
        try apply(&state, .{ .set_ratio = .{ .split = parent.id, .ratio = limits.max_ratio } });
    }
    try testing.expectEqual(@as(?Id, previous), geometry.neighbor(tab, last, .left));
    try testing.expectEqual(@as(?Id, last), geometry.neighbor(tab, previous, .right));
    try testing.expectEqual(@as(?Id, null), geometry.neighbor(tab, last, .right));
    var panes: [limits.max_split_depth + 1]geometry.PaneRect = undefined;
    _ = try geometry.layout(tab, .{ .width = 1, .height = 1 }, &panes);
    try testing.expectEqual(@as(u32, 1), panes[panes.len - 1].rect.x + panes[panes.len - 1].rect.width);

    try apply(&state, .{ .create_window = .{} });
    const external = state.windows.items[1].tabs.items[0].focus;
    const before = state.revision;
    try testing.expectError(error.SplitTooDeep, state.apply(.{ .move_pane = .{ .pane = external, .target = last, .direction = .down } }));
    try testing.expectEqual(before, state.revision);
    try apply(&state, .{ .move_pane = .{ .pane = first, .target = last, .direction = .down } });
    try testing.expectEqual(limits.max_split_depth, tree.depth(state.findPane(last).?.node));
    try testing.expectEqual(@as(?Id, first), geometry.neighbor(tab, last, .down));
    try apply(&state, .{ .equalize = .{ .tab = tab.id } });
    try testing.expectEqual(limits.min_ratio, tab.root.body.split.ratio);
}
