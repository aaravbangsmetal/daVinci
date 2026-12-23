//! MCP tools for `davinci mcp` (P19.5): schemas and dispatch.

const std = @import("std");
const protocol = @import("protocol");
const connection = @import("connection.zig");
const app_endpoint = @import("app-endpoint.zig");
const agents = @import("agents.zig");
const worktree = @import("worktree.zig");
const scripting = @import("scripting.zig");
const key_mod = @import("key.zig");

pub const CreatedPanes = struct {
    allocator: std.mem.Allocator,
    ids: std.ArrayList([32]u8) = .empty,

    pub fn init(allocator: std.mem.Allocator) CreatedPanes {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *CreatedPanes) void {
        self.ids.deinit(self.allocator);
    }

    pub fn add(self: *CreatedPanes, raw: []const u8) void {
        const normalized = normalizePaneId(raw) orelse return;
        if (self.contains(&normalized)) return;
        self.ids.append(self.allocator, normalized) catch {};
    }

    pub fn contains(self: *const CreatedPanes, pane_id: []const u8) bool {
        const normalized = normalizePaneId(pane_id) orelse return false;
        for (self.ids.items) |entry| {
            if (std.mem.eql(u8, &entry, &normalized)) return true;
        }
        return false;
    }
};

fn normalizePaneId(raw: []const u8) ?[32]u8 {
    if (raw.len != 32) return null;
    var out: [32]u8 = undefined;
    for (raw, 0..) |byte, index| {
        if (!std.ascii.isHex(byte)) return null;
        out[index] = std.ascii.toLower(byte);
    }
    return out;
}

pub const Env = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    connector: ?connection.Connector = null,
    app: ?*app_endpoint.AppConnection = null,
    /// The caller's pane from DAVINCI_PANE, used for "here" defaults.
    pane: ?[]const u8 = null,
    /// Panes created in this MCP session; input into them needs no prompt.
    created_panes: ?*CreatedPanes = null,
};

pub const Catalog = struct {
    action_ids: []const []const u8 = &.{},
    config_keys: []const []const u8 = &.{},
    agent_names: []const []const u8 = &.{},
};

pub const ToolResult = struct {
    json: []u8,
    is_error: bool,
};

const Call = struct {
    env: Env,
    args: std.json.ObjectMap,
    last_code: []const u8 = "error",
    last_message: []const u8 = "",
    last_reason: ?[]const u8 = null,

    fn fail(self: *Call, code: []const u8, text: []const u8) error{CallFailed} {
        self.last_code = code;
        self.last_message = text;
        return error.CallFailed;
    }

    fn stringArg(self: *Call, name: []const u8) ?[]const u8 {
        const value = self.args.get(name) orelse return null;
        if (value != .string) return null;
        return value.string;
    }

    fn boolArg(self: *Call, name: []const u8) ?bool {
        const value = self.args.get(name) orelse return null;
        if (value != .bool) return null;
        return value.bool;
    }

    fn intArg(self: *Call, name: []const u8) ?u32 {
        const value = self.args.get(name) orelse return null;
        return switch (value) {
            .integer => |number| if (number >= 0 and number <= std.math.maxInt(u32)) @intCast(number) else null,
            .float => |number| if (number >= 0 and number <= std.math.maxInt(u32)) @intFromFloat(number) else null,
            .number_string => |text| std.fmt.parseInt(u32, text, 10) catch null,
            else => null,
        };
    }

    fn valueArg(self: *Call, name: []const u8) ?std.json.Value {
        return self.args.get(name);
    }

    fn daemon(self: *Call) !connection.Client {
        agents.configure(self.env.io, self.env.connector);
        return agents.connectDaemon(self.env.allocator) catch |failure| {
            const code = agents.lastErrorCode();
            const text = agents.lastErrorMessage();
            return self.fail(
                if (code.len != 0) code else @errorName(failure),
                if (text.len != 0) text else "could not connect to the daemon",
            );
        };
    }

    fn daemonCall(self: *Call, client: *connection.Client, method: protocol.control.Method, params: []const u8) ![]u8 {
        return agents.callJson(self.env.allocator, client, method, params) catch |failure| {
            const code = agents.lastErrorCode();
            const text = agents.lastErrorMessage();
            return self.fail(
                if (code.len != 0) code else @errorName(failure),
                if (text.len != 0) text else "the daemon returned an error",
            );
        };
    }

    fn appCall(self: *Call, method: []const u8, params: []const u8) ![]u8 {
        const conn = self.env.app orelse return self.fail("app_not_running", "the app is not running");
        return self.appCallWithTimeout(method, params, conn.timeout_ms);
    }

    fn appCallWithTimeout(self: *Call, method: []const u8, params: []const u8, timeout_ms: u64) ![]u8 {
        const conn = self.env.app orelse return self.fail("app_not_running", "the app is not running");
        return conn.callWithTimeout(method, params, timeout_ms) catch |failure| {
            const code = conn.lastErrorCode();
            const text = conn.lastErrorMessage();
            const reason = conn.lastErrorReason();
            self.last_reason = if (reason.len != 0) reason else null;
            return self.fail(
                if (code.len != 0) code else @errorName(failure),
                if (text.len != 0) text else "the app returned an error",
            );
        };
    }

    fn ownsOrCreatedPane(self: *const Call, pane_id: []const u8) bool {
        const target = normalizePaneId(pane_id) orelse return false;
        if (self.env.pane) |own| {
            if (normalizePaneId(own)) |normalized_own| {
                if (std.mem.eql(u8, &target, &normalized_own)) return true;
            }
        }
        if (self.env.created_panes) |created| {
            if (created.contains(&target)) return true;
        }
        return false;
    }

    fn recordCreatedPane(self: *Call, pane_id: []const u8) void {
        if (self.env.created_panes) |created| {
            created.add(pane_id);
        }
    }

    fn requireInputConsent(self: *Call, pane_id: []const u8) !void {
        const normalized = normalizePaneId(pane_id) orelse
            return self.fail("invalid_params", "a pane ID must be 32 hexadecimal digits");
        if (self.ownsOrCreatedPane(&normalized)) return;

        const Params = struct { pane: []const u8 };
        const params = try std.json.Stringify.valueAlloc(self.env.allocator, Params{ .pane = &normalized }, .{});
        defer self.env.allocator.free(params);
        const result = try self.appCallWithTimeout("consent.input", params, app_endpoint.consent_timeout_ms);
        defer self.env.allocator.free(result);
        const parsed = parseJson(self.env.allocator, result) catch
            return self.fail("error", "the app returned an invalid consent reply");
        defer parsed.deinit();
        const object = objectField(parsed.value) orelse
            return self.fail("error", "the app returned an invalid consent reply");
        const granted = object.get("granted") orelse
            return self.fail("error", "the app returned an invalid consent reply");
        if (granted != .bool or !granted.bool) {
            return self.fail("denied", "the consent gate refused this call");
        }
    }

    fn resolvePane(self: *Call, client: *connection.Client, prefix: ?[]const u8) ![]u8 {
        const wanted = prefix orelse self.env.pane orelse
            return self.fail("invalid_params", "needs a pane");
        var found = agents.findPane(self.env.allocator, client, wanted) catch |failure| switch (failure) {
            error.NotFound => return self.fail("not_found", "no matching pane"),
            error.AmbiguousId => return self.fail("invalid_params", "the pane prefix matches more than one pane"),
            error.InvalidId => return self.fail("invalid_params", "a pane ID is 1 to 32 hexadecimal digits"),
            else => return self.fail("error", "could not resolve the pane"),
        };
        defer found.deinit(self.env.allocator);
        return self.env.allocator.dupe(u8, found.pane_id);
    }

    fn sendText(self: *Call, client: *connection.Client, pane_id: []const u8, text: []const u8) !void {
        const params = try scripting.sendParams(self.env.allocator, pane_id, .{ .text = text });
        defer self.env.allocator.free(params);
        const json = try self.daemonCall(client, .@"pane.send", params);
        self.env.allocator.free(json);
    }

    fn sendEnter(self: *Call, client: *connection.Client, pane_id: []const u8) !void {
        const event = key_mod.parse("Enter") catch return self.fail("invalid_params", "invalid key");
        const params = try scripting.sendParams(self.env.allocator, pane_id, .{ .key = event });
        defer self.env.allocator.free(params);
        const json = try self.daemonCall(client, .@"pane.send", params);
        self.env.allocator.free(json);
    }

    fn readPane(self: *Call, client: *connection.Client, pane_id: []const u8, source: scripting.Source, limit_bytes: ?u32) ![]u8 {
        const params = try scripting.readParams(self.env.allocator, pane_id, .{ .source = source, .limit_bytes = limit_bytes });
        defer self.env.allocator.free(params);
        const json = try self.daemonCall(client, .@"pane.read", params);
        defer self.env.allocator.free(json);
        const parsed = parseJson(self.env.allocator, json) catch return self.fail("error", "the daemon returned an invalid result");
        defer parsed.deinit();
        const object = switch (parsed.value) {
            .object => |value| value,
            else => return self.fail("error", "the daemon returned an invalid result"),
        };
        const text = stringField(object, "text") orelse return self.fail("error", "the daemon returned an incomplete result");
        return self.env.allocator.dupe(u8, text);
    }
};

fn parseJson(allocator: std.mem.Allocator, text: []const u8) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, allocator, text, .{ .parse_numbers = false });
}

fn stringField(object: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    const value = object.get(name) orelse return null;
    if (value != .string) return null;
    return value.string;
}

fn objectField(value: std.json.Value) ?std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => null,
    };
}

fn failureResult(allocator: std.mem.Allocator, code: []const u8, reason: ?[]const u8, text: []const u8) ToolResult {
    const Payload = struct {
        @"error": struct { code: []const u8, message: []const u8, reason: ?[]const u8 = null },
    };
    const json = std.json.Stringify.valueAlloc(allocator, Payload{
        .@"error" = .{ .code = code, .message = text, .reason = reason },
    }, .{ .emit_null_optional_fields = false }) catch allocator.dupe(u8, "{\"error\":{\"code\":\"internal\",\"message\":\"out of memory\"}}") catch unreachable;
    return .{ .json = json, .is_error = true };
}

/// Runs one tool. `arguments_json` is the MCP `arguments` object (or `{}`).
pub fn call(env: Env, tool: []const u8, arguments_json: []const u8) ToolResult {
    const parsed = parseJson(env.allocator, arguments_json) catch {
        return failureResult(env.allocator, "invalid_params", null, "arguments must be a JSON object");
    };
    defer parsed.deinit();
    const args = objectField(parsed.value) orelse {
        return failureResult(env.allocator, "invalid_params", null, "arguments must be a JSON object");
    };
    var state: Call = .{ .env = env, .args = args };
    const json = dispatch(&state, tool) catch |failure| {
        const code = state.last_code;
        const text = if (state.last_message.len != 0) state.last_message else @errorName(failure);
        return failureResult(env.allocator, code, state.last_reason, text);
    };
    return .{ .json = json, .is_error = false };
}

fn dispatch(state: *Call, tool: []const u8) ![]u8 {
    if (std.mem.eql(u8, tool, "davinci_state")) return toolState(state);
    if (std.mem.eql(u8, tool, "davinci_actions")) return toolActions(state);
    if (std.mem.eql(u8, tool, "davinci_do")) return toolDo(state);
    if (std.mem.eql(u8, tool, "davinci_settings")) return toolSettings(state);
    if (std.mem.eql(u8, tool, "davinci_pane")) return toolPane(state);
    if (std.mem.eql(u8, tool, "davinci_send")) return toolSend(state);
    if (std.mem.eql(u8, tool, "davinci_read")) return toolRead(state);
    if (std.mem.eql(u8, tool, "davinci_wait")) return toolWait(state);
    if (std.mem.eql(u8, tool, "davinci_open")) return toolOpen(state);
    if (std.mem.eql(u8, tool, "davinci_agent_spawn")) return toolAgentSpawn(state);
    if (std.mem.eql(u8, tool, "davinci_agent_message")) return toolAgentMessage(state);
    if (std.mem.eql(u8, tool, "davinci_agents")) return toolAgents(state);
    if (std.mem.eql(u8, tool, "davinci_worktree")) return toolWorktree(state);
    if (std.mem.eql(u8, tool, "davinci_find")) return toolFind(state);
    if (std.mem.eql(u8, tool, "davinci_image")) return toolImage(state);
    return state.fail("unknown_tool", "no such tool");
}

fn toolState(state: *Call) ![]u8 {
    if (state.env.app != null) return state.appCall("app.state", "{}");

    var client = try state.daemon();
    defer client.deinit();
    var arena = std.heap.ArenaAllocator.init(state.env.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var windows_out: std.json.Array = .init(a);
    var offset: u32 = 0;
    while (true) {
        const params = if (offset == 0)
            try a.dupe(u8, "{}")
        else
            try std.fmt.allocPrint(a, "{{\"offset\":{d}}}", .{offset});
        const json = try state.daemonCall(&client, .@"window.list", params);
        defer state.env.allocator.free(json);
        const parsed = try parseJson(state.env.allocator, json);
        defer parsed.deinit();
        const object = objectField(parsed.value) orelse return state.fail("error", "incomplete window list");
        const windows = object.get("windows") orelse return state.fail("error", "incomplete window list");
        if (windows != .array) return state.fail("error", "incomplete window list");
        for (windows.array.items) |window| {
            const window_object = objectField(window) orelse continue;
            var tabs_out: std.json.Array = .init(a);
            const tabs = window_object.get("tabs") orelse continue;
            if (tabs != .array) continue;
            for (tabs.array.items) |tab| {
                const tab_object = objectField(tab) orelse continue;
                var panes_out: std.json.Array = .init(a);
                const panes = tab_object.get("panes") orelse continue;
                if (panes != .array) continue;
                for (panes.array.items) |pane| {
                    const pane_object = objectField(pane) orelse continue;
                    const pane_id = stringField(pane_object, "pane_id") orelse continue;
                    const kind = stringField(pane_object, "kind") orelse "terminal";
                    var pane_map: std.json.ObjectMap = .empty;
                    try pane_map.put(a, "pane_id", .{ .string = try a.dupe(u8, pane_id) });
                    try pane_map.put(a, "kind", .{ .string = try a.dupe(u8, kind) });
                    if (std.mem.eql(u8, kind, "terminal")) {
                        const info_params = try std.fmt.allocPrint(a, "{{\"pane_id\":\"{s}\"}}", .{pane_id});
                        const info_json = state.daemonCall(&client, .@"pane.info", info_params) catch "";
                        if (info_json.len != 0) {
                            defer state.env.allocator.free(info_json);
                            const info_parsed = parseJson(state.env.allocator, info_json) catch null;
                            if (info_parsed) |info| {
                                defer info.deinit();
                                if (objectField(info.value)) |info_object| {
                                    inline for (.{ "title", "cwd", "executable" }) |field| {
                                        if (stringField(info_object, field)) |value| {
                                            try pane_map.put(a, field, .{ .string = try a.dupe(u8, value) });
                                        }
                                    }
                                    if (stringField(info_object, "name")) |value| {
                                        try pane_map.put(a, "program", .{ .string = try a.dupe(u8, value) });
                                    }
                                }
                            }
                        }
                    }
                    try panes_out.append(.{ .object = pane_map });
                }
                var tab_map: std.json.ObjectMap = .empty;
                if (stringField(tab_object, "tab_id")) |tab_id| {
                    try tab_map.put(a, "tab_id", .{ .string = try a.dupe(u8, tab_id) });
                }
                try tab_map.put(a, "panes", .{ .array = panes_out });
                try tabs_out.append(.{ .object = tab_map });
            }
            var window_map: std.json.ObjectMap = .empty;
            if (stringField(window_object, "window_id")) |window_id| {
                try window_map.put(a, "window_id", .{ .string = try a.dupe(u8, window_id) });
            }
            if (stringField(window_object, "title")) |title| {
                try window_map.put(a, "title", .{ .string = try a.dupe(u8, title) });
            }
            try window_map.put(a, "tabs", .{ .array = tabs_out });
            try windows_out.append(.{ .object = window_map });
        }
        const next = object.get("next_offset") orelse break;
        offset = switch (next) {
            .number_string => |text| std.fmt.parseInt(u32, text, 10) catch break,
            else => break,
        };
    }

    var root: std.json.ObjectMap = .empty;
    try root.put(a, "windows", .{ .array = windows_out });
    if (state.env.pane) |pane| try root.put(a, "caller_pane", .{ .string = try a.dupe(u8, pane) });
    return std.json.Stringify.valueAlloc(state.env.allocator, std.json.Value{ .object = root }, .{});
}

fn toolActions(state: *Call) ![]u8 {
    const Params = struct { group: ?[]const u8 = null, query: ?[]const u8 = null };
    const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{
        .group = state.stringArg("group"),
        .query = state.stringArg("query"),
    }, .{ .emit_null_optional_fields = false });
    defer state.env.allocator.free(params);
    return state.appCall("actions.list", params);
}

fn toolDo(state: *Call) ![]u8 {
    const action = state.stringArg("action") orelse return state.fail("invalid_params", "davinci_do needs an action");
    var pane_owned: ?[]u8 = null;
    defer if (pane_owned) |pane| state.env.allocator.free(pane);
    var pane = state.stringArg("pane");
    if (pane) |prefix| {
        if (prefix.len != 32) {
            if (state.daemon()) |client_value| {
                var client = client_value;
                defer client.deinit();
                pane_owned = try state.resolvePane(&client, prefix);
                pane = pane_owned;
            } else |_| {}
        }
    }
    const Params = struct {
        action: []const u8,
        pane: ?[]const u8 = null,
        params: ?std.json.Value = null,
    };
    const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{
        .action = action,
        .pane = pane,
        .params = state.valueArg("params"),
    }, .{ .emit_null_optional_fields = false });
    defer state.env.allocator.free(params);
    return state.appCall("actions.invoke", params);
}

fn toolSettings(state: *Call) ![]u8 {
    const op = state.stringArg("op") orelse return state.fail("invalid_params", "davinci_settings needs op");
    if (std.mem.eql(u8, op, "schema")) return state.appCall("config.schema", "{}");
    if (std.mem.eql(u8, op, "get")) {
        const Params = struct { keys: ?[]const []const u8 = null };
        var keys_buf: [1][]const u8 = undefined;
        var keys: ?[]const []const u8 = null;
        if (state.stringArg("key")) |key| {
            keys_buf[0] = key;
            keys = keys_buf[0..1];
        }
        const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{ .keys = keys }, .{ .emit_null_optional_fields = false });
        defer state.env.allocator.free(params);
        return state.appCall("config.get", params);
    }
    if (std.mem.eql(u8, op, "set")) {
        const key = state.stringArg("key") orelse return state.fail("invalid_params", "config set needs a key");
        const value = state.valueArg("value") orelse return state.fail("invalid_params", "config set needs a value");
        const Params = struct { key: []const u8, value: std.json.Value };
        const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{ .key = key, .value = value }, .{});
        defer state.env.allocator.free(params);
        return state.appCall("config.set", params);
    }
    if (std.mem.eql(u8, op, "undo")) return state.appCall("config.undo", "{}");
    return state.fail("invalid_params", "op must be schema, get, set or undo");
}

fn toolPane(state: *Call) ![]u8 {
    const op = state.stringArg("op") orelse return state.fail("invalid_params", "davinci_pane needs op");
    return toolPaneOp(state, op);
}

fn toolPaneOp(state: *Call, op: []const u8) ![]u8 {
    if (std.mem.eql(u8, op, "undo")) {
        var client = try state.daemon();
        defer client.deinit();
        return state.daemonCall(&client, .@"pane.undo", "{}");
    }
    if (std.mem.eql(u8, op, "new")) {
        var client = try state.daemon();
        defer client.deinit();
        const NewPane = struct { cwd: ?[]const u8 = null };
        const Params = struct { title: ?[]const u8 = null, pane: ?NewPane = null };
        const cwd = state.stringArg("cwd");
        const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{
            .title = state.stringArg("title"),
            .pane = if (cwd != null) .{ .cwd = cwd } else null,
        }, .{ .emit_null_optional_fields = false });
        defer state.env.allocator.free(params);
        const json = try state.daemonCall(&client, .@"window.create", params);
        errdefer state.env.allocator.free(json);
        if (parseJson(state.env.allocator, json)) |parsed| {
            defer parsed.deinit();
            if (objectField(parsed.value)) |object| {
                if (stringField(object, "pane_id")) |pane_id| {
                    state.recordCreatedPane(pane_id);
                    if (state.stringArg("command")) |command| {
                        try state.sendText(&client, pane_id, command);
                        try state.sendEnter(&client, pane_id);
                    }
                }
            }
        } else |_| {}
        return json;
    }
    if (std.mem.eql(u8, op, "split")) {
        var client = try state.daemon();
        defer client.deinit();
        const pane_id = try state.resolvePane(&client, state.stringArg("pane"));
        defer state.env.allocator.free(pane_id);
        const direction = state.stringArg("direction") orelse "right";
        if (agents.Direction.fromText(direction) == null) return state.fail("invalid_params", "direction must be left, right, up or down");
        const NewPane = struct { cwd: ?[]const u8 = null };
        const Params = struct { pane_id: []const u8, direction: []const u8, new_pane: ?NewPane = null };
        const cwd = state.stringArg("cwd");
        const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{
            .pane_id = pane_id,
            .direction = direction,
            .new_pane = if (cwd != null) .{ .cwd = cwd } else null,
        }, .{ .emit_null_optional_fields = false });
        defer state.env.allocator.free(params);
        const json = try state.daemonCall(&client, .@"pane.split", params);
        errdefer state.env.allocator.free(json);
        if (parseJson(state.env.allocator, json)) |parsed| {
            defer parsed.deinit();
            if (objectField(parsed.value)) |object| {
                if (stringField(object, "pane_id")) |new_pane| {
                    state.recordCreatedPane(new_pane);
                    if (state.stringArg("command")) |command| {
                        try state.sendText(&client, new_pane, command);
                        try state.sendEnter(&client, new_pane);
                    }
                }
            }
        } else |_| {}
        return json;
    }
    if (std.mem.eql(u8, op, "close")) {
        var client = try state.daemon();
        defer client.deinit();
        const pane_id = try state.resolvePane(&client, state.stringArg("pane"));
        defer state.env.allocator.free(pane_id);
        const list_json = try state.daemonCall(&client, .@"window.list", "{}");
        defer state.env.allocator.free(list_json);
        const parsed = try parseJson(state.env.allocator, list_json);
        defer parsed.deinit();
        const object = objectField(parsed.value) orelse return state.fail("error", "incomplete window list");
        const revision_value = object.get("revision") orelse return state.fail("error", "incomplete window list");
        const revision = switch (revision_value) {
            .number_string => |text| std.fmt.parseInt(u64, text, 10) catch return state.fail("error", "incomplete window list"),
            .integer => |number| if (number >= 0) @as(u64, @intCast(number)) else return state.fail("error", "incomplete window list"),
            else => return state.fail("error", "incomplete window list"),
        };
        const params = try std.fmt.allocPrint(state.env.allocator, "{{\"pane_id\":\"{s}\",\"expected_revision\":{d}}}", .{ pane_id, revision });
        defer state.env.allocator.free(params);
        return state.daemonCall(&client, .@"pane.close", params);
    }
    if (std.mem.eql(u8, op, "focus")) {
        var client = try state.daemon();
        defer client.deinit();
        const pane_id = try state.resolvePane(&client, state.stringArg("pane"));
        defer state.env.allocator.free(pane_id);
        const params = try std.fmt.allocPrint(state.env.allocator, "{{\"pane_id\":\"{s}\"}}", .{pane_id});
        defer state.env.allocator.free(params);
        return state.daemonCall(&client, .@"pane.focus", params);
    }
    return state.fail("invalid_params", "op must be new, split, close, focus or undo");
}

fn toolSend(state: *Call) ![]u8 {
    var client = try state.daemon();
    defer client.deinit();
    const pane_id = try state.resolvePane(&client, state.stringArg("pane"));
    defer state.env.allocator.free(pane_id);
    const text = state.stringArg("text");
    const key_text = state.stringArg("key");
    if (text == null and key_text == null) return state.fail("invalid_params", "davinci_send needs text or key");
    if (text != null and key_text != null) return state.fail("invalid_params", "davinci_send takes text or key, not both");
    try state.requireInputConsent(pane_id);
    if (text) |value| {
        try state.sendText(&client, pane_id, value);
        if (state.boolArg("submit") orelse false) try state.sendEnter(&client, pane_id);
    }
    if (key_text) |spec| {
        const event = key_mod.parse(spec) catch return state.fail("invalid_params", "invalid key spelling");
        const params = try scripting.sendParams(state.env.allocator, pane_id, .{ .key = event });
        defer state.env.allocator.free(params);
        const json = try state.daemonCall(&client, .@"pane.send", params);
        state.env.allocator.free(json);
    }
    return state.env.allocator.dupe(u8, "{\"sent\":true}");
}

fn toolRead(state: *Call) ![]u8 {
    var client = try state.daemon();
    defer client.deinit();
    const pane_id = try state.resolvePane(&client, state.stringArg("pane"));
    defer state.env.allocator.free(pane_id);
    const source: scripting.Source = if (state.stringArg("source")) |value|
        std.meta.stringToEnum(scripting.Source, value) orelse return state.fail("invalid_params", "source must be screen or history")
    else
        .screen;
    const limit = state.intArg("limit");
    const params = try scripting.readParams(state.env.allocator, pane_id, .{ .source = source, .limit_bytes = limit });
    defer state.env.allocator.free(params);
    return state.daemonCall(&client, .@"pane.read", params);
}

fn toolWait(state: *Call) ![]u8 {
    var client = try state.daemon();
    defer client.deinit();
    const pane_id = try state.resolvePane(&client, state.stringArg("pane"));
    defer state.env.allocator.free(pane_id);
    const kind = state.stringArg("kind") orelse return state.fail("invalid_params", "davinci_wait needs kind");
    const timeout_ms = state.intArg("timeout_ms") orelse 30_000;

    if (std.mem.eql(u8, kind, "quiet")) {
        const start = nowMs();
        var last_change = start;
        var previous: ?[]u8 = null;
        defer if (previous) |bytes| state.env.allocator.free(bytes);
        while (true) {
            const screen = try state.readPane(&client, pane_id, .screen, null);
            if (previous) |old| {
                const changed = !std.mem.eql(u8, old, screen);
                state.env.allocator.free(old);
                previous = screen;
                if (changed) last_change = nowMs();
            } else {
                previous = screen;
            }
            const now = nowMs();
            if (now - last_change >= 500) return state.env.allocator.dupe(u8, "{\"matched\":true}");
            if (now - start >= timeout_ms) return state.env.allocator.dupe(u8, "{\"matched\":false}");
            sleepMs(200);
        }
    }

    const wait_kind: scripting.WaitKind = if (std.mem.eql(u8, kind, "prompt"))
        .prompt
    else if (std.mem.eql(u8, kind, "text"))
        .text
    else if (std.mem.eql(u8, kind, "exit"))
        .exit
    else
        return state.fail("invalid_params", "kind must be prompt, text, exit or quiet");
    const match_text = state.stringArg("text");
    if (wait_kind == .text and (match_text == null or match_text.?.len == 0)) {
        return state.fail("invalid_params", "a text wait needs text");
    }
    const params = try scripting.waitParams(state.env.allocator, pane_id, .{
        .kind = wait_kind,
        .text = match_text,
        .timeout_ms = timeout_ms,
    });
    defer state.env.allocator.free(params);
    return state.daemonCall(&client, .@"pane.wait", params);
}

fn toolOpen(state: *Call) ![]u8 {
    var client = try state.daemon();
    defer client.deinit();
    const url = state.stringArg("url") orelse return state.fail("invalid_params", "davinci_open needs a url");
    const direction = state.stringArg("direction") orelse "right";
    if (agents.Direction.fromText(direction) == null) return state.fail("invalid_params", "direction must be left, right, up or down");
    const pane_prefix = state.stringArg("pane") orelse state.env.pane;
    if (pane_prefix) |prefix| {
        const pane_id = try state.resolvePane(&client, prefix);
        defer state.env.allocator.free(pane_id);
        const NewPane = struct { kind: []const u8, url: []const u8 };
        const Params = struct { pane_id: []const u8, direction: []const u8, new_pane: NewPane };
        const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{
            .pane_id = pane_id,
            .direction = direction,
            .new_pane = .{ .kind = "browser", .url = url },
        }, .{});
        defer state.env.allocator.free(params);
        return state.daemonCall(&client, .@"pane.split", params);
    }
    const NewPane = struct { kind: []const u8, url: []const u8 };
    const Params = struct { pane: NewPane };
    const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{
        .pane = .{ .kind = "browser", .url = url },
    }, .{});
    defer state.env.allocator.free(params);
    return state.daemonCall(&client, .@"window.create", params);
}

fn toolAgentSpawn(state: *Call) ![]u8 {
    const agent = state.stringArg("agent") orelse return state.fail("invalid_params", "davinci_agent_spawn needs an agent");
    const direction: ?[]const u8 = state.stringArg("direction");
    if (direction) |value| {
        if (agents.Direction.fromText(value) == null) {
            return state.fail("invalid_params", "direction must be left, right, up or down");
        }
    }
    const of = state.stringArg("of");

    var worktree_path: ?[]u8 = null;
    defer if (worktree_path) |path| state.env.allocator.free(path);
    if (state.valueArg("worktree")) |wt_value| {
        const wt = objectField(wt_value) orelse return state.fail("invalid_params", "worktree must be an object");
        const branch = stringField(wt, "branch") orelse return state.fail("invalid_params", "worktree needs a branch");
        const base = stringField(wt, "base");
        agents.configure(state.env.io, state.env.connector);
        var added = worktree.worktreeAdd(state.env.allocator, .{
            .branch = branch,
            .base = base,
            .of = of,
        }) catch {
            return state.fail(
                if (agents.lastErrorCode().len != 0) agents.lastErrorCode() else "error",
                if (agents.lastErrorMessage().len != 0) agents.lastErrorMessage() else "could not create the worktree",
            );
        };
        defer added.deinit(state.env.allocator);
        worktree_path = try state.env.allocator.dupe(u8, added.path);
    }

    agents.configure(state.env.io, state.env.connector);
    var spawned = agents.spawn(state.env.allocator, .{
        .name = agent,
        .task = state.stringArg("task"),
        .direction = direction,
        .of = of,
        .cwd = worktree_path,
        .title = state.stringArg("title"),
    }) catch {
        return state.fail(
            if (agents.lastErrorCode().len != 0) agents.lastErrorCode() else "error",
            if (agents.lastErrorMessage().len != 0) agents.lastErrorMessage() else "could not spawn the agent",
        );
    };
    defer spawned.deinit(state.env.allocator);
    state.recordCreatedPane(spawned.pane_id);

    const Out = struct {
        pane_id: []const u8,
        cwd: []const u8,
        command: []const u8,
        worktree: ?[]const u8 = null,
    };
    return std.json.Stringify.valueAlloc(state.env.allocator, Out{
        .pane_id = spawned.pane_id,
        .cwd = spawned.cwd,
        .command = spawned.command,
        .worktree = worktree_path,
    }, .{ .emit_null_optional_fields = false });
}

fn toolAgentMessage(state: *Call) ![]u8 {
    const pane = state.stringArg("pane") orelse return state.fail("invalid_params", "davinci_agent_message needs a pane");
    const text = state.stringArg("text") orelse return state.fail("invalid_params", "davinci_agent_message needs text");
    var resolved: ?[]u8 = null;
    defer if (resolved) |id| state.env.allocator.free(id);
    const target_pane: []const u8 = if (normalizePaneId(pane)) |_| pane else blk: {
        var client = try state.daemon();
        defer client.deinit();
        resolved = try state.resolvePane(&client, pane);
        break :blk resolved.?;
    };
    try state.requireInputConsent(target_pane);
    agents.configure(state.env.io, state.env.connector);
    var sent = agents.message(state.env.allocator, .{
        .pane = target_pane,
        .text = text,
        .wait = state.boolArg("wait") orelse false,
        .timeout_ms = state.intArg("timeout_ms") orelse 120_000,
    }) catch {
        return state.fail(
            if (agents.lastErrorCode().len != 0) agents.lastErrorCode() else "error",
            if (agents.lastErrorMessage().len != 0) agents.lastErrorMessage() else "could not message the pane",
        );
    };
    defer sent.deinit(state.env.allocator);
    const Out = struct { sent: bool, reply: ?[]const u8 = null };
    return std.json.Stringify.valueAlloc(state.env.allocator, Out{
        .sent = sent.sent,
        .reply = sent.reply,
    }, .{ .emit_null_optional_fields = false });
}

fn toolAgents(state: *Call) ![]u8 {
    agents.configure(state.env.io, state.env.connector);
    const panes = agents.list(state.env.allocator) catch {
        return state.fail(
            if (agents.lastErrorCode().len != 0) agents.lastErrorCode() else "error",
            if (agents.lastErrorMessage().len != 0) agents.lastErrorMessage() else "could not list agents",
        );
    };
    defer agents.freeAgentPanes(state.env.allocator, panes);
    const Out = struct { agents: []const agents.AgentPane };
    return std.json.Stringify.valueAlloc(state.env.allocator, Out{ .agents = panes }, .{ .emit_null_optional_fields = false });
}

fn toolWorktree(state: *Call) ![]u8 {
    const op = state.stringArg("op") orelse return state.fail("invalid_params", "davinci_worktree needs op");
    agents.configure(state.env.io, state.env.connector);
    if (std.mem.eql(u8, op, "add")) {
        const branch = state.stringArg("branch") orelse return state.fail("invalid_params", "worktree add needs a branch");
        var added = worktree.worktreeAdd(state.env.allocator, .{
            .branch = branch,
            .base = state.stringArg("base"),
            .path = state.stringArg("path"),
            .of = null,
        }) catch {
            return state.fail(
                if (agents.lastErrorCode().len != 0) agents.lastErrorCode() else "error",
                if (agents.lastErrorMessage().len != 0) agents.lastErrorMessage() else "could not add the worktree",
            );
        };
        defer added.deinit(state.env.allocator);
        const Out = struct { path: []const u8, branch: []const u8 };
        return std.json.Stringify.valueAlloc(state.env.allocator, Out{ .path = added.path, .branch = added.branch }, .{});
    }
    if (std.mem.eql(u8, op, "list")) {
        var repo: ?[]u8 = null;
        defer if (repo) |path| state.env.allocator.free(path);
        repo = agents.paneCwdFor(state.env.allocator, null) catch null;
        const list = worktree.worktreeList(state.env.allocator, repo orelse "") catch {
            return state.fail(
                if (agents.lastErrorCode().len != 0) agents.lastErrorCode() else "error",
                if (agents.lastErrorMessage().len != 0) agents.lastErrorMessage() else "could not list worktrees",
            );
        };
        defer worktree.freeWorktrees(state.env.allocator, list);
        const Item = struct { path: []const u8, branch: ?[]const u8 = null, head: ?[]const u8 = null };
        var items = try state.env.allocator.alloc(Item, list.len);
        defer state.env.allocator.free(items);
        for (list, 0..) |item, index| {
            items[index] = .{ .path = item.path, .branch = item.branch, .head = item.head };
        }
        const Out = struct { worktrees: []const Item };
        return std.json.Stringify.valueAlloc(state.env.allocator, Out{ .worktrees = items }, .{ .emit_null_optional_fields = false });
    }
    if (std.mem.eql(u8, op, "remove")) {
        const force = state.boolArg("force") orelse false;
        var target: ?[]const u8 = state.stringArg("path");
        var resolved: ?[]u8 = null;
        defer if (resolved) |path| state.env.allocator.free(path);
        if (target == null) {
            const branch = state.stringArg("branch") orelse return state.fail("invalid_params", "worktree remove needs a path or branch");
            var repo: ?[]u8 = null;
            defer if (repo) |path| state.env.allocator.free(path);
            repo = agents.paneCwdFor(state.env.allocator, null) catch null;
            const list = worktree.worktreeList(state.env.allocator, repo orelse "") catch {
                return state.fail("error", "could not list worktrees");
            };
            defer worktree.freeWorktrees(state.env.allocator, list);
            for (list) |item| {
                if (item.branch) |item_branch| {
                    if (std.mem.eql(u8, item_branch, branch)) {
                        resolved = try state.env.allocator.dupe(u8, item.path);
                        target = resolved;
                    }
                }
            }
            if (target == null) return state.fail("not_found", "no worktree or branch with that name");
        }
        worktree.worktreeRemove(state.env.allocator, target.?, force) catch {
            return state.fail(
                if (agents.lastErrorCode().len != 0) agents.lastErrorCode() else "error",
                if (agents.lastErrorMessage().len != 0) agents.lastErrorMessage() else "could not remove the worktree",
            );
        };
        const Out = struct { removed: bool, path: []const u8 };
        return std.json.Stringify.valueAlloc(state.env.allocator, Out{ .removed = true, .path = target.? }, .{});
    }
    return state.fail("invalid_params", "op must be add, list or remove");
}

fn toolFind(state: *Call) ![]u8 {
    const pane = state.stringArg("pane") orelse state.env.pane orelse return state.fail("invalid_params", "davinci_find needs a pane");
    const query = state.stringArg("query") orelse return state.fail("invalid_params", "davinci_find needs a query");
    var pane_id: []const u8 = pane;
    var owned: ?[]u8 = null;
    defer if (owned) |id| state.env.allocator.free(id);
    if (pane.len != 32) {
        if (state.daemon()) |client_value| {
            var client = client_value;
            defer client.deinit();
            owned = try state.resolvePane(&client, pane);
            pane_id = owned.?;
        } else |_| {}
    }
    const Params = struct { pane: []const u8, query: []const u8 };
    const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{ .pane = pane_id, .query = query }, .{});
    defer state.env.allocator.free(params);
    return state.appCall("ui.find", params);
}

fn toolImage(state: *Call) ![]u8 {
    const pane = state.stringArg("pane") orelse state.env.pane orelse return state.fail("invalid_params", "davinci_image needs a pane");
    var pane_id: []const u8 = pane;
    var owned: ?[]u8 = null;
    defer if (owned) |id| state.env.allocator.free(id);
    if (pane.len != 32) {
        if (state.daemon()) |client_value| {
            var client = client_value;
            defer client.deinit();
            owned = try state.resolvePane(&client, pane);
            pane_id = owned.?;
        } else |_| {}
    }
    const Params = struct { pane: []const u8 };
    const params = try std.json.Stringify.valueAlloc(state.env.allocator, Params{ .pane = pane_id }, .{});
    defer state.env.allocator.free(params);
    return state.appCall("pane.image", params);
}

fn nowMs() u64 {
    var time: std.c.timespec = undefined;
    if (std.c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn sleepMs(ms: u64) void {
    var fds = [_]std.c.pollfd{};
    _ = std.c.poll(&fds, 0, @intCast(ms));
}

// --- Tool schemas ---------------------------------------------------------

const Props = struct {
    a: std.mem.Allocator,
    map: std.json.ObjectMap = .empty,
    required: std.json.Array,

    fn init(a: std.mem.Allocator) Props {
        return .{ .a = a, .required = std.json.Array.init(a) };
    }

    fn add(self: *Props, name: []const u8, value: std.json.Value, required: bool) !void {
        try self.map.put(self.a, try self.a.dupe(u8, name), value);
        if (required) try self.required.append(.{ .string = try self.a.dupe(u8, name) });
    }

    fn finish(self: *Props) !std.json.Value {
        var object: std.json.ObjectMap = .empty;
        try object.put(self.a, "type", .{ .string = "object" });
        try object.put(self.a, "properties", .{ .object = self.map });
        if (self.required.items.len != 0) {
            try object.put(self.a, "required", .{ .array = self.required });
        }
        return .{ .object = object };
    }
};

fn typeValue(a: std.mem.Allocator, kind: []const u8, description: []const u8) !std.json.Value {
    var object: std.json.ObjectMap = .empty;
    try object.put(a, "type", .{ .string = kind });
    if (description.len != 0) try object.put(a, "description", .{ .string = try a.dupe(u8, description) });
    return .{ .object = object };
}

fn enumValue(a: std.mem.Allocator, description: []const u8, values: []const []const u8) !std.json.Value {
    var object: std.json.ObjectMap = .empty;
    try object.put(a, "type", .{ .string = "string" });
    if (description.len != 0) try object.put(a, "description", .{ .string = try a.dupe(u8, description) });
    var array: std.json.Array = .init(a);
    for (values) |value| try array.append(.{ .string = try a.dupe(u8, value) });
    try object.put(a, "enum", .{ .array = array });
    return .{ .object = object };
}

fn enumFromZig(comptime T: type) [@typeInfo(T).@"enum".field_names.len][]const u8 {
    const names = @typeInfo(T).@"enum".field_names;
    var list: [names.len][]const u8 = undefined;
    for (names, 0..) |name, index| list[index] = name;
    return list;
}

const direction_values = enumFromZig(agents.Direction);
const source_values = [_][]const u8{ "screen", "history" };
const wait_kind_values = [_][]const u8{ "prompt", "text", "exit", "quiet" };
const settings_op_values = [_][]const u8{ "schema", "get", "set", "undo" };
const pane_op_values = [_][]const u8{ "new", "split", "close", "focus", "undo" };
const worktree_op_values = [_][]const u8{ "add", "list", "remove" };

fn anyValue(a: std.mem.Allocator, description: []const u8) !std.json.Value {
    var object: std.json.ObjectMap = .empty;
    if (description.len != 0) try object.put(a, "description", .{ .string = try a.dupe(u8, description) });
    return .{ .object = object };
}

fn worktreeObjectValue(a: std.mem.Allocator, description: []const u8) !std.json.Value {
    var props = Props.init(a);
    try props.add("branch", try typeValue(a, "string", "Branch to create"), true);
    try props.add("base", try typeValue(a, "string", "Revision to start from"), false);
    var object: std.json.ObjectMap = .empty;
    try object.put(a, "type", .{ .string = "object" });
    try object.put(a, "description", .{ .string = try a.dupe(u8, description) });
    try object.put(a, "properties", .{ .object = props.map });
    try object.put(a, "required", .{ .array = props.required });
    return .{ .object = object };
}

/// Writes the MCP `tools/list` result object to `writer`.
pub fn writeToolsList(allocator: std.mem.Allocator, writer: *std.Io.Writer, catalog: Catalog) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var tools: std.json.Array = .init(a);

    const Entry = struct { name: []const u8, description: []const u8, schema: std.json.Value };
    var list: std.ArrayList(Entry) = .empty;

    {
        var props = Props.init(a);
        try list.append(a, .{ .name = "davinci_state", .description = "The window tree, panes, programs, focus and UI state", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("group", try typeValue(a, "string", "Filter by action group"), false);
        try props.add("query", try typeValue(a, "string", "Filter by text"), false);
        try list.append(a, .{ .name = "davinci_actions", .description = "List actions, with whether each can run now", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        if (catalog.action_ids.len != 0) {
            try props.add("action", try enumValue(a, "Action ID", catalog.action_ids), true);
        } else {
            try props.add("action", try typeValue(a, "string", "Action ID"), true);
        }
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix"), false);
        try props.add("params", try anyValue(a, "Action parameters"), false);
        try list.append(a, .{ .name = "davinci_do", .description = "Run an action exactly as its menu item does", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("op", try enumValue(a, "Operation", &settings_op_values), true);
        if (catalog.config_keys.len != 0) {
            try props.add("key", try enumValue(a, "Setting key", catalog.config_keys), false);
        } else {
            try props.add("key", try typeValue(a, "string", "Setting key"), false);
        }
        try props.add("value", try anyValue(a, "Value to set"), false);
        try list.append(a, .{ .name = "davinci_settings", .description = "Settings as data: schema, get, set or undo", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("op", try enumValue(a, "Operation", &pane_op_values), true);
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix (default: your own pane)"), false);
        try props.add("direction", try enumValue(a, "Split direction", &direction_values), false);
        try props.add("cwd", try typeValue(a, "string", "Working directory for the new pane"), false);
        try props.add("command", try typeValue(a, "string", "Command to run in the new pane"), false);
        try props.add("title", try typeValue(a, "string", "Window or tab title"), false);
        try list.append(a, .{ .name = "davinci_pane", .description = "The pane model: new, split, close, focus or undo", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix"), true);
        try props.add("text", try typeValue(a, "string", "Literal text to send"), false);
        try props.add("key", try typeValue(a, "string", "Key spelling such as Enter or C-c"), false);
        try props.add("submit", try typeValue(a, "boolean", "Send Enter after the text"), false);
        try list.append(a, .{ .name = "davinci_send", .description = "Terminal input; submit adds Enter", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix"), true);
        try props.add("source", try enumValue(a, "Text source", &source_values), false);
        try props.add("limit", try typeValue(a, "integer", "Maximum bytes"), false);
        try list.append(a, .{ .name = "davinci_read", .description = "Terminal text from the screen or history", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix"), true);
        try props.add("kind", try enumValue(a, "Condition to wait for", &wait_kind_values), true);
        try props.add("text", try typeValue(a, "string", "Text to wait for"), false);
        try props.add("timeout_ms", try typeValue(a, "integer", "Timeout in milliseconds"), false);
        try list.append(a, .{ .name = "davinci_wait", .description = "Wait for a prompt, text, exit or quiet output", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("url", try typeValue(a, "string", "URL to open"), true);
        try props.add("pane", try typeValue(a, "string", "Pane to open beside"), false);
        try props.add("direction", try enumValue(a, "Split direction", &direction_values), false);
        try list.append(a, .{ .name = "davinci_open", .description = "Open a browser pane", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        if (catalog.agent_names.len != 0) {
            try props.add("agent", try enumValue(a, "Agent to start", catalog.agent_names), true);
        } else {
            try props.add("agent", try typeValue(a, "string", "Agent to start"), true);
        }
        try props.add("task", try typeValue(a, "string", "Task text substituted for {task}"), false);
        try props.add("direction", try enumValue(a, "Split direction", &direction_values), false);
        try props.add("of", try typeValue(a, "string", "Pane to split beside"), false);
        try props.add("worktree", try worktreeObjectValue(a, "Create a worktree first"), false);
        try props.add("title", try typeValue(a, "string", "Window or tab title"), false);
        try list.append(a, .{ .name = "davinci_agent_spawn", .description = "Start an agent in a pane, optionally in a new worktree", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix"), true);
        try props.add("text", try typeValue(a, "string", "Message text"), true);
        try props.add("wait", try typeValue(a, "boolean", "Wait for a quiet reply"), false);
        try props.add("timeout_ms", try typeValue(a, "integer", "Timeout in milliseconds"), false);
        try list.append(a, .{ .name = "davinci_agent_message", .description = "Type a message to another agent and optionally return its reply", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try list.append(a, .{ .name = "davinci_agents", .description = "The agents running in panes", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("op", try enumValue(a, "Operation", &worktree_op_values), true);
        try props.add("branch", try typeValue(a, "string", "Branch name"), false);
        try props.add("base", try typeValue(a, "string", "Revision to start from"), false);
        try props.add("path", try typeValue(a, "string", "Worktree path"), false);
        try props.add("force", try typeValue(a, "boolean", "Remove even when dirty"), false);
        try list.append(a, .{ .name = "davinci_worktree", .description = "Git worktrees: add, list or remove", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix"), true);
        try props.add("query", try typeValue(a, "string", "Text to find"), true);
        try list.append(a, .{ .name = "davinci_find", .description = "Find text in a pane", .schema = try props.finish() });
    }
    {
        var props = Props.init(a);
        try props.add("pane", try typeValue(a, "string", "Target pane ID or prefix"), true);
        try list.append(a, .{ .name = "davinci_image", .description = "A pane rendered as an image", .schema = try props.finish() });
    }

    for (list.items) |tool| {
        var object: std.json.ObjectMap = .empty;
        try object.put(a, "name", .{ .string = try a.dupe(u8, tool.name) });
        try object.put(a, "description", .{ .string = try a.dupe(u8, tool.description) });
        try object.put(a, "inputSchema", tool.schema);
        try tools.append(.{ .object = object });
    }

    var root: std.json.ObjectMap = .empty;
    try root.put(a, "tools", .{ .array = tools });
    try std.json.Stringify.value(std.json.Value{ .object = root }, .{}, writer);
}

pub const Tool = struct {
    name: []const u8,
    description: []const u8,
    input_schema: []const u8,
};

/// Skeleton API: returns the tool table with generated schemas (no app).
pub fn definitions(allocator: std.mem.Allocator) ![]Tool {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try writeToolsList(allocator, &out.writer, .{});
    const parsed = try parseJson(allocator, out.written());
    defer parsed.deinit();
    const root = objectField(parsed.value) orelse return error.Protocol;
    const tools_value = root.get("tools") orelse return error.Protocol;
    if (tools_value != .array) return error.Protocol;
    const tools = try allocator.alloc(Tool, tools_value.array.items.len);
    errdefer allocator.free(tools);
    var count: usize = 0;
    errdefer {
        for (tools[0..count]) |tool| {
            allocator.free(tool.name);
            allocator.free(tool.description);
            allocator.free(tool.input_schema);
        }
    }
    for (tools_value.array.items) |item| {
        const object = objectField(item) orelse continue;
        const name = stringField(object, "name") orelse continue;
        const description = stringField(object, "description") orelse "";
        const schema = object.get("inputSchema") orelse continue;
        const schema_json = try std.json.Stringify.valueAlloc(allocator, schema, .{});
        errdefer allocator.free(schema_json);
        tools[count] = .{
            .name = try allocator.dupe(u8, name),
            .description = try allocator.dupe(u8, description),
            .input_schema = schema_json,
        };
        count += 1;
    }
    return tools[0..count];
}

const testing = std.testing;

test "tools list has the documented tools and enum schemas" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const actions = [_][]const u8{ "split-right", "increase-font-size" };
    const keys = [_][]const u8{ "appearance", "pane.spacing" };
    const names = [_][]const u8{ "claude", "codex" };
    try writeToolsList(testing.allocator, &out.writer, .{
        .action_ids = &actions,
        .config_keys = &keys,
        .agent_names = &names,
    });
    const parsed = try parseJson(testing.allocator, out.written());
    defer parsed.deinit();
    const root = objectField(parsed.value).?;
    const tools = root.get("tools").?.array.items;
    try testing.expectEqual(@as(usize, 15), tools.len);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"davinci_settings\"") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"davinci_pane\"") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"split-right\"") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"pane.spacing\"") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"claude\"") != null);
}

test "call without an app reports a readable error result" {
    const result = call(.{
        .allocator = testing.allocator,
        .io = testing.io,
    }, "davinci_actions", "{}");
    defer testing.allocator.free(result.json);
    try testing.expect(result.is_error);
    try testing.expect(std.mem.indexOf(u8, result.json, "app_not_running") != null);
}

test "call rejects unknown tools and bad arguments" {
    const unknown = call(.{ .allocator = testing.allocator, .io = testing.io }, "nope", "{}");
    defer testing.allocator.free(unknown.json);
    try testing.expect(unknown.is_error);
    try testing.expect(std.mem.indexOf(u8, unknown.json, "unknown_tool") != null);

    const bad = call(.{ .allocator = testing.allocator, .io = testing.io }, "davinci_state", "[]");
    defer testing.allocator.free(bad.json);
    try testing.expect(bad.is_error);
}
