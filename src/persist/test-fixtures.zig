//! Test-only minimal v1 documents. Not part of the on-disk contract.

const std = @import("std");

pub const base =
    \\{"version":1,"windows":[{"id":"00000000000000000000000000000001","title":"OLD_TITLE","active":"00000000000000000000000000000002","tabs":[{"id":"00000000000000000000000000000002","title":"tab","focus":"00000000000000000000000000000003","zoomed":false,"nodes":[{"id":"00000000000000000000000000000003","pane":{"kind":"terminal","title":"pane","cwd":"/","url":null}}]}]}]}
;

pub fn withTitle(gpa: std.mem.Allocator, title: []const u8) ![]u8 {
    return std.mem.replaceOwned(u8, gpa, base, "OLD_TITLE", title);
}

pub fn withVersion(gpa: std.mem.Allocator, version: []const u8) ![]u8 {
    const marker = "\"version\":1";
    const at = std.mem.indexOf(u8, base, marker).?;
    return std.mem.concat(gpa, u8, &.{ base[0..at], "\"version\":", version, base[at + marker.len ..] });
}
