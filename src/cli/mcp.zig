//! `davinci mcp`: an MCP server over stdio. P19.5 fills this in.

const std = @import("std");

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, out: *std.Io.Writer) !void {
    _ = allocator;
    _ = args;
    _ = out;
    return error.NotImplemented;
}
