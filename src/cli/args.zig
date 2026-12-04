//! Command-line parsing for `davinci`. Pure: no I/O and no daemon access.

const std = @import("std");
const protocol = @import("protocol");
const key = @import("key.zig");
const scripting = @import("scripting.zig");

pub const Direction = enum {
    left,
    right,
    up,
    down,

    pub fn fromText(text: []const u8) ?Direction {
        return std.meta.stringToEnum(Direction, text);
    }
};

pub const Target = enum { pane, tab, window };

pub const NewOptions = struct {
    title: ?[]const u8 = null,
    tab_title: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
};

pub const SendOptions = struct {
    pane: []const u8,
    text: ?[]const u8 = null,
    key: ?[]const u8 = null,
};

pub const ReadOptions = struct {
    pane: []const u8,
    source: scripting.Source = .screen,
    limit_bytes: ?u32 = null,
};

pub const WaitOptions = struct {
    pane: []const u8,
    kind: scripting.WaitKind,
    text: ?[]const u8 = null,
    timeout_ms: u32 = scripting.default_wait_timeout_ms,
};

pub const DoctorOptions = struct {
    bundle: ?[]const u8 = null,
};

pub const Command = union(enum) {
    help,
    new: NewOptions,
    ls,
    attach: struct { pane: []const u8 },
    split: struct { pane: []const u8, direction: Direction },
    close: struct { id: []const u8, target: Target },
    undo: struct { closed_id: ?[]const u8 },
    open: struct { url: []const u8, title: ?[]const u8 = null },
    send: SendOptions,
    read: ReadOptions,
    wait: WaitOptions,
    status,
    stop,
    doctor: DoctorOptions,
};

pub const Parsed = struct {
    command: Command,
    json: bool = false,
};

pub const ParseError = error{
    UnknownCommand,
    UnknownOption,
    MissingValue,
    MissingArgument,
    UnexpectedArgument,
    InvalidDirection,
    InvalidId,
    InvalidUrl,
    InvalidValue,
    MissingWaitCondition,
};

pub fn message(err: ParseError) []const u8 {
    return switch (err) {
        error.UnknownCommand => "unknown command",
        error.UnknownOption => "unknown option",
        error.MissingValue => "option needs a value",
        error.MissingArgument => "missing argument",
        error.UnexpectedArgument => "unexpected argument",
        error.InvalidDirection => "direction must be left, right, up or down",
        error.InvalidId => "an ID is 1 to 32 hexadecimal digits",
        error.InvalidUrl => "invalid URL",
        error.InvalidValue => "value is invalid for this option",
        error.MissingWaitCondition => "wait needs --exit, --text or --prompt",
    };
}

/// `args` includes argv[0].
pub fn parse(args: []const []const u8) ParseError!Parsed {
    var json = false;
    var index: usize = if (args.len == 0) 0 else 1;

    var name: ?[]const u8 = null;
    while (index < args.len) : (index += 1) {
        const token = args[index];
        if (std.mem.eql(u8, token, "--json")) {
            json = true;
            continue;
        }
        if (std.mem.eql(u8, token, "--help") or std.mem.eql(u8, token, "-h") or std.mem.eql(u8, token, "help")) {
            return .{ .command = .help, .json = json };
        }
        if (std.mem.startsWith(u8, token, "-")) return error.UnknownOption;
        name = token;
        index += 1;
        break;
    }

    const command = name orelse return .{ .command = .help, .json = json };
    var cursor: Cursor = .{ .args = args, .index = index };

    if (std.mem.eql(u8, command, "new")) {
        var options: NewOptions = .{};
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--title")) {
                options.title = try cursor.value();
            } else if (std.mem.eql(u8, token, "--tab-title")) {
                options.tab_title = try cursor.value();
            } else if (std.mem.eql(u8, token, "--cwd")) {
                options.cwd = try cursor.value();
            } else return error.UnknownOption;
        }
        if (options.title) |title| try validText(title, protocol.limits.title_max);
        if (options.tab_title) |title| try validText(title, protocol.limits.title_max);
        if (options.cwd) |cwd| try validText(cwd, protocol.limits.path_max);
        return .{ .command = .{ .new = options }, .json = json };
    }

    if (std.mem.eql(u8, command, "ls")) {
        try onlyJson(&cursor, &json);
        return .{ .command = .ls, .json = json };
    }

    if (std.mem.eql(u8, command, "status")) {
        try onlyJson(&cursor, &json);
        return .{ .command = .status, .json = json };
    }

    if (std.mem.eql(u8, command, "stop")) {
        try onlyJson(&cursor, &json);
        return .{ .command = .stop, .json = json };
    }

    if (std.mem.eql(u8, command, "doctor")) {
        var options: DoctorOptions = .{};
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--bundle")) {
                options.bundle = try cursor.value();
            } else return error.UnknownOption;
        }
        if (options.bundle) |bundle| try validText(bundle, protocol.limits.path_max);
        return .{ .command = .{ .doctor = options }, .json = json };
    }

    if (std.mem.eql(u8, command, "attach")) {
        var pane: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        return .{ .command = .{ .attach = .{ .pane = target } }, .json = json };
    }

    if (std.mem.eql(u8, command, "split")) {
        var pane: ?[]const u8 = null;
        var direction: Direction = .right;
        var saw_direction = false;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--left")) {
                direction = .left;
                saw_direction = true;
            } else if (std.mem.eql(u8, token, "--right")) {
                direction = .right;
                saw_direction = true;
            } else if (std.mem.eql(u8, token, "--up")) {
                direction = .up;
                saw_direction = true;
            } else if (std.mem.eql(u8, token, "--down")) {
                direction = .down;
                saw_direction = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else if (!saw_direction) {
                direction = Direction.fromText(token) orelse return error.InvalidDirection;
                saw_direction = true;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        return .{ .command = .{ .split = .{ .pane = target, .direction = direction } }, .json = json };
    }

    if (std.mem.eql(u8, command, "close")) {
        var id: ?[]const u8 = null;
        var target: Target = .pane;
        var saw_target = false;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--pane") or
                std.mem.eql(u8, token, "--tab") or
                std.mem.eql(u8, token, "--window"))
            {
                const next: Target = if (token[2] == 'p') .pane else if (token[2] == 't') .tab else .window;
                if (saw_target and target != next) return error.InvalidValue;
                target = next;
                saw_target = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (id == null) {
                id = token;
            } else return error.UnexpectedArgument;
        }
        const value = id orelse return error.MissingArgument;
        try validIdPrefix(value);
        return .{ .command = .{ .close = .{ .id = value, .target = target } }, .json = json };
    }

    if (std.mem.eql(u8, command, "undo")) {
        var closed_id: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (closed_id == null) {
                closed_id = token;
            } else return error.UnexpectedArgument;
        }
        if (closed_id) |id| {
            if (id.len != 32) return error.InvalidId;
            try validIdPrefix(id);
        }
        return .{ .command = .{ .undo = .{ .closed_id = closed_id } }, .json = json };
    }

    if (std.mem.eql(u8, command, "open")) {
        var url: ?[]const u8 = null;
        var title: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--title")) {
                title = try cursor.value();
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (url == null) {
                url = token;
            } else return error.UnexpectedArgument;
        }
        const value = url orelse return error.MissingArgument;
        try validText(value, protocol.limits.url_max);
        if (value.len == 0 or std.mem.indexOf(u8, value, "://") == null and value[0] != '/')
            return error.InvalidUrl;
        if (title) |text| try validText(text, protocol.limits.title_max);
        return .{ .command = .{ .open = .{ .url = value, .title = title } }, .json = json };
    }

    if (std.mem.eql(u8, command, "send")) {
        var pane: ?[]const u8 = null;
        var text: ?[]const u8 = null;
        var key_spec: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--key")) {
                key_spec = try cursor.value();
            } else if (std.mem.eql(u8, token, "--text")) {
                text = try cursor.value();
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else if (text == null and key_spec == null) {
                text = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        if ((text == null) == (key_spec == null)) return error.InvalidValue;
        if (text) |value| try validText(value, protocol.limits.control_json_max);
        if (key_spec) |value| {
            _ = key.parse(value) catch return error.InvalidValue;
        }
        return .{ .command = .{ .send = .{ .pane = target, .text = text, .key = key_spec } }, .json = json };
    }

    if (std.mem.eql(u8, command, "read")) {
        var pane: ?[]const u8 = null;
        var source: scripting.Source = .screen;
        var saw_source = false;
        var limit: ?u32 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--screen") or std.mem.eql(u8, token, "--history")) {
                const next: scripting.Source = if (std.mem.eql(u8, token, "--screen")) .screen else .history;
                if (saw_source and source != next) return error.InvalidValue;
                source = next;
                saw_source = true;
            } else if (std.mem.eql(u8, token, "--limit")) {
                limit = try parseU32(try cursor.value());
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        return .{ .command = .{ .read = .{
            .pane = target,
            .source = source,
            .limit_bytes = limit,
        } }, .json = json };
    }

    if (std.mem.eql(u8, command, "wait")) {
        var pane: ?[]const u8 = null;
        var kind: ?scripting.WaitKind = null;
        var text: ?[]const u8 = null;
        var timeout: u32 = scripting.default_wait_timeout_ms;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--exit") or std.mem.eql(u8, token, "--prompt")) {
                const next: scripting.WaitKind = if (std.mem.eql(u8, token, "--exit")) .exit else .prompt;
                if (kind != null and kind.? != next) return error.InvalidValue;
                kind = next;
            } else if (std.mem.eql(u8, token, "--text")) {
                if (kind != null and kind.? != .text) return error.InvalidValue;
                kind = .text;
                text = try cursor.value();
            } else if (std.mem.eql(u8, token, "--timeout")) {
                timeout = try parseU32(try cursor.value());
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        const wait_kind = kind orelse return error.MissingWaitCondition;
        if (wait_kind == .text and (text == null or text.?.len == 0)) return error.InvalidValue;
        return .{ .command = .{ .wait = .{
            .pane = target,
            .kind = wait_kind,
            .text = text,
            .timeout_ms = timeout,
        } }, .json = json };
    }

    return error.UnknownCommand;
}

const Cursor = struct {
    args: []const []const u8,
    index: usize,

    fn next(self: *Cursor) ?[]const u8 {
        if (self.index >= self.args.len) return null;
        defer self.index += 1;
        return self.args[self.index];
    }

    fn value(self: *Cursor) ParseError![]const u8 {
        return self.next() orelse error.MissingValue;
    }
};

fn onlyJson(cursor: *Cursor, json: *bool) ParseError!void {
    while (cursor.next()) |token| {
        if (std.mem.eql(u8, token, "--json")) {
            json.* = true;
        } else if (std.mem.startsWith(u8, token, "-")) {
            return error.UnknownOption;
        } else return error.UnexpectedArgument;
    }
}

fn validText(text: []const u8, max: usize) ParseError!void {
    if (text.len > max or std.mem.indexOfScalar(u8, text, 0) != null) return error.InvalidValue;
}

fn parseU32(text: []const u8) ParseError!u32 {
    if (text.len == 0) return error.InvalidValue;
    return std.fmt.parseInt(u32, text, 10) catch error.InvalidValue;
}

fn validIdPrefix(text: []const u8) ParseError!void {
    if (text.len == 0 or text.len > 32) return error.InvalidId;
    for (text) |byte| {
        if (!std.ascii.isHex(byte)) return error.InvalidId;
    }
}

const testing = std.testing;

fn parseArgs(comptime args: []const []const u8) ParseError!Parsed {
    return parse(args);
}

test "bare invocation and help" {
    try testing.expect((try parseArgs(&.{"davinci"})).command == .help);
    try testing.expect((try parseArgs(&.{ "davinci", "help" })).command == .help);
    try testing.expect((try parseArgs(&.{ "davinci", "--help" })).command == .help);
    try testing.expect((try parseArgs(&.{ "davinci", "-h" })).command == .help);
}

test "json is accepted before and after the command" {
    const before = try parseArgs(&.{ "davinci", "--json", "ls" });
    try testing.expect(before.json);
    const after = try parseArgs(&.{ "davinci", "ls", "--json" });
    try testing.expect(after.json);
    try testing.expect(after.command == .ls);
}

test "new parses optional values" {
    const parsed = try parseArgs(&.{ "davinci", "new", "--title", "work", "--tab-title", "shell", "--cwd", "/tmp", "--json" });
    try testing.expect(parsed.json);
    try testing.expectEqualStrings("work", parsed.command.new.title.?);
    try testing.expectEqualStrings("shell", parsed.command.new.tab_title.?);
    try testing.expectEqualStrings("/tmp", parsed.command.new.cwd.?);
}

test "split accepts a positional or flag direction" {
    const positional = try parseArgs(&.{ "davinci", "split", "abc", "down" });
    try testing.expectEqual(Direction.down, positional.command.split.direction);
    const flag = try parseArgs(&.{ "davinci", "split", "--up", "abc" });
    try testing.expectEqual(Direction.up, flag.command.split.direction);
    try testing.expectEqualStrings("abc", flag.command.split.pane);
    const default = try parseArgs(&.{ "davinci", "split", "abc" });
    try testing.expectEqual(Direction.right, default.command.split.direction);
}

test "close target defaults to pane and conflict is a usage error" {
    const pane = try parseArgs(&.{ "davinci", "close", "abc" });
    try testing.expectEqual(Target.pane, pane.command.close.target);
    const window = try parseArgs(&.{ "davinci", "close", "--window", "abc" });
    try testing.expectEqual(Target.window, window.command.close.target);
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "close", "--tab", "--window", "abc" }));
}

test "undo accepts no id or one full id" {
    const none = try parseArgs(&.{ "davinci", "undo" });
    try testing.expect(none.command.undo.closed_id == null);
    const full = "00000000000000000000000000000001";
    const one = try parseArgs(&.{ "davinci", "undo", full });
    try testing.expectEqualStrings(full, one.command.undo.closed_id.?);
    try testing.expectError(error.InvalidId, parseArgs(&.{ "davinci", "undo", "abc" }));
}

test "doctor selects a bundle without connecting" {
    const default = try parseArgs(&.{ "davinci", "doctor" });
    try testing.expect(default.command.doctor.bundle == null);
    const explicit = try parseArgs(&.{ "davinci", "doctor", "--bundle", "/Applications/daVinci.app", "--json" });
    try testing.expectEqualStrings("/Applications/daVinci.app", explicit.command.doctor.bundle.?);
    try testing.expect(explicit.json);
    try testing.expectError(error.UnknownOption, parseArgs(&.{ "davinci", "doctor", "--wat" }));
    try testing.expectError(error.MissingValue, parseArgs(&.{ "davinci", "doctor", "--bundle" }));
}

test "usage failures" {
    try testing.expectError(error.UnknownCommand, parseArgs(&.{ "davinci", "wat" }));
    try testing.expectError(error.UnknownOption, parseArgs(&.{ "davinci", "ls", "--wat" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "attach" }));
    try testing.expectError(error.MissingValue, parseArgs(&.{ "davinci", "new", "--title" }));
    try testing.expectError(error.UnexpectedArgument, parseArgs(&.{ "davinci", "status", "extra" }));
    try testing.expectError(error.InvalidId, parseArgs(&.{ "davinci", "attach", "zz" }));
    try testing.expectError(error.InvalidDirection, parseArgs(&.{ "davinci", "split", "abc", "sideways" }));
    try testing.expectError(error.InvalidUrl, parseArgs(&.{ "davinci", "open", "" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "open" }));
}

test "send parses literal text or a key, never both" {
    const text = try parseArgs(&.{ "davinci", "send", "abcd", "echo hi", "--json" });
    try testing.expect(text.json);
    try testing.expectEqualStrings("abcd", text.command.send.pane);
    try testing.expectEqualStrings("echo hi", text.command.send.text.?);
    try testing.expect(text.command.send.key == null);

    const chord = try parseArgs(&.{ "davinci", "send", "--key", "C-c", "abcd" });
    try testing.expectEqualStrings("C-c", chord.command.send.key.?);
    try testing.expect(chord.command.send.text == null);

    const named = try parseArgs(&.{ "davinci", "send", "--text", "x", "abcd" });
    try testing.expectEqualStrings("x", named.command.send.text.?);

    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "send", "abcd" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "send", "abcd", "x", "--key", "Enter" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "send", "abcd", "--key", "NotAKey" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "send", "--key", "Enter" }));
}

test "read selects a source and byte limit" {
    const screen = try parseArgs(&.{ "davinci", "read", "abcd" });
    try testing.expectEqual(scripting.Source.screen, screen.command.read.source);
    try testing.expect(screen.command.read.limit_bytes == null);

    const history = try parseArgs(&.{ "davinci", "read", "abcd", "--history", "--limit", "8" });
    try testing.expectEqual(scripting.Source.history, history.command.read.source);
    try testing.expectEqual(@as(u32, 8), history.command.read.limit_bytes.?);

    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "read", "abcd", "--screen", "--history" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "read", "abcd", "--limit", "x" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "read", "--history" }));
}

test "wait needs exactly one condition and parses a timeout" {
    const exit = try parseArgs(&.{ "davinci", "wait", "abcd", "--exit", "--timeout", "250" });
    try testing.expectEqual(scripting.WaitKind.exit, exit.command.wait.kind);
    try testing.expectEqual(@as(u32, 250), exit.command.wait.timeout_ms);
    try testing.expect(exit.command.wait.text == null);

    const text = try parseArgs(&.{ "davinci", "wait", "abcd", "--text", "ready" });
    try testing.expectEqual(scripting.WaitKind.text, text.command.wait.kind);
    try testing.expectEqualStrings("ready", text.command.wait.text.?);

    const prompt = try parseArgs(&.{ "davinci", "wait", "--prompt", "abcd" });
    try testing.expectEqual(scripting.WaitKind.prompt, prompt.command.wait.kind);

    try testing.expectError(error.MissingWaitCondition, parseArgs(&.{ "davinci", "wait", "abcd" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "wait", "abcd", "--exit", "--prompt" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "wait", "abcd", "--text", "" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "wait", "abcd", "--timeout", "x", "--exit" }));
}
