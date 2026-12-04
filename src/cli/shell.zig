//! POSIX shell quoting shared by the SSH transport and `run`.

const std = @import("std");

/// Append `bytes` as one single-quoted shell word. A quote inside the word is
/// written as `'\''`; nothing else is special inside single quotes.
pub fn appendQuoted(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    bytes: []const u8,
) std.mem.Allocator.Error!void {
    try out.append(allocator, '\'');
    for (bytes) |byte| {
        if (byte == '\'') {
            try out.appendSlice(allocator, "'\\''");
        } else {
            try out.append(allocator, byte);
        }
    }
    try out.append(allocator, '\'');
}

/// Join an argument vector into one shell command line. Empty arguments stay
/// empty words; every argument keeps its boundary.
pub fn join(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (argv, 0..) |token, index| {
        if (index != 0) try out.append(allocator, ' ');
        try appendQuoted(&out, allocator, token);
    }
    return out.toOwnedSlice(allocator);
}

const testing = std.testing;

test "quotes spaces, quotes and empty words" {
    const line = try join(testing.allocator, &.{ "echo", "it's ready", "" });
    defer testing.allocator.free(line);
    try testing.expectEqualStrings("'echo' 'it'\\''s ready' ''", line);
}

test "keeps shell syntax literal" {
    const line = try join(testing.allocator, &.{ "sh", "-c", "echo a | wc -l" });
    defer testing.allocator.free(line);
    try testing.expectEqualStrings("'sh' '-c' 'echo a | wc -l'", line);
}
