//! Bounded decoding of untrusted JSON into a new model.
const std = @import("std");
const model = @import("model");
const snapshot = @import("snapshot.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Object = std.json.ObjectMap;

const max_depth = 10;
const max_tokens = 16_384;
pub const DecodeError = Allocator.Error || error{ Corrupt, UnsupportedVersion };

pub const Restored = struct {
    state: model.State,
    migrated: bool,
};

/// The returned state owns its model allocations and can be used immediately
/// by the reducer. Use fresh cryptographic randomness in production.
pub fn decode(gpa: Allocator, random: std.Random, bytes: []const u8) DecodeError!Restored {
    try preflight(gpa, bytes);
    const parsed = std.json.parseFromSlice(Value, gpa, bytes, .{
        .max_value_len = snapshot.max_file_bytes,
        .parse_numbers = false,
    }) catch |err| return mapJsonError(err);
    defer parsed.deinit();

    const envelope = try asObject(parsed.value);
    const raw_version = try field(envelope, "version");
    if (raw_version != .number_string) return error.Corrupt;
    if (std.mem.indexOfAny(u8, raw_version.number_string, ".eE") != null) return error.Corrupt;
    const version = std.fmt.parseInt(u8, raw_version.number_string, 10) catch return error.UnsupportedVersion;
    if (version != 0 and version != snapshot.version) return error.UnsupportedVersion;

    try memberCount(envelope, 2);
    const windows = try array(try field(envelope, "windows"));
    if (windows.len > model.limits.max_windows) return error.Corrupt;

    var state = model.State.init(gpa, random);
    errdefer state.deinit();
    var reader: Decoder = .{ .gpa = gpa, .migrated = version == 0 };
    defer reader.ids.deinit(gpa);
    try state.windows.ensureTotalCapacity(gpa, windows.len);
    for (windows) |entry| try reader.readWindow(&state, entry);
    return .{ .state = state, .migrated = reader.migrated };
}

fn preflight(gpa: Allocator, bytes: []const u8) DecodeError!void {
    if (bytes.len > snapshot.max_file_bytes) return error.Corrupt;
    var scanner = std.json.Scanner.initCompleteInput(gpa, bytes);
    defer scanner.deinit();
    var depth: usize = 0;
    var count: usize = 0;
    while (true) {
        switch (scanner.next() catch |err| return mapJsonError(err)) {
            .object_begin, .array_begin => {
                depth += 1;
                if (depth > max_depth) return error.Corrupt;
            },
            .object_end, .array_end => depth -= 1,
            .string, .number, .true, .false, .null => {},
            .end_of_document => return,
            // Escapes may produce several fragments per string. Count only
            // the final token so even maximally escaped layouts fit.
            else => continue,
        }
        count += 1;
        if (count > max_tokens) return error.Corrupt;
    }
}

fn mapJsonError(err: anyerror) DecodeError {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.Corrupt;
}

const Decoder = struct {
    gpa: Allocator,
    migrated: bool,
    ids: std.AutoHashMapUnmanaged(model.Id, void) = .empty,
    total_panes: usize = 0,

    fn objectId(self: *Decoder, object: Object) DecodeError!model.Id {
        const id = try readId(try field(object, "id"));
        const slot = try self.ids.getOrPut(self.gpa, id);
        if (slot.found_existing) return error.Corrupt;
        return id;
    }

    fn readWindow(self: *Decoder, state: *model.State, entry: Value) DecodeError!void {
        const object = try asObject(entry);
        try memberCount(object, 4);
        const id = try self.objectId(object);
        const active = try readId(try field(object, "active"));
        const title = try string(try field(object, "title"), model.limits.max_title_bytes);
        const tabs = try array(try field(object, "tabs"));
        if (tabs.len == 0 or tabs.len > model.limits.max_tabs - state.tab_count or
            tabs.len > model.limits.max_panes - self.total_panes) return error.Corrupt;

        const window = blk: {
            const window = try self.gpa.create(model.Window);
            errdefer self.gpa.destroy(window);
            window.* = .{
                .id = id,
                .title = try self.gpa.dupe(u8, title),
                .active = active,
                .tabs = .empty,
            };
            break :blk window;
        };
        // State now owns the window, including any tabs attached before
        // a subsequent validation or allocation error.
        state.windows.appendAssumeCapacity(window);
        try window.tabs.ensureTotalCapacity(self.gpa, tabs.len);
        var found_active = false;
        for (tabs) |entry_tab| {
            const old_total = self.total_panes;
            const tab = try self.readTab(entry_tab);
            window.tabs.appendAssumeCapacity(tab);
            state.tab_count += 1;
            state.pane_count += self.total_panes - old_total;
            found_active = found_active or tab.id == active;
        }
        if (!found_active) return error.Corrupt;
    }

    fn readTab(self: *Decoder, entry: Value) DecodeError!*model.Tab {
        const object = try asObject(entry);
        try memberCount(object, if (self.migrated) 4 else 5);
        const id = try self.objectId(object);
        const focus = try readId(try field(object, "focus"));
        const title = try string(try field(object, "title"), model.limits.max_title_bytes);
        const nodes = try array(try field(object, "nodes"));
        const zoomed = if (self.migrated) false else blk: {
            const value = try field(object, "zoomed");
            if (value != .bool) return error.Corrupt;
            break :blk value.bool;
        };
        const remaining = model.limits.max_panes - self.total_panes;
        if (remaining == 0 or nodes.len == 0 or nodes.len > 2 * remaining - 1) return error.Corrupt;

        var tree: Tree = .{ .remaining = nodes, .focus = focus };
        const root = try self.readNode(&tree, null, 0);
        errdefer freeTree(self.gpa, root);
        if (tree.remaining.len != 0 or !tree.found_focus or (zoomed and root.body != .split)) return error.Corrupt;

        const tab = try self.gpa.create(model.Tab);
        errdefer self.gpa.destroy(tab);
        tab.* = .{
            .id = id,
            .title = try self.gpa.dupe(u8, title),
            .root = root,
            .focus = focus,
            .zoomed = zoomed,
        };
        return tab;
    }

    const Tree = struct {
        remaining: []const Value,
        focus: model.Id,
        found_focus: bool = false,
    };

    fn readNode(self: *Decoder, tree: *Tree, parent: ?*model.Node, depth: usize) DecodeError!*model.Node {
        if (tree.remaining.len == 0) return error.Corrupt;
        const object = try asObject(tree.remaining[0]);
        tree.remaining = tree.remaining[1..];
        try memberCount(object, 2);
        const id = try self.objectId(object);
        const node = try self.gpa.create(model.Node);
        errdefer self.gpa.destroy(node);

        const body: model.Node.Body = if (object.get("split")) |value| blk: {
            if (depth >= model.limits.max_split_depth) return error.Corrupt;
            const split = try asObject(value);
            try memberCount(split, 2);
            const axis = try enumValue(model.Axis, try field(split, "axis"));
            const ratio_value = try field(split, "ratio");
            if (ratio_value != .number_string) return error.Corrupt;
            const ratio = std.fmt.parseFloat(f32, ratio_value.number_string) catch return error.Corrupt;
            if (!std.math.isFinite(ratio) or ratio < model.limits.min_ratio or ratio > model.limits.max_ratio)
                return error.Corrupt;
            const first = try self.readNode(tree, node, depth + 1);
            errdefer freeTree(self.gpa, first);
            const second = try self.readNode(tree, node, depth + 1);
            break :blk .{ .split = .{ .axis = axis, .ratio = ratio, .first = first, .second = second } };
        } else blk: {
            if (self.total_panes == model.limits.max_panes) return error.Corrupt;
            const pane = try self.readPane(try field(object, "pane"));
            self.total_panes += 1;
            tree.found_focus = tree.found_focus or id == tree.focus;
            break :blk .{ .pane = pane };
        };
        node.* = .{ .id = id, .parent = parent, .body = body };
        return node;
    }

    fn readPane(self: *Decoder, entry: Value) DecodeError!model.Pane {
        const object = try asObject(entry);
        try memberCount(object, 4);
        const kind = try enumValue(model.PaneKind, try field(object, "kind"));
        const title = try string(try field(object, "title"), model.limits.max_title_bytes);
        const cwd = try path(try field(object, "cwd"), model.limits.max_path_bytes);
        const url_value = try field(object, "url");
        if (kind == .terminal and url_value != .null) return error.Corrupt;
        const url = if (url_value == .null) "" else try path(url_value, model.limits.max_url_bytes);
        const owned_title = try self.gpa.dupe(u8, title);
        errdefer self.gpa.free(owned_title);
        const owned_cwd = try self.gpa.dupe(u8, cwd);
        errdefer self.gpa.free(owned_cwd);
        return .{
            .title = owned_title,
            .cwd = owned_cwd,
            .content = switch (kind) {
                .terminal => .terminal,
                .browser => .{ .browser = .{ .url = try self.gpa.dupe(u8, url) } },
                .screen => .{ .screen = .{ .host = try self.gpa.dupe(u8, url) } },
            },
        };
    }
};

/// The model's deinit handles complete tabs. A decoder failure can also
/// leave a complete subtree with no attached tab.
fn freeTree(gpa: Allocator, node: *model.Node) void {
    switch (node.body) {
        .split => |split| {
            freeTree(gpa, split.first);
            freeTree(gpa, split.second);
        },
        .pane => |pane| {
            if (pane.content == .browser) gpa.free(pane.content.browser.url);
            gpa.free(pane.title);
            gpa.free(pane.cwd);
        },
    }
    gpa.destroy(node);
}

fn asObject(value: Value) error{Corrupt}!Object {
    if (value != .object) return error.Corrupt;
    return value.object;
}

fn memberCount(object: Object, count: usize) error{Corrupt}!void {
    if (object.count() != count) return error.Corrupt;
}

fn field(object: Object, name: []const u8) error{Corrupt}!Value {
    return object.get(name) orelse error.Corrupt;
}

fn array(value: Value) error{Corrupt}![]const Value {
    if (value != .array) return error.Corrupt;
    return value.array.items;
}

fn string(value: Value, limit: usize) error{Corrupt}![]const u8 {
    if (value != .string or value.string.len > limit) return error.Corrupt;
    return value.string;
}

fn path(value: Value, limit: usize) error{Corrupt}![]const u8 {
    const text = try string(value, limit);
    if (std.mem.indexOfScalar(u8, text, 0) != null) return error.Corrupt;
    return text;
}

fn readId(value: Value) error{Corrupt}!model.Id {
    const id = model.Id.parseHex(try string(value, model.Id.hex_len)) catch return error.Corrupt;
    if (id == model.Id.none) return error.Corrupt;
    return id;
}

fn enumValue(comptime T: type, value: Value) error{Corrupt}!T {
    return std.meta.stringToEnum(T, try string(value, 16)) orelse error.Corrupt;
}
