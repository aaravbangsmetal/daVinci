//! Agents run agents in panes. P19.6 fills this in.

const std = @import("std");

pub const SpawnOptions = struct {
    name: ?[]const u8 = null,
    command: ?[]const u8 = null,
    task: ?[]const u8 = null,
    direction: ?[]const u8 = null,
    of: ?[]const u8 = null,
    tab: bool = false,
    window: bool = false,
    cwd: ?[]const u8 = null,
    title: ?[]const u8 = null,
    worktree: ?[]const u8 = null,
    base: ?[]const u8 = null,
};

pub const SpawnResult = struct {
    pane_id: []const u8,
    cwd: []const u8,
    command: []const u8,
};

pub const MessageOptions = struct {
    pane: []const u8,
    text: []const u8,
    wait: bool = false,
    quiet_ms: u32 = 1500,
    timeout_ms: u32 = 120_000,
};

pub const MessageResult = struct {
    sent: bool,
    reply: ?[]const u8 = null,
};

pub const AgentPane = struct {
    pane_id: []const u8,
    name: []const u8,
    program: []const u8,
    title: []const u8,
};

pub fn spawn(allocator: std.mem.Allocator, opts: SpawnOptions) !SpawnResult {
    _ = allocator;
    _ = opts;
    return error.NotImplemented;
}

pub fn message(allocator: std.mem.Allocator, opts: MessageOptions) !MessageResult {
    _ = allocator;
    _ = opts;
    return error.NotImplemented;
}

pub fn list(allocator: std.mem.Allocator) ![]AgentPane {
    _ = allocator;
    return error.NotImplemented;
}

pub fn runCommand(allocator: std.mem.Allocator, args: []const []const u8, out: *std.Io.Writer) !void {
    _ = allocator;
    _ = args;
    _ = out;
    return error.NotImplemented;
}
