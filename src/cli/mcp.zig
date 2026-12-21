//! `davinci mcp` (P19.5): an MCP server over stdio.
//!
//! Newline-delimited JSON-RPC 2.0 on stdin/stdout. No network listener. Tools
//! call the daemon, the app endpoint, agents and worktrees through the same
//! modules the CLI uses.

const std = @import("std");
const connection = @import("connection.zig");
const app_endpoint = @import("app-endpoint.zig");
const mcp_tools = @import("mcp-tools.zig");
const agents = @import("agents.zig");
const agent_commands = @import("agent-commands.zig");
const version = @import("version.zig");

// The Quick rules section of skills/davinci/SKILL.md, compiled into the binary.
// A test checks it still matches the skill file.
const quick_rules_text =
    \\- Prefer the daVinci MCP tools. Use the `davinci` CLI when MCP is not configured.
    \\- You are running in a pane: `DAVINCI_PANE` is your own pane ID.
    \\- Call `davinci_state` before acting, and read it again after changes.
    \\- `davinci_pane` with `op: "split"` and no pane splits your own pane; `davinci_open` opens beside you.
    \\- Never type into a pane you did not create without the person's go-ahead.
    \\- Check a pane's program before sending input (`davinci_state` or `davinci pane info`).
    \\- Message another agent with `davinci_agent_message`; it prefixes `[from name pane]`.
    \\- Prefer a worktree for helper agents (`davinci_worktree` or `--worktree`).
    \\- Close only what you opened. Branches and dirty worktrees are never deleted silently.
    \\- Every action is visible to the person. Say what you are about to do in one line.
;

pub const newest_protocol_version = "2025-06-18";
const supported_protocol_versions = [_][]const u8{ "2024-11-05", "2025-03-26", "2025-06-18" };

pub const Options = struct {
    io: std.Io,
    connector: ?connection.Connector = null,
    /// A ready app connection for tests. Null connects when the app runs.
    app: ?*app_endpoint.AppConnection = null,
    pane: ?[]const u8 = null,
};

/// The MCP `instructions`: the Quick rules section of the skill.
pub fn quickRules() []const u8 {
    return quick_rules_text;
}

fn chooseProtocolVersion(client_version: ?[]const u8) []const u8 {
    if (client_version) |wanted| {
        for (supported_protocol_versions) |supported| {
            if (std.mem.eql(u8, supported, wanted)) return supported;
        }
    }
    return newest_protocol_version;
}

/// Skeleton entry point: serves MCP over stdio using the given output writer.
pub fn run(allocator: std.mem.Allocator, args: []const []const u8, out: *std.Io.Writer) !void {
    for (args) |token| {
        if (!std.mem.eql(u8, token, "--json")) return error.Usage;
    }
    const configured = std.Io.Threaded.global_single_threaded.io();
    var in_buffer: [16 * 1024]u8 = undefined;
    var in_reader = std.Io.File.stdin().readerStreaming(configured, &in_buffer);
    serve(allocator, &in_reader.interface, out, .{ .io = configured });
}

/// Runs the stdio server until stdin closes.
pub fn runWith(allocator: std.mem.Allocator, options: Options) u8 {
    var in_buffer: [16 * 1024]u8 = undefined;
    var in_reader = std.Io.File.stdin().readerStreaming(options.io, &in_buffer);
    var out_buffer: [16 * 1024]u8 = undefined;
    var out_writer = std.Io.File.stdout().writerStreaming(options.io, &out_buffer);
    defer out_writer.interface.flush() catch {};
    serve(allocator, &in_reader.interface, &out_writer.interface, options);
    return 0;
}

pub fn serve(
    allocator: std.mem.Allocator,
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    options: Options,
) void {
    agents.configure(options.io, options.connector);
    var owned_app: ?app_endpoint.AppConnection = null;
    defer if (owned_app) |*conn| conn.deinit();

    while (true) {
        const line = (reader.takeDelimiter('\n') catch break) orelse break;
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len == 0) continue;
        handleLine(allocator, trimmed, writer, options, &owned_app) catch {};
        writer.flush() catch {};
    }
}

fn appPointer(options: Options, owned: *?app_endpoint.AppConnection) ?*app_endpoint.AppConnection {
    if (options.app) |provided| return provided;
    if (owned.* == null) {
        owned.* = app_endpoint.connectAs(std.heap.page_allocator, .mcp, null, options.pane) catch null;
        if (owned.* == null) return null;
    }
    return &owned.*.?;
}

fn handleLine(
    allocator: std.mem.Allocator,
    line: []const u8,
    writer: *std.Io.Writer,
    options: Options,
    owned_app: *?app_endpoint.AppConnection,
) !void {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, line, .{ .parse_numbers = false }) catch {
        try writeRpcError(allocator, writer, "null", -32700, "Parse error");
        return;
    };
    defer parsed.deinit();
    const object = switch (parsed.value) {
        .object => |value| value,
        else => {
            try writeRpcError(allocator, writer, "null", -32600, "Invalid Request");
            return;
        },
    };

    const id_value = object.get("id");
    const id_json = if (id_value) |value|
        try std.json.Stringify.valueAlloc(allocator, value, .{})
    else
        null;
    defer if (id_json) |text| allocator.free(text);

    const method_value = object.get("method") orelse {
        if (id_json) |id| try writeRpcError(allocator, writer, id, -32600, "Invalid Request");
        return;
    };
    if (method_value != .string) {
        if (id_json) |id| try writeRpcError(allocator, writer, id, -32600, "Invalid Request");
        return;
    }
    const method = method_value.string;
    const params = if (object.get("params")) |value| value else std.json.Value{ .object = .empty };

    if (std.mem.eql(u8, method, "notifications/initialized") or
        std.mem.eql(u8, method, "notifications/cancelled"))
    {
        return;
    }

    const id = id_json orelse {
        // Other notifications need no reply.
        return;
    };

    if (std.mem.eql(u8, method, "initialize")) {
        const client_version = switch (params) {
            .object => |p| blk: {
                const value = p.get("protocolVersion") orelse break :blk null;
                break :blk if (value == .string) value.string else null;
            },
            else => null,
        };
        const result = try initializeResult(allocator, client_version);
        defer allocator.free(result);
        try writeRpcResult(allocator, writer, id, result);
        return;
    }

    if (std.mem.eql(u8, method, "ping")) {
        try writeRpcResult(allocator, writer, id, "{}");
        return;
    }

    if (std.mem.eql(u8, method, "tools/list")) {
        const app = appPointer(options, owned_app);
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const catalog = try gatherCatalog(arena.allocator(), app, options);
        var result_writer: std.Io.Writer.Allocating = .init(allocator);
        defer result_writer.deinit();
        try mcp_tools.writeToolsList(allocator, &result_writer.writer, catalog);
        try writeRpcResult(allocator, writer, id, result_writer.written());
        return;
    }

    if (std.mem.eql(u8, method, "tools/call")) {
        const params_object = switch (params) {
            .object => |value| value,
            else => {
                try writeRpcError(allocator, writer, id, -32602, "Invalid params");
                return;
            },
        };
        const name_value = params_object.get("name") orelse {
            try writeRpcError(allocator, writer, id, -32602, "Invalid params");
            return;
        };
        if (name_value != .string) {
            try writeRpcError(allocator, writer, id, -32602, "Invalid params");
            return;
        }
        const arguments_json = if (params_object.get("arguments")) |value|
            try std.json.Stringify.valueAlloc(allocator, value, .{})
        else
            try allocator.dupe(u8, "{}");
        defer allocator.free(arguments_json);

        const app = appPointer(options, owned_app);
        const outcome = mcp_tools.call(.{
            .allocator = allocator,
            .io = options.io,
            .connector = options.connector,
            .app = app,
            .pane = options.pane,
        }, name_value.string, arguments_json);
        defer allocator.free(outcome.json);
        const result = try toolCallResult(allocator, outcome);
        defer allocator.free(result);
        try writeRpcResult(allocator, writer, id, result);
        return;
    }

    try writeRpcError(allocator, writer, id, -32601, "Method not found");
}

fn initializeResult(allocator: std.mem.Allocator, client_version: ?[]const u8) ![]u8 {
    const Result = struct {
        protocolVersion: []const u8,
        capabilities: struct { tools: struct {} },
        serverInfo: struct { name: []const u8, version: []const u8 },
        instructions: []const u8,
    };
    return std.json.Stringify.valueAlloc(allocator, Result{
        .protocolVersion = chooseProtocolVersion(client_version),
        .capabilities = .{ .tools = .{} },
        .serverInfo = .{ .name = "davinci", .version = version.version },
        .instructions = quickRules(),
    }, .{});
}

fn gatherCatalog(
    arena: std.mem.Allocator,
    app: ?*app_endpoint.AppConnection,
    options: Options,
) !mcp_tools.Catalog {
    var action_ids: std.ArrayList([]const u8) = .empty;
    var config_keys: std.ArrayList([]const u8) = .empty;
    var agent_names: std.ArrayList([]const u8) = .empty;

    if (app) |conn| {
        if (conn.call("actions.list", "{}")) |result| {
            defer conn.allocator.free(result);
            if (std.json.parseFromSlice(std.json.Value, arena, result, .{ .parse_numbers = false })) |parsed| {
                if (parsed.value == .object) {
                    if (parsed.value.object.get("actions")) |actions| {
                        if (actions == .array) {
                            for (actions.array.items) |entry| {
                                if (entry != .object) continue;
                                if (entry.object.get("id")) |id| {
                                    if (id == .string) try action_ids.append(arena, id.string);
                                }
                            }
                        }
                    }
                }
            } else |_| {}
        } else |_| {}

        if (conn.call("config.schema", "{}")) |result| {
            defer conn.allocator.free(result);
            if (std.json.parseFromSlice(std.json.Value, arena, result, .{ .parse_numbers = false })) |parsed| {
                if (parsed.value == .object) {
                    if (parsed.value.object.get("keys")) |keys| {
                        if (keys == .array) {
                            for (keys.array.items) |entry| {
                                if (entry != .object) continue;
                                if (entry.object.get("key")) |key| {
                                    if (key == .string) try config_keys.append(arena, key.string);
                                }
                            }
                        }
                    }
                }
            } else |_| {}
        } else |_| {}
    }

    if (config_keys.items.len == 0) {
        if (std.json.parseFromSlice(std.json.Value, arena, agent_commands.embedded_schema_json, .{ .parse_numbers = false })) |parsed| {
            if (parsed.value == .array) {
                for (parsed.value.array.items) |entry| {
                    if (entry != .object) continue;
                    if (entry.object.get("key")) |key| {
                        if (key == .string) try config_keys.append(arena, key.string);
                    }
                }
            }
        } else |_| {}
    }

    agents.configure(options.io, options.connector);
    if (agents.agentNames(arena)) |names| {
        for (names) |name| try agent_names.append(arena, name);
    } else |_| {}

    return .{
        .action_ids = action_ids.items,
        .config_keys = config_keys.items,
        .agent_names = agent_names.items,
    };
}

fn toolCallResult(allocator: std.mem.Allocator, outcome: mcp_tools.ToolResult) ![]u8 {
    if (!outcome.is_error) {
        const quoted = try std.json.Stringify.valueAlloc(allocator, outcome.json, .{});
        defer allocator.free(quoted);
        return std.fmt.allocPrint(
            allocator,
            "{{\"content\":[{{\"type\":\"text\",\"text\":{s}}}],\"structuredContent\":{s}}}",
            .{ quoted, outcome.json },
        );
    }

    var code: []const u8 = "error";
    var text: []const u8 = "the call failed";
    if (std.json.parseFromSlice(std.json.Value, allocator, outcome.json, .{ .parse_numbers = false })) |parsed| {
        defer parsed.deinit();
        if (parsed.value == .object) {
            if (parsed.value.object.get("error")) |error_value| {
                if (error_value == .object) {
                    if (error_value.object.get("code")) |value| {
                        if (value == .string) code = value.string;
                    }
                    if (error_value.object.get("message")) |value| {
                        if (value == .string) text = value.string;
                    }
                }
            }
        }
    } else |_| {}

    const message = try std.fmt.allocPrint(allocator, "error: {s}: {s}", .{ code, text });
    defer allocator.free(message);
    const quoted = try std.json.Stringify.valueAlloc(allocator, message, .{});
    defer allocator.free(quoted);
    return std.fmt.allocPrint(
        allocator,
        "{{\"content\":[{{\"type\":\"text\",\"text\":{s}}}],\"structuredContent\":{s},\"isError\":true}}",
        .{ quoted, outcome.json },
    );
}

fn writeRpcResult(allocator: std.mem.Allocator, writer: *std.Io.Writer, id_json: []const u8, result_json: []const u8) !void {
    const line = try std.fmt.allocPrint(
        allocator,
        "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}\n",
        .{ id_json, result_json },
    );
    defer allocator.free(line);
    try writer.writeAll(line);
}

fn writeRpcError(allocator: std.mem.Allocator, writer: *std.Io.Writer, id_json: []const u8, code: i32, text: []const u8) !void {
    const quoted = try std.json.Stringify.valueAlloc(allocator, text, .{});
    defer allocator.free(quoted);
    const line = try std.fmt.allocPrint(
        allocator,
        "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":{d},\"message\":{s}}}}}\n",
        .{ id_json, code, quoted },
    );
    defer allocator.free(line);
    try writer.writeAll(line);
}

const testing = std.testing;

test "quick rules are short and match the skill file" {
    const rules = quickRules();
    try testing.expect(rules.len != 0);
    try testing.expect(std.mem.indexOf(u8, rules, "DAVINCI_PANE") != null);
    try testing.expect(std.mem.indexOf(u8, rules, "MCP") != null);
    const line_count = std.mem.count(u8, rules, "\n") + 1;
    try testing.expect(line_count <= 15);

    const skill = try std.Io.Dir.cwd().readFileAlloc(testing.io, "skills/davinci/SKILL.md", testing.allocator, .limited(64 * 1024));
    defer testing.allocator.free(skill);
    const marker = "## Quick rules";
    const start = std.mem.indexOf(u8, skill, marker).? + marker.len;
    const rest = skill[start..];
    const end = std.mem.indexOf(u8, rest, "\n## ").?;
    try testing.expectEqualStrings(rules, std.mem.trim(u8, rest[0..end], " \n\r\t"));
}

test "initialize answers with a supported protocol version and instructions" {
    var in: std.Io.Reader = .fixed(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\"}}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n" ++
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n",
    );
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    serve(testing.allocator, &in, &out.writer, .{ .io = testing.io });
    const lines = std.mem.trim(u8, out.written(), "\n");
    var split = std.mem.splitScalar(u8, lines, '\n');
    const first = split.next().?;
    const second = split.next().?;
    try testing.expect(std.mem.indexOf(u8, first, "\"protocolVersion\":\"2024-11-05\"") != null);
    try testing.expect(std.mem.indexOf(u8, first, "\"name\":\"davinci\"") != null);
    try testing.expect(std.mem.indexOf(u8, first, "DAVINCI_PANE") != null);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}", second);
    try testing.expect(split.next() == null);
}

test "unknown method is a json-rpc error and tools/call failure is a result" {
    var in: std.Io.Reader = .fixed(
        "{\"jsonrpc\":\"2.0\",\"id\":\"a\",\"method\":\"nope\"}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"davinci_actions\",\"arguments\":{}}}\n" ++
            "not json\n",
    );
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    serve(testing.allocator, &in, &out.writer, .{ .io = testing.io });
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"code\":-32601") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"isError\":true") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\"code\":-32700") != null);
}
