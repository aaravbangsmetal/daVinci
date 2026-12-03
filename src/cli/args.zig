//! Command-line parsing for `davinci`. Pure: no I/O and no daemon access.

const std = @import("std");
const protocol = @import("protocol");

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

pub const Command = union(enum) {
    help,
    new: NewOptions,
    ls,
    attach: struct { pane: []const u8 },
    split: struct { pane: []const u8, direction: Direction },
    close: struct { id: []const u8, target: Target },
    undo: struct { closed_id: ?[]const u8 },
    open: struct { url: []const u8, title: ?[]const u8 = null },
    status,
    stop,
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
        error.InvalidValue => "value is too long or contains a NUL byte",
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
