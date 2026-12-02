const std = @import("std");
const tree = @import("state.zig");
const limits = @import("limits.zig");
const Id = @import("id.zig").Id;

const testing = std.testing;

test "split order, ratio, focus, and sibling promotion" {
    var random = std.Random.DefaultPrng.init(1);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    const opened = try state.apply(.{ .create_window = .{} });
    try testing.expectEqual(@as(usize, 3), opened.len);
    const window = state.windows.items[0];
    const tab = window.tabs.items[0];
    const original = tab.root;

    const split_events = try state.apply(.{ .split_pane = .{
        .pane = original.id,
        .direction = .up,
        .new_pane = .{ .content = .{ .browser = "about:blank" } },
    } });
    const browser = tab.root.body.split.first;
    const root_id = tab.root.id;
    try testing.expectEqual(browser.id, split_events[0].pane_created.pane);
    try testing.expectEqual(tree.PaneKind.browser, split_events[0].pane_created.kind);
    try testing.expectEqual(tree.Axis.vertical, tab.root.body.split.axis);
    try testing.expectEqual(original, tab.root.body.split.second);
    try testing.expectEqual(browser.id, tab.focus);
    try testing.expectEqualStrings("about:blank", browser.body.pane.content.browser.url);

    _ = try state.apply(.{ .set_ratio = .{ .split = root_id, .ratio = -1 } });
    try testing.expectEqual(limits.min_ratio, tab.root.body.split.ratio);
    _ = try state.apply(.{ .set_ratio = .{ .split = root_id, .ratio = 3 } });
    try testing.expectEqual(limits.max_ratio, tab.root.body.split.ratio);
    try testing.expectError(error.InvalidRatio, state.apply(.{ .set_ratio = .{ .split = root_id, .ratio = std.math.nan(f32) } }));
    try testing.expectEqual(limits.max_ratio, tab.root.body.split.ratio);
    try testing.expectError(error.NotBrowser, state.apply(.{ .set_pane_url = .{ .pane = original.id, .url = "about:blank" } }));

    const browser_id = browser.id;
    const closed = try state.apply(.{ .close_pane = .{ .pane = browser_id } });
    try testing.expectEqual(browser_id, closed[0].pane_closed.pane);
    try testing.expectEqual(original.id, closed[2].focus_changed.pane);
    try testing.expectEqual(original, tab.root);
    try testing.expectEqual(null, original.parent);
    try testing.expectEqual(null, state.findNode(root_id));
    try testing.expectEqual(original.id, tab.focus);

    _ = try state.apply(.{ .split_pane = .{ .pane = original.id, .direction = .right } });
    try testing.expect(tab.root.id != root_id);
    try testing.expect(tab.root.body.split.second.id != browser_id);
    try testing.expectEqual(tree.Axis.horizontal, tab.root.body.split.axis);
    try testing.expectEqual(original, tab.root.body.split.first);
}

test "last tab move closes its window and preserves tab identity and focus" {
    var random = std.Random.DefaultPrng.init(2);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    const first = try state.apply(.{ .create_window = .{ .tab_title = "moving" } });
    const source_id = first[0].window_created.window;
    const tab_id = first[1].tab_created.tab;
    const pane_id = first[2].pane_created.pane;
    const second = try state.apply(.{ .create_window = .{} });
    const destination_id = second[0].window_created.window;
    const existing_tab_id = second[1].tab_created.tab;
    const destination = state.findWindow(destination_id).?.window;

    try testing.expectError(error.InvalidIndex, state.apply(.{ .move_tab = .{ .tab = tab_id, .window = destination_id, .index = 2 } }));
    try testing.expectEqual(@as(u64, 2), state.revision);
    try testing.expectEqual(source_id, state.findTab(tab_id).?.window.id);

    const moved = try state.apply(.{ .move_tab = .{ .tab = tab_id, .window = destination_id, .index = 0 } });
    try testing.expectEqual(tab_id, moved[0].tab_moved.tab);
    try testing.expectEqual(source_id, moved[2].window_closed.window);
    try testing.expectEqual(null, state.findWindow(source_id));
    try testing.expectEqual(tab_id, destination.active);
    try testing.expectEqual(pane_id, destination.tabs.items[0].focus);
    try testing.expectEqualStrings("moving", destination.tabs.items[0].title);

    _ = try state.apply(.{ .move_tab = .{ .tab = tab_id, .window = destination_id, .index = 1 } });
    try testing.expectEqual(existing_tab_id, destination.tabs.items[0].id);
    try testing.expectEqual(tab_id, destination.tabs.items[1].id);
    _ = try state.apply(.{ .close_pane = .{ .pane = pane_id } });
    try testing.expectEqual(existing_tab_id, destination.active);

    const closed = try state.apply(.{ .close_tab = .{ .tab = existing_tab_id } });
    try testing.expect(closed[0] == .pane_closed);
    try testing.expectEqual(existing_tab_id, closed[1].tab_closed.tab);
    try testing.expectEqual(destination_id, closed[2].window_closed.window);
    try testing.expectEqual(@as(usize, 0), state.windows.items.len);
    try testing.expectEqual(@as(usize, 0), state.tab_count);
    try testing.expectEqual(@as(usize, 0), state.pane_count);
}

test "text byte limits and invalid input are transactional" {
    var random = std.Random.DefaultPrng.init(3);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    const opened = try state.apply(.{ .create_window = .{ .pane = .{ .content = .{ .browser = "" } } } });
    const window_id = opened[0].window_created.window;
    const tab_id = opened[1].tab_created.tab;
    const pane_id = opened[2].pane_created.pane;
    const title: [limits.max_title_bytes + 1]u8 = @splat('t');
    const path: [limits.max_path_bytes + 1]u8 = @splat('p');
    const url: [limits.max_url_bytes + 1]u8 = @splat('u');
    _ = try state.apply(.{ .rename_window = .{ .window = window_id, .title = title[0..limits.max_title_bytes] } });
    _ = try state.apply(.{ .rename_tab = .{ .tab = tab_id, .title = title[0..limits.max_title_bytes] } });
    _ = try state.apply(.{ .set_pane_title = .{ .pane = pane_id, .title = title[0..limits.max_title_bytes] } });
    _ = try state.apply(.{ .set_pane_cwd = .{ .pane = pane_id, .cwd = path[0..limits.max_path_bytes] } });
    _ = try state.apply(.{ .set_pane_url = .{ .pane = pane_id, .url = url[0..limits.max_url_bytes] } });
    const revision = state.revision;
    try testing.expectError(error.TitleTooLong, state.apply(.{ .rename_window = .{ .window = window_id, .title = &title } }));
    try testing.expectError(error.TitleTooLong, state.apply(.{ .rename_tab = .{ .tab = tab_id, .title = &title } }));
    try testing.expectError(error.TitleTooLong, state.apply(.{ .set_pane_title = .{ .pane = pane_id, .title = &title } }));
    try testing.expectError(error.PathTooLong, state.apply(.{ .set_pane_cwd = .{ .pane = pane_id, .cwd = &path } }));
    try testing.expectError(error.UrlTooLong, state.apply(.{ .set_pane_url = .{ .pane = pane_id, .url = &url } }));
    try testing.expectError(error.InvalidText, state.apply(.{ .set_pane_cwd = .{ .pane = pane_id, .cwd = "a\x00b" } }));
    try testing.expectError(error.InvalidText, state.apply(.{ .set_pane_title = .{ .pane = pane_id, .title = "\xff" } }));
    try testing.expectEqual(revision, state.revision);
    const pane = state.findPane(pane_id).?.node.body.pane;
    try testing.expectEqualStrings(path[0..limits.max_path_bytes], pane.cwd);
    try testing.expectEqualStrings(title[0..limits.max_title_bytes], pane.title);
    try testing.expectEqualStrings(url[0..limits.max_url_bytes], pane.content.browser.url);
}

test "window, pane and split depth ceilings" {
    var random = std.Random.DefaultPrng.init(4);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    for (0..limits.max_windows) |_| _ = try state.apply(.{ .create_window = .{} });
    try testing.expectError(error.TooManyWindows, state.apply(.{ .create_window = .{} }));
    const window = state.windows.items[0];
    const tab = window.tabs.items[0];
    for (0..limits.max_split_depth) |_| {
        _ = try state.apply(.{ .split_pane = .{ .pane = tab.focus, .direction = .right } });
    }
    try testing.expectEqual(limits.max_split_depth, tree.depth(state.findPane(tab.focus).?.node));
    try testing.expectError(error.SplitTooDeep, state.apply(.{ .split_pane = .{ .pane = tab.focus, .direction = .right } }));

    for (state.pane_count..limits.max_panes) |_| {
        _ = try state.apply(.{ .new_tab = .{ .window = window.id } });
    }
    const revision = state.revision;
    try testing.expectError(error.TooManyPanes, state.apply(.{ .new_tab = .{ .window = window.id } }));
    try testing.expectError(error.TooManyPanes, state.apply(.{ .split_pane = .{ .pane = tab.focus, .direction = .left } }));
    try testing.expectEqual(revision, state.revision);
    _ = try state.apply(.{ .close_window = .{ .window = window.id } });
    try testing.expectEqual(limits.max_windows - 1, state.pane_count);
}

test "successful no-op and revision exhaustion" {
    var random = std.Random.DefaultPrng.init(5);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    const created = try state.apply(.{ .create_window = .{} });
    const pane = created[2].pane_created.pane;
    try testing.expectEqual(@as(usize, 0), (try state.apply(.{ .focus_pane = .{ .pane = pane } })).len);
    try testing.expectEqual(@as(u64, 2), state.revision);
    state.revision = std.math.maxInt(u64);
    try testing.expectError(error.RevisionExhausted, state.apply(.{ .close_pane = .{ .pane = pane } }));
    try testing.expectEqual(std.math.maxInt(u64), state.revision);
    try testing.expect(state.findPane(pane) != null);
}
