//! Test-only fault points for the atomic persistence writers.
//!
//! A store leaves its `fault` field null in production, so `check` returns
//! without touching the write. Tests arm one point and one error kind to
//! prove that every step of a save preserves the previous complete file.

const std = @import("std");
const builtin = @import("builtin");

/// Each step of the same-directory atomic replacement. A save must keep one
/// complete file visible whichever of these fails.
pub const Point = enum {
    create_temp,
    write,
    /// The history writer writes its header and payload separately.
    write_body,
    sync_file,
    rename,
    sync_dir,
};

pub const Kind = enum {
    io,
    disk_full,
    access_denied,
};

pub const Fault = struct {
    point: Point,
    kind: Kind = .io,
};

pub const Error = error{ AccessDenied, NoSpaceLeft, Io };

pub fn check(fault: ?Fault, point: Point) Error!void {
    if (!builtin.is_test) return;
    const armed = fault orelse return;
    if (armed.point != point) return;
    return switch (armed.kind) {
        .io => error.Io,
        .disk_full => error.NoSpaceLeft,
        .access_denied => error.AccessDenied,
    };
}

pub const all_points = [_]Point{
    .create_temp,
    .write,
    .write_body,
    .sync_file,
    .rename,
    .sync_dir,
};

pub const all_kinds = [_]Kind{ .io, .disk_full, .access_denied };

test "an armed point fails only at that point" {
    try check(null, .write);
    try std.testing.expectError(error.Io, check(.{ .point = .write }, .write));
    try check(.{ .point = .write }, .rename);
    try std.testing.expectError(error.NoSpaceLeft, check(.{ .point = .rename, .kind = .disk_full }, .rename));
    try std.testing.expectError(error.AccessDenied, check(.{ .point = .sync_dir, .kind = .access_denied }, .sync_dir));
}
