//! Identifiers for windows, tabs, splits and panes.
//!
//! An ID is a random 128-bit value. It is written as 32 lowercase hex digits,
//! most significant first, so a hex prefix is also a prefix of the number.

const std = @import("std");

pub const Id = enum(u128) {
    _,

    pub const hex_len = 32;

    /// Zero is never generated, so encoders may use it to mean "no ID".
    pub const none: Id = @fromBackingInt(@intCast(0));

    pub fn fromInt(value: u128) Id {
        return @fromBackingInt(@intCast(value));
    }

    pub fn int(self: Id) u128 {
        return @backingInt(self);
    }

    pub fn toHex(self: Id) [hex_len]u8 {
        const digits = "0123456789abcdef";
        var out: [hex_len]u8 = undefined;
        var value = self.int();
        var i: usize = hex_len;
        while (i > 0) {
            i -= 1;
            out[i] = digits[@as(u4, @truncate(value))];
            value >>= 4;
        }
        return out;
    }

    /// Parses exactly 32 hex digits. Either case is accepted.
    pub fn parseHex(text: []const u8) error{InvalidId}!Id {
        if (text.len != hex_len) return error.InvalidId;
        return fromInt(parseDigits(text) catch return error.InvalidId);
    }

    pub fn format(self: Id, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll(&self.toHex());
    }
};

const aes = std.crypto.core.aes;

pub const Generator = struct {
    cipher: aes.AesEncryptCtx(aes.Aes128),

    pub fn init(random: std.Random) Generator {
        var key: [16]u8 = undefined;
        random.bytes(&key);
        return .{ .cipher = aes.Aes128.initEnc(key) };
    }

    /// AES permutes 128-bit values under the injected random key. Disjoint
    /// input ranges therefore cannot reuse an ID, even after a close.
    pub fn forRevision(self: *const Generator, comptime n: usize, revision: u64) [n]Id {
        comptime std.debug.assert(n <= 3);
        var input = @as(u128, revision) * 4;
        var result: [n]Id = undefined;
        for (&result) |*item| {
            while (true) {
                var block: [16]u8 = undefined;
                var encoded: [16]u8 = undefined;
                std.mem.writeInt(u128, &block, input, .big);
                self.cipher.encrypt(&encoded, &block);
                input += 1;
                const id = Id.fromInt(std.mem.readInt(u128, &encoded, .big));
                // Each revision has one spare input because zero is reserved.
                if (id == Id.none) continue;
                item.* = id;
                break;
            }
        }
        return result;
    }
};

fn parseDigits(text: []const u8) error{InvalidId}!u128 {
    var value: u128 = 0;
    for (text) |c| {
        const digit = std.fmt.charToDigit(c, 16) catch return error.InvalidId;
        value = (value << 4) | digit;
    }
    return value;
}

/// Number of leading hex digits `a` and `b` share; 32 when equal.
pub fn commonHexPrefixLen(a: Id, b: Id) usize {
    const diff = a.int() ^ b.int();
    if (diff == 0) return Id.hex_len;
    return @clz(diff) / 4;
}

/// Shortest prefix length, at least `min_len`, that tells `id` apart from
/// every other ID in `others`. Entries equal to `id` are ignored, so `others`
/// may include it.
pub fn shortPrefixLen(id: Id, others: []const Id, min_len: usize) usize {
    var len: usize = @min(@max(min_len, 1), Id.hex_len);
    for (others) |other| {
        if (other == id) continue;
        len = @max(len, commonHexPrefixLen(id, other) + 1);
    }
    return len;
}

pub const MatchError = error{ InvalidId, NotFound, Ambiguous };

/// Finds the one ID in `candidates` whose hex form starts with `prefix`.
/// Duplicate entries for the same ID are not ambiguous.
pub fn matchPrefix(prefix: []const u8, candidates: []const Id) MatchError!Id {
    if (prefix.len == 0 or prefix.len > Id.hex_len) return error.InvalidId;
    const want = try parseDigits(prefix);
    const shift: u7 = @intCast(Id.hex_len * 4 - prefix.len * 4);
    var found: ?Id = null;
    for (candidates) |candidate| {
        if (shift == 0) {
            if (candidate.int() != want) continue;
        } else if (candidate.int() >> shift != want) continue;
        if (found) |f| {
            if (f != candidate) return error.Ambiguous;
        }
        found = candidate;
    }
    return found orelse error.NotFound;
}

const testing = std.testing;

test "hex is 32 lowercase digits, most significant first" {
    const id = Id.fromInt(0x0123456789abcdef_fedcba9876543210);
    try testing.expectEqualStrings("0123456789abcdeffedcba9876543210", &id.toHex());
    try testing.expectEqualStrings("00000000000000000000000000000001", &Id.fromInt(1).toHex());
    try testing.expectEqualStrings("ffffffffffffffffffffffffffffffff", &Id.fromInt(std.math.maxInt(u128)).toHex());
}

test "format writes the hex form" {
    const id = Id.fromInt(0xabc);
    var buf: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, "{f}", .{id});
    try testing.expectEqualStrings("00000000000000000000000000000abc", text);
}

test "parseHex round trips and rejects bad input" {
    var prng = std.Random.DefaultPrng.init(1);
    const generator = Generator.init(prng.random());
    for (0..100) |revision| {
        const id = generator.forRevision(1, revision)[0];
        try testing.expectEqual(id, try Id.parseHex(&id.toHex()));
    }
    try testing.expectEqual(Id.fromInt(0xab), try Id.parseHex("000000000000000000000000000000AB"));
    try testing.expectError(error.InvalidId, Id.parseHex(""));
    try testing.expectError(error.InvalidId, Id.parseHex("0123"));
    try testing.expectError(error.InvalidId, Id.parseHex("0000000000000000000000000000000g"));
    try testing.expectError(error.InvalidId, Id.parseHex("000000000000000000000000000000000"));
}

test "commonHexPrefixLen" {
    const a = Id.fromInt(0x12345 << 108);
    const b = Id.fromInt(0x12346 << 108);
    try testing.expectEqual(@as(usize, 4), commonHexPrefixLen(a, b));
    try testing.expectEqual(@as(usize, 32), commonHexPrefixLen(a, a));
    try testing.expectEqual(@as(usize, 0), commonHexPrefixLen(Id.fromInt(1 << 127), Id.fromInt(1)));
    try testing.expectEqual(@as(usize, 31), commonHexPrefixLen(Id.fromInt(1), Id.fromInt(2)));
}

test "shortPrefixLen is the shortest unique prefix" {
    const a = Id.fromInt(0xabc1 << 112);
    const b = Id.fromInt(0xabc2 << 112);
    const c = Id.fromInt(0x1000 << 112);
    const all = [_]Id{ a, b, c };
    try testing.expectEqual(@as(usize, 4), shortPrefixLen(a, &all, 1));
    try testing.expectEqual(@as(usize, 1), shortPrefixLen(c, &all, 1));
    try testing.expectEqual(@as(usize, 6), shortPrefixLen(c, &all, 6));
    try testing.expectEqual(@as(usize, 32), shortPrefixLen(c, &all, 99));
    try testing.expectEqual(@as(usize, 1), shortPrefixLen(c, &.{}, 0));
    // Every returned prefix resolves back to its ID.
    for (all) |id| {
        const len = shortPrefixLen(id, &all, 1);
        try testing.expectEqual(id, try matchPrefix(id.toHex()[0..len], &all));
    }
}

test "matchPrefix" {
    const a = Id.fromInt(0xabc1 << 112);
    const b = Id.fromInt(0xabc2 << 112);
    const all = [_]Id{ a, b, a };
    try testing.expectEqual(a, try matchPrefix("abc1", &all));
    try testing.expectEqual(b, try matchPrefix("ABC2", &all));
    try testing.expectEqual(a, try matchPrefix(&a.toHex(), &all));
    try testing.expectError(error.Ambiguous, matchPrefix("abc", &all));
    try testing.expectError(error.NotFound, matchPrefix("f", &all));
    try testing.expectError(error.InvalidId, matchPrefix("", &all));
    try testing.expectError(error.InvalidId, matchPrefix("xyz", &all));
    try testing.expectError(error.InvalidId, matchPrefix("000000000000000000000000000000000", &all));
}
