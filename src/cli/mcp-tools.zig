//! The MCP tool table. P19.5 fills the tools and their generated schemas.

const std = @import("std");

pub const Tool = struct {
    name: []const u8,
    description: []const u8,
    input_schema: []const u8,
};

pub fn definitions(allocator: std.mem.Allocator) ![]Tool {
    _ = allocator;
    return error.NotImplemented;
}
