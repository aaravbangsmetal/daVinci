//! Machine-scoped identifiers.
//!
//! Model, pane and stream IDs are only unique inside one daemon. The app may
//! talk to many machines at once, so every lookup crosses a `MachineId` with
//! the daemon-local ID. A bare stream ID is never a client-wide key.

const std = @import("std");

/// A logical machine, chosen by the app. It survives a daemon restart even
/// when the new daemon gets a different daemon ID.
pub const MachineId = u128;

pub const ScopedId = struct {
    machine: MachineId,
    id: u64,
};

/// Writes a nonzero 128-bit ID as 32 lowercase hex characters. Returns false
/// for zero, which the control schema rejects.
pub fn writeHexId(value: u128, out: *[32]u8) bool {
    if (value == 0) return false;
    var remaining = value;
    var index: usize = 32;
    while (index > 0) {
        index -= 1;
        const digit: u8 = @intCast(remaining & 0xf);
        out[index] = if (digit < 10) '0' + digit else 'a' + (digit - 10);
        remaining >>= 4;
    }
    return true;
}

pub fn parseHexId(text: []const u8) ?u128 {
    if (text.len != 32) return null;
    var value: u128 = 0;
    for (text) |byte| {
        const digit: u8 = switch (byte) {
            '0'...'9' => byte - '0',
            'a'...'f' => byte - 'a' + 10,
            else => return null,
        };
        value = (value << 4) | digit;
    }
    return if (value == 0) null else value;
}

const testing = std.testing;

test "IDs round-trip as 32 lowercase hex characters" {
    var out: [32]u8 = undefined;
    try testing.expect(writeHexId(1, &out));
    try testing.expectEqualStrings("00000000000000000000000000000001", &out);
    try testing.expectEqual(@as(u128, 1), parseHexId(&out).?);

    try testing.expect(writeHexId(0x0123456789abcdef0123456789abcdef, &out));
    try testing.expectEqualStrings("0123456789abcdef0123456789abcdef", &out);
    try testing.expectEqual(@as(u128, 0x0123456789abcdef0123456789abcdef), parseHexId(&out).?);
}

test "zero, short and non-hex IDs are rejected" {
    var out: [32]u8 = @splat('0');
    try testing.expect(!writeHexId(0, &out));
    try testing.expectEqual(null, parseHexId(&out));
    try testing.expectEqual(null, parseHexId("1"));
    try testing.expectEqual(null, parseHexId("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"));
}
