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
    const closed = try state.apply(.{ .close_pane = .{ .pane = browser_id, .now_ms = 0 } });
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
    _ = try state.apply(.{ .close_pane = .{ .pane = pane_id, .now_ms = 0 } });
    try testing.expectEqual(existing_tab_id, destination.active);

    const closed = try state.apply(.{ .close_tab = .{ .tab = existing_tab_id, .now_ms = 0 } });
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
    _ = try state.apply(.{ .close_window = .{ .window = window.id, .now_ms = 0 } });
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
    try testing.expectError(error.RevisionExhausted, state.apply(.{ .close_pane = .{ .pane = pane, .now_ms = 0 } }));
    try testing.expectEqual(std.math.maxInt(u64), state.revision);
    try testing.expect(state.findPane(pane) != null);
}

test "close retains a pane and undo restores its content, id and geometry" {
    var random = std.Random.DefaultPrng.init(6);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    const opened = try state.apply(.{ .create_window = .{
        .title = "window",
        .tab_title = "tab",
        .pane = .{ .cwd = "/tmp" },
    } });
    try testing.expectEqual(@as(usize, 3), opened.len);
    const tab = state.windows.items[0].tabs.items[0];
    const left = tab.root;
    _ = try state.apply(.{ .set_pane_title = .{ .pane = left.id, .title = "left" } });
    const split_events = try state.apply(.{ .split_pane = .{
        .pane = left.id,
        .direction = .right,
        .new_pane = .{ .cwd = "/right" },
    } });
    const right = split_events[0].pane_created.pane;
    const old_split = tab.root.id;
    _ = try state.apply(.{ .set_ratio = .{ .split = old_split, .ratio = 0.25 } });
    _ = try state.apply(.{ .set_pane_title = .{ .pane = right, .title = "right" } });

    const before = state.revision;
    const closed = try state.apply(.{ .close_pane = .{ .pane = right, .now_ms = 1_000 } });
    try testing.expectEqual(right, closed[0].pane_closed.pane);
    try testing.expectEqual(@as(usize, 1), state.pane_count);
    try testing.expectEqual(@as(usize, 1), state.closing_pane_count);
    try testing.expectEqual(@as(?u64, 1_000 + tree.closing.grace_ms), state.nextCloseDeadline());
    try testing.expectEqual(left, tab.root);
    try testing.expectEqual(@as(usize, 0), state.releasedTerminals().len);
    try testing.expectEqual(@as(u64, before + 1), state.revision);

    const restored = try state.apply(.{ .undo_close = .{ .now_ms = 1_000 + tree.closing.grace_ms - 1 } });
    try testing.expectEqual(@as(usize, 1), restored.len);
    try testing.expectEqual(tree.closing.Restored{ .id = right, .kind = .pane }, restored[0].close_restored);
    try testing.expectEqual(@as(usize, 2), state.pane_count);
    try testing.expectEqual(@as(usize, 0), state.closing_pane_count);
    try testing.expectEqual(null, state.nextCloseDeadline());
    try testing.expectEqual(null, state.closing.read(.pane));
    try testing.expectEqual(@as(u64, before + 2), state.revision);

    const node = state.findPane(right).?.node;
    const parent = node.parent.?;
    try testing.expectEqual(tree.Axis.horizontal, parent.body.split.axis);
    try testing.expectEqual(left.id, parent.body.split.first.id);
    try testing.expectEqual(right, parent.body.split.second.id);
    try testing.expectEqual(@as(f32, 0.25), parent.body.split.ratio);
    try testing.expect(parent.id != old_split);
    try testing.expectEqual(right, tab.focus);
    try testing.expectEqualStrings("right", node.body.pane.title);
    try testing.expectEqualStrings("/right", node.body.pane.cwd);

    const revision = state.revision;
    try testing.expectError(error.NothingToUndo, state.apply(.{ .undo_close = .{ .now_ms = 1_000 } }));
    try testing.expectEqual(revision, state.revision);
}

test "close expires at its exact deadline and hands off terminals" {
    var random = std.Random.DefaultPrng.init(7);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    _ = try state.apply(.{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const left = tab.root.id;
    const split_events = try state.apply(.{ .split_pane = .{ .pane = left, .direction = .right } });
    const right = split_events[0].pane_created.pane;
    const deadline = 1_000 + tree.closing.grace_ms;
    _ = try state.apply(.{ .close_pane = .{ .pane = right, .now_ms = 1_000 } });
    const revision = state.revision;

    try testing.expectError(error.NothingToUndo, state.apply(.{ .undo_close = .{ .now_ms = deadline } }));
    try testing.expectEqual(revision, state.revision);
    try testing.expect(state.closing.read(.pane) != null);

    var early: tree.closing.TerminationBatch = .{};
    state.expire(deadline - 1, &early);
    try testing.expectEqual(@as(usize, 0), early.items().len);
    try testing.expect(state.closing.read(.pane) != null);

    var due: tree.closing.TerminationBatch = .{};
    state.expire(deadline, &due);
    try testing.expectEqual(@as(usize, 1), due.items().len);
    try testing.expectEqual(right, due.items()[0]);
    try testing.expectEqual(revision, state.revision);
    try testing.expectEqual(null, state.closing.read(.pane));
    try testing.expectEqual(@as(usize, 0), state.closing_pane_count);
    try testing.expectEqual(@as(usize, 1), state.pane_count);
    try testing.expectEqual(null, state.nextCloseDeadline());
    try testing.expectEqual(null, state.findPane(right));
}

test "a second close in the same scope replaces the retained layout" {
    var random = std.Random.DefaultPrng.init(8);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    _ = try state.apply(.{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const left = tab.root.id;
    const first = try state.apply(.{ .split_pane = .{ .pane = left, .direction = .right } });
    const first_pane = first[0].pane_created.pane;
    const second = try state.apply(.{ .split_pane = .{ .pane = left, .direction = .right } });
    const second_pane = second[0].pane_created.pane;

    _ = try state.apply(.{ .close_pane = .{ .pane = first_pane, .now_ms = 100 } });
    const replaced = try state.apply(.{ .close_pane = .{ .pane = second_pane, .now_ms = 200 } });
    try testing.expectEqual(second_pane, replaced[0].pane_closed.pane);
    try testing.expectEqual(first_pane, state.releasedTerminals()[0]);
    try testing.expectEqual(@as(usize, 1), state.releasedTerminals().len);
    try testing.expectEqual(second_pane, state.closing.read(.pane).?.id());
    try testing.expectEqual(@as(usize, 1), state.closing_pane_count);

    const restored = try state.apply(.{ .undo_close = .{ .now_ms = 300 } });
    try testing.expectEqual(second_pane, restored[0].close_restored.id);
    try testing.expectEqual(@as(usize, 0), state.releasedTerminals().len);
    try testing.expect(state.findPane(second_pane) != null);
    try testing.expectEqual(null, state.findPane(first_pane));
    try testing.expectEqual(null, state.closing.read(.pane));
}

test "nested closes undo in reverse order" {
    var random = std.Random.DefaultPrng.init(9);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    const first = try state.apply(.{ .create_window = .{ .title = "one" } });
    const window_one = first[0].window_created.window;
    const tab_one = first[1].tab_created.tab;
    const pane_a = first[2].pane_created.pane;
    const split = try state.apply(.{ .split_pane = .{ .pane = pane_a, .direction = .right } });
    const pane_b = split[0].pane_created.pane;
    const second_tab = try state.apply(.{ .new_tab = .{ .window = window_one } });
    const tab_two = second_tab[0].tab_created.tab;
    const pane_c = second_tab[1].pane_created.pane;
    const second_window = try state.apply(.{ .create_window = .{ .title = "two" } });
    const pane_d = second_window[2].pane_created.pane;

    _ = try state.apply(.{ .close_pane = .{ .pane = pane_b, .now_ms = 0 } });
    _ = try state.apply(.{ .close_tab = .{ .tab = tab_one, .now_ms = 1 } });
    _ = try state.apply(.{ .close_window = .{ .window = window_one, .now_ms = 2 } });
    try testing.expect(state.closing.read(.pane) != null);
    try testing.expect(state.closing.read(.tab) != null);
    try testing.expect(state.closing.read(.window) != null);
    try testing.expectEqual(null, state.findWindow(window_one));

    const undo_window = try state.apply(.{ .undo_close = .{ .now_ms = 3 } });
    try testing.expectEqual(tree.closing.Restored{ .id = window_one, .kind = .window }, undo_window[0].close_restored);
    try testing.expectEqual(null, state.closing.read(.window));

    const undo_tab = try state.apply(.{ .undo_close = .{ .now_ms = 3 } });
    try testing.expectEqual(tree.closing.Restored{ .id = tab_one, .kind = .tab }, undo_tab[0].close_restored);
    try testing.expectEqual(null, state.closing.read(.tab));

    const undo_pane = try state.apply(.{ .undo_close = .{ .now_ms = 3 } });
    try testing.expectEqual(tree.closing.Restored{ .id = pane_b, .kind = .pane }, undo_pane[0].close_restored);
    try testing.expectEqual(null, state.closing.read(.pane));
    try testing.expectEqual(null, state.nextCloseDeadline());

    const window = state.findWindow(window_one).?.window;
    try testing.expectEqual(@as(usize, 2), window.tabs.items.len);
    try testing.expectEqual(tab_one, window.tabs.items[0].id);
    try testing.expectEqual(tab_two, window.tabs.items[1].id);
    try testing.expectEqual(tab_two, window.active);
    const restored_tab = state.findTab(tab_one).?.tab;
    try testing.expectEqual(@as(usize, 2), tree.countPanes(restored_tab.root));
    try testing.expectEqual(pane_b, restored_tab.focus);
    try testing.expect(state.findPane(pane_a) != null);
    try testing.expect(state.findPane(pane_b) != null);
    try testing.expect(state.findPane(pane_c) != null);
    try testing.expect(state.findPane(pane_d) != null);
    try testing.expectEqual(@as(usize, 4), state.pane_count);
}

test "undo by id restores a pane after its tab is detached" {
    var random = std.Random.DefaultPrng.init(10);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    _ = try state.apply(.{ .create_window = .{} });
    const window = state.windows.items[0];
    const tab_one = window.tabs.items[0].id;
    const pane_a = window.tabs.items[0].root.id;
    const split = try state.apply(.{ .split_pane = .{ .pane = pane_a, .direction = .right } });
    const pane_b = split[0].pane_created.pane;
    _ = try state.apply(.{ .new_tab = .{ .window = window.id } });

    _ = try state.apply(.{ .close_pane = .{ .pane = pane_b, .now_ms = 0 } });
    _ = try state.apply(.{ .close_tab = .{ .tab = tab_one, .now_ms = 1 } });
    try testing.expect(state.closing.read(.pane) != null);
    try testing.expect(state.closing.read(.tab) != null);
    try testing.expectEqual(null, state.findTab(tab_one));

    const undo_pane = try state.apply(.{ .undo_close = .{ .now_ms = 2, .closed_id = pane_b } });
    try testing.expectEqual(tree.closing.Restored{ .id = pane_b, .kind = .pane }, undo_pane[0].close_restored);
    try testing.expectEqual(null, state.findTab(tab_one));
    try testing.expect(state.findPane(pane_b).?.tab.id != tab_one);
    try testing.expect(state.closing.read(.tab) != null);

    const undo_tab = try state.apply(.{ .undo_close = .{ .now_ms = 2, .closed_id = tab_one } });
    try testing.expectEqual(tree.closing.Restored{ .id = tab_one, .kind = .tab }, undo_tab[0].close_restored);
    try testing.expect(state.findTab(tab_one) != null);
    try testing.expectEqual(null, state.closing.read(.tab));
}

test "stop drains live, released and retained terminals once and blocks mutation" {
    var random = std.Random.DefaultPrng.init(11);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    _ = try state.apply(.{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const pane_a = tab.root.id;
    const first = try state.apply(.{ .split_pane = .{ .pane = pane_a, .direction = .right } });
    const pane_b = first[0].pane_created.pane;
    const second = try state.apply(.{ .split_pane = .{ .pane = pane_a, .direction = .right } });
    const pane_c = second[0].pane_created.pane;
    _ = try state.apply(.{ .create_window = .{ .pane = .{ .content = .{ .browser = "about:blank" } } } });

    _ = try state.apply(.{ .close_pane = .{ .pane = pane_b, .now_ms = 0 } });
    _ = try state.apply(.{ .close_pane = .{ .pane = pane_c, .now_ms = 1 } });
    try testing.expectEqual(pane_b, state.releasedTerminals()[0]);

    const revision = state.revision;
    var batch: tree.closing.TerminationBatch = .{};
    state.stop(&batch);
    try testing.expect(state.stopped);
    try testing.expectEqual(@as(usize, 0), state.windows.items.len);
    try testing.expectEqual(@as(usize, 0), state.tab_count);
    try testing.expectEqual(@as(usize, 0), state.pane_count);
    try testing.expectEqual(@as(usize, 0), state.closing_pane_count);
    try testing.expectEqual(null, state.nextCloseDeadline());
    try testing.expectEqual(revision, state.revision);
    try testing.expectEqual(@as(usize, 3), batch.items().len);
    try testing.expectEqual(pane_a, batch.items()[0]);
    try testing.expectEqual(pane_b, batch.items()[1]);
    try testing.expectEqual(pane_c, batch.items()[2]);
    try testing.expectEqual(@as(usize, 0), state.releasedTerminals().len);

    try testing.expectError(error.Stopped, state.apply(.{ .create_window = .{} }));
}

test "undo respects the revision ceiling and keeps the record" {
    var random = std.Random.DefaultPrng.init(12);
    var state = tree.State.init(testing.allocator, random.random());
    defer state.deinit();

    _ = try state.apply(.{ .create_window = .{} });
    const tab = state.windows.items[0].tabs.items[0];
    const split = try state.apply(.{ .split_pane = .{ .pane = tab.root.id, .direction = .right } });
    const pane = split[0].pane_created.pane;
    _ = try state.apply(.{ .close_pane = .{ .pane = pane, .now_ms = 0 } });

    state.revision = std.math.maxInt(u64);
    try testing.expectError(error.RevisionExhausted, state.apply(.{ .undo_close = .{ .now_ms = 1 } }));
    try testing.expectEqual(std.math.maxInt(u64), state.revision);
    try testing.expect(state.closing.read(.pane) != null);
    try testing.expectEqual(pane, state.closing.read(.pane).?.id());
}
