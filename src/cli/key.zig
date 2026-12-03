//! Parse the `--key` notation used by `davinci send` into a KEY event.
//!
//! The daemon owns semantic encoding: this file only turns a short human
//! spelling such as `C-c`, `Enter` or `M-x` into the wire fields docs/protocol.md
//! defines. Physical key codes are the W3C codes exposed by libghostty-vt.

const std = @import("std");

pub const mod_shift: u16 = 1 << 0;
pub const mod_ctrl: u16 = 1 << 1;
pub const mod_alt: u16 = 1 << 2;
pub const mod_super: u16 = 1 << 3;

pub const action_press: u8 = 1;

/// Key event fields as they appear in a `pane.send` key object.
pub const Event = struct {
    action: u8 = action_press,
    flags: u8 = 0,
    mods: u16 = 0,
    consumed_mods: u16 = 0,
    key: u32,
    unshifted: u32,
    text_buf: [4]u8 = @splat(0),
    text_len: u8 = 0,

    pub fn text(self: *const Event) []const u8 {
        return self.text_buf[0..self.text_len];
    }
};

pub const ParseError = error{
    Empty,
    InvalidModifier,
    UnknownKey,
    TrailingModifier,
    TooLong,
};

/// One key spelling. Modifiers are separated from the base key by `-`.
/// A single printable character is accepted as its own key.
pub fn parse(spec: []const u8) ParseError!Event {
    if (spec.len == 0) return error.Empty;
    if (spec.len > 64) return error.TooLong;

    var mods: u16 = 0;
    var rest = spec;
    while (rest.len > 1) {
        const dash = std.mem.indexOfScalar(u8, rest, '-') orelse break;
        if (dash == 0 or dash + 1 == rest.len) break;
        const bit = modifier(rest[0..dash]) orelse break;
        mods |= bit;
        rest = rest[dash + 1 ..];
    }
    if (rest.len == 0) return error.TrailingModifier;

    var event: Event = .{ .key = 0, .unshifted = 0, .mods = mods, .consumed_mods = mods };
    if (named(rest)) |value| {
        event.key = value.code;
        event.unshifted = value.unshifted;
        if (value.text.len != 0) try setText(&event, value.text);
        return event;
    }

    // A single character carries its own text. Shifted symbols remember the
    // unshifted key so the daemon can apply the terminal's keyboard mode.
    const count = std.unicode.utf8CountCodepoints(rest) catch return error.UnknownKey;
    if (count == 1) {
        const codepoint = std.unicode.utf8Decode(rest) catch return error.UnknownKey;
        if (codepoint < 0x20 or codepoint == 0x7f) return error.UnknownKey;
        const shifted = shiftMap(codepoint);
        if (shifted) |value| {
            event.key = value.code;
            event.unshifted = value.unshifted;
            event.mods |= mod_shift;
            event.consumed_mods |= mod_shift;
            try setText(&event, rest);
            return event;
        }
        const value = character(codepoint) orelse return error.UnknownKey;
        event.key = value.code;
        event.unshifted = value.unshifted;
        try setText(&event, rest);
        return event;
    }

    return error.UnknownKey;
}

fn modifier(text: []const u8) ?u16 {
    if (eql(text, "c") or eql(text, "ctrl") or eql(text, "control")) return mod_ctrl;
    if (eql(text, "m") or eql(text, "alt") or eql(text, "opt") or eql(text, "option")) return mod_alt;
    if (eql(text, "s") or eql(text, "shift")) return mod_shift;
    if (eql(text, "cmd") or eql(text, "command") or eql(text, "super") or eql(text, "meta")) return mod_super;
    return null;
}

fn eql(left: []const u8, right: []const u8) bool {
    return std.ascii.eqlIgnoreCase(left, right);
}

const Value = struct {
    code: u32,
    unshifted: u32 = 0,
    text: []const u8 = "",
};

/// Lowercase and drop separators so `Page_Down`, `page-down` and `pagedown`
/// name the same key.
fn normalize(text: []const u8, buffer: []u8) ?[]const u8 {
    var length: usize = 0;
    for (text) |byte| {
        switch (byte) {
            '-', '_', ' ' => {},
            else => {
                if (length == buffer.len) return null;
                buffer[length] = std.ascii.toLower(byte);
                length += 1;
            },
        }
    }
    if (length == 0) return null;
    return buffer[0..length];
}

fn named(text: []const u8) ?Value {
    var buffer: [32]u8 = undefined;
    const name = normalize(text, &buffer) orelse return null;

    if (eql(name, "enter") or eql(name, "return")) return .{ .code = key_enter };
    if (eql(name, "tab")) return .{ .code = key_tab };
    if (eql(name, "escape") or eql(name, "esc")) return .{ .code = key_escape };
    if (eql(name, "backspace") or eql(name, "bksp")) return .{ .code = key_backspace };
    if (eql(name, "delete") or eql(name, "del")) return .{ .code = key_delete };
    if (eql(name, "insert") or eql(name, "ins")) return .{ .code = key_insert };
    if (eql(name, "home")) return .{ .code = key_home };
    if (eql(name, "end")) return .{ .code = key_end };
    if (eql(name, "pageup") or eql(name, "pgup")) return .{ .code = key_page_up };
    if (eql(name, "pagedown") or eql(name, "pgdn")) return .{ .code = key_page_down };
    if (eql(name, "up") or eql(name, "arrowup")) return .{ .code = key_arrow_up };
    if (eql(name, "down") or eql(name, "arrowdown")) return .{ .code = key_arrow_down };
    if (eql(name, "left") or eql(name, "arrowleft")) return .{ .code = key_arrow_left };
    if (eql(name, "right") or eql(name, "arrowright")) return .{ .code = key_arrow_right };
    if (eql(name, "space") or eql(name, "spacebar")) return .{ .code = key_space, .unshifted = ' ', .text = " " };

    if (functionKey(name)) |code| return .{ .code = code };
    return symbol(name);
}

fn functionKey(name: []const u8) ?u32 {
    if (name.len < 2 or name[0] != 'f') return null;
    const number = std.fmt.parseInt(u8, name[1..], 10) catch return null;
    if (number < 1 or number > 24) return null;
    return key_f1 + number - 1;
}

fn symbol(name: []const u8) ?Value {
    const entries = [_]struct { name: []const u8, value: Value }{
        .{ .name = "backquote", .value = .{ .code = key_backquote, .unshifted = '`', .text = "`" } },
        .{ .name = "grave", .value = .{ .code = key_backquote, .unshifted = '`', .text = "`" } },
        .{ .name = "backslash", .value = .{ .code = key_backslash, .unshifted = '\\', .text = "\\" } },
        .{ .name = "bracketleft", .value = .{ .code = key_bracket_left, .unshifted = '[', .text = "[" } },
        .{ .name = "bracketright", .value = .{ .code = key_bracket_right, .unshifted = ']', .text = "]" } },
        .{ .name = "comma", .value = .{ .code = key_comma, .unshifted = ',', .text = "," } },
        .{ .name = "equal", .value = .{ .code = key_equal, .unshifted = '=', .text = "=" } },
        .{ .name = "minus", .value = .{ .code = key_minus, .unshifted = '-', .text = "-" } },
        .{ .name = "period", .value = .{ .code = key_period, .unshifted = '.', .text = "." } },
        .{ .name = "dot", .value = .{ .code = key_period, .unshifted = '.', .text = "." } },
        .{ .name = "quote", .value = .{ .code = key_quote, .unshifted = '\'', .text = "'" } },
        .{ .name = "apostrophe", .value = .{ .code = key_quote, .unshifted = '\'', .text = "'" } },
        .{ .name = "semicolon", .value = .{ .code = key_semicolon, .unshifted = ';', .text = ";" } },
        .{ .name = "slash", .value = .{ .code = key_slash, .unshifted = '/', .text = "/" } },
    };
    for (entries) |entry| {
        if (eql(name, entry.name)) return entry.value;
    }
    return null;
}

fn character(codepoint: u21) ?Value {
    if (codepoint >= 'a' and codepoint <= 'z') {
        return .{ .code = key_a + (codepoint - 'a'), .unshifted = codepoint };
    }
    if (codepoint >= 'A' and codepoint <= 'Z') {
        return .{ .code = key_a + (codepoint - 'A'), .unshifted = codepoint + ('a' - 'A') };
    }
    if (codepoint >= '0' and codepoint <= '9') {
        return .{ .code = key_digit_0 + (codepoint - '0'), .unshifted = codepoint };
    }
    return switch (codepoint) {
        '`' => .{ .code = key_backquote, .unshifted = codepoint },
        '\\' => .{ .code = key_backslash, .unshifted = codepoint },
        '[' => .{ .code = key_bracket_left, .unshifted = codepoint },
        ']' => .{ .code = key_bracket_right, .unshifted = codepoint },
        ',' => .{ .code = key_comma, .unshifted = codepoint },
        '=' => .{ .code = key_equal, .unshifted = codepoint },
        '-' => .{ .code = key_minus, .unshifted = codepoint },
        '.' => .{ .code = key_period, .unshifted = codepoint },
        '\'' => .{ .code = key_quote, .unshifted = codepoint },
        ';' => .{ .code = key_semicolon, .unshifted = codepoint },
        '/' => .{ .code = key_slash, .unshifted = codepoint },
        ' ' => .{ .code = key_space, .unshifted = codepoint },
        else => null,
    };
}

/// Shifted punctuation maps back to the physical key and its unshifted value.
fn shiftMap(codepoint: u21) ?Value {
    const Pair = struct { shifted: u21, base: u21, code: u32 };
    const pairs = [_]Pair{
        .{ .shifted = '!', .base = '1', .code = key_digit_1 },
        .{ .shifted = '@', .base = '2', .code = key_digit_2 },
        .{ .shifted = '#', .base = '3', .code = key_digit_3 },
        .{ .shifted = '$', .base = '4', .code = key_digit_4 },
        .{ .shifted = '%', .base = '5', .code = key_digit_5 },
        .{ .shifted = '^', .base = '6', .code = key_digit_6 },
        .{ .shifted = '&', .base = '7', .code = key_digit_7 },
        .{ .shifted = '*', .base = '8', .code = key_digit_8 },
        .{ .shifted = '(', .base = '9', .code = key_digit_9 },
        .{ .shifted = ')', .base = '0', .code = key_digit_0 },
        .{ .shifted = '_', .base = '-', .code = key_minus },
        .{ .shifted = '+', .base = '=', .code = key_equal },
        .{ .shifted = '{', .base = '[', .code = key_bracket_left },
        .{ .shifted = '}', .base = ']', .code = key_bracket_right },
        .{ .shifted = '|', .base = '\\', .code = key_backslash },
        .{ .shifted = ':', .base = ';', .code = key_semicolon },
        .{ .shifted = '"', .base = '\'', .code = key_quote },
        .{ .shifted = '<', .base = ',', .code = key_comma },
        .{ .shifted = '>', .base = '.', .code = key_period },
        .{ .shifted = '?', .base = '/', .code = key_slash },
        .{ .shifted = '~', .base = '`', .code = key_backquote },
    };
    for (pairs) |pair| {
        if (pair.shifted == codepoint) return .{ .code = pair.code, .unshifted = pair.base };
    }
    return null;
}

fn setText(event: *Event, text: []const u8) ParseError!void {
    if (text.len > event.text_buf.len) return error.TooLong;
    @memcpy(event.text_buf[0..text.len], text);
    event.text_len = @intCast(text.len);
}

// Physical key codes from the W3C set used by libghostty-vt.
const key_backquote = 1;
const key_backslash = 2;
const key_bracket_left = 3;
const key_bracket_right = 4;
const key_comma = 5;
const key_digit_0 = 6;
const key_digit_1 = 7;
const key_digit_2 = 8;
const key_digit_3 = 9;
const key_digit_4 = 10;
const key_digit_5 = 11;
const key_digit_6 = 12;
const key_digit_7 = 13;
const key_digit_8 = 14;
const key_digit_9 = 15;
const key_equal = 16;
const key_a = 20;
const key_minus = 46;
const key_period = 47;
const key_quote = 48;
const key_semicolon = 49;
const key_slash = 50;
const key_backspace = 53;
const key_enter = 58;
const key_space = 63;
const key_tab = 64;
const key_delete = 68;
const key_end = 69;
const key_home = 71;
const key_insert = 72;
const key_page_down = 73;
const key_page_up = 74;
const key_arrow_down = 75;
const key_arrow_left = 76;
const key_arrow_right = 77;
const key_arrow_up = 78;
const key_escape = 120;
const key_f1 = 121;
const key_f12 = key_f1 + 11;
const key_f24 = key_f1 + 23;

const testing = std.testing;

test "plain characters carry their physical key and text" {
    const a = try parse("a");
    try testing.expectEqual(@as(u32, key_a), a.key);
    try testing.expectEqual(@as(u32, 'a'), a.unshifted);
    try testing.expectEqualStrings("a", a.text());
    try testing.expectEqual(@as(u16, 0), a.mods);

    const seven = try parse("7");
    try testing.expectEqual(@as(u32, key_digit_7), seven.key);
    try testing.expectEqualStrings("7", seven.text());
}

test "uppercase and shifted symbols remember the unshifted key" {
    const upper = try parse("A");
    try testing.expectEqual(@as(u32, key_a), upper.key);
    try testing.expectEqual(@as(u32, 'a'), upper.unshifted);
    try testing.expectEqualStrings("A", upper.text());

    const bang = try parse("!");
    try testing.expectEqual(@as(u32, key_digit_1), bang.key);
    try testing.expectEqual(@as(u32, '1'), bang.unshifted);
    try testing.expectEqualStrings("!", bang.text());
    try testing.expectEqual(mod_shift, bang.mods);
}

test "modifier chords set the matching bits" {
    const ctrl_c = try parse("C-c");
    try testing.expectEqual(@as(u32, key_a + 2), ctrl_c.key);
    try testing.expectEqual(mod_ctrl, ctrl_c.mods);
    try testing.expectEqual(mod_ctrl, ctrl_c.consumed_mods);
    try testing.expectEqualStrings("c", ctrl_c.text());

    const all = try parse("Ctrl-Alt-Shift-Cmd-x");
    try testing.expectEqual(mod_ctrl | mod_alt | mod_shift | mod_super, all.mods);
    try testing.expectEqualStrings("x", all.text());

    const slash = try parse("M-/");
    try testing.expectEqual(@as(u32, key_slash), slash.key);
    try testing.expectEqual(mod_alt, slash.mods);
}

test "named keys use logical codes and empty text" {
    const enter = try parse("Enter");
    try testing.expectEqual(@as(u32, key_enter), enter.key);
    try testing.expectEqualStrings("", enter.text());

    try testing.expectEqual(@as(u32, key_escape), (try parse("esc")).key);
    try testing.expectEqual(@as(u32, key_arrow_up), (try parse("ArrowUp")).key);
    try testing.expectEqual(@as(u32, key_page_down), (try parse("pgdn")).key);
    try testing.expectEqual(@as(u32, key_f12), (try parse("F12")).key);
    try testing.expectEqual(@as(u32, key_f24), (try parse("f24")).key);

    const space = try parse("Space");
    try testing.expectEqual(@as(u32, key_space), space.key);
    try testing.expectEqualStrings(" ", space.text());
}

test "symbol names avoid ambiguity with the modifier separator" {
    try testing.expectEqual(@as(u32, key_minus), (try parse("Minus")).key);
    try testing.expectEqualStrings("-", (try parse("minus")).text());
    try testing.expectEqualStrings("-", (try parse("-")).text());
}

test "malformed spellings are rejected" {
    try testing.expectError(error.Empty, parse(""));
    try testing.expectError(error.UnknownKey, parse("NotAKey"));
    try testing.expectError(error.UnknownKey, parse("界"));
}
