//! `davinci version`: the release identity compiled into the binary.
//!
//! The values come from the top-level VERSION file through `version_options`.
//! scripts/bundle and scripts/package read the same file, so the app bundle,
//! the client library and this command all report one release identity.

const std = @import("std");
const version_options = @import("version_options");

pub const version = version_options.version;
pub const build = version_options.build;

pub fn write(out: *std.Io.Writer, json: bool) !void {
    if (json) {
        try out.print("{{\"version\":\"{s}\",\"build\":\"{s}\"}}\n", .{ version, build });
    } else {
        try out.print("daVinci {s} (build {s})\n", .{ version, build });
    }
}

const testing = std.testing;

test "version reports the compiled identity" {
    try testing.expect(version.len != 0);
    try testing.expect(build.len != 0);
    for (version) |byte| {
        try testing.expect(std.ascii.isAlphanumeric(byte) or byte == '.' or byte == '-' or byte == '+');
    }
    for (build) |byte| try testing.expect(std.ascii.isDigit(byte));
}
