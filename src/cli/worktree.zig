//! Git worktrees opened in panes. P19.6 fills this in.

const std = @import("std");

pub const WorktreeOptions = struct {
    repo: ?[]const u8 = null,
    branch: []const u8,
    base: ?[]const u8 = null,
    path: ?[]const u8 = null,
    open: ?[]const u8 = null,
    agent: ?[]const u8 = null,
    task: ?[]const u8 = null,
};

pub const WorktreeResult = struct {
    path: []const u8,
    branch: []const u8,
};

pub const Worktree = struct {
    path: []const u8,
    branch: []const u8,
    head: []const u8,
};

pub fn worktreeAdd(allocator: std.mem.Allocator, opts: WorktreeOptions) !WorktreeResult {
    _ = allocator;
    _ = opts;
    return error.NotImplemented;
}

pub fn worktreeList(allocator: std.mem.Allocator, repo: []const u8) ![]Worktree {
    _ = allocator;
    _ = repo;
    return error.NotImplemented;
}

pub fn worktreeRemove(allocator: std.mem.Allocator, path: []const u8, force: bool) !void {
    _ = allocator;
    _ = path;
    _ = force;
    return error.NotImplemented;
}

pub fn runCommand(allocator: std.mem.Allocator, args: []const []const u8, out: *std.Io.Writer) !void {
    _ = allocator;
    _ = args;
    _ = out;
    return error.NotImplemented;
}
