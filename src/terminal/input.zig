//! Input events the daemon encodes against the authoritative terminal.
//!
//! Clients send physical key codes, buttons and coordinates. The daemon reads
//! the current modes from its terminal immediately before encoding, so a mode
//! change and a key that follow each other in arrival order cannot be encoded
//! with the wrong state. Only the wrapper in root.zig exposes these operations;
//! engine handles never escape this module.

const std = @import("std");
const c = @import("engine_c");
const engine_result = @import("engine-result.zig");

pub const Error = engine_result.Error;
const check = engine_result.check;

pub const KeyEvent = struct {
    action: u8,
    key: u32,
    mods: u16,
    consumed_mods: u16,
    unshifted: u32 = 0,
    /// Unmodified layout text. Empty for keys that produce a logical code.
    text: []const u8 = "",
};

pub const MouseEvent = struct {
    action: u8,
    /// Zero means no button (motion).
    button: u8,
    mods: u16,
    /// Surface-space position in pixels.
    x: f32,
    y: f32,
};

/// Validate the parts of a KEY payload that the wire codec leaves to P5.7.
/// The engine expects enum values; a raw u32 from the wire must not be cast
/// into one without a range check.
pub fn validateKey(event: KeyEvent) Error!void {
    if (event.action > @as(u8, @intCast(c.GHOSTTY_KEY_ACTION_REPEAT))) return error.InvalidValue;
    if (event.key > @as(u32, @intCast(c.GHOSTTY_KEY_PASTE))) return error.InvalidValue;
    if (!std.unicode.utf8ValidateSlice(event.text)) return error.InvalidValue;
    for (event.text) |byte| {
        // The engine documents that key text is the unmodified character,
        // never a C0 control or DEL. Reject both rather than pass terminal
        // control bytes through a path meant for typed text.
        if (byte < 0x20 or byte == 0x7f) return error.InvalidValue;
    }
    if (event.unshifted > 0x10ffff) return error.InvalidValue;
    if (event.unshifted >= 0xd800 and event.unshifted <= 0xdfff) return error.InvalidValue;
}

/// Validate a MOUSE payload before the engine converts it.
pub fn validateMouse(event: MouseEvent) Error!void {
    if (event.action > @as(u8, @intCast(c.GHOSTTY_MOUSE_ACTION_MOTION))) return error.InvalidValue;
    if (event.button > @as(u8, @intCast(c.GHOSTTY_MOUSE_BUTTON_ELEVEN))) return error.InvalidValue;
    if (!std.math.isFinite(event.x) or !std.math.isFinite(event.y)) return error.InvalidValue;
}

/// Upper bound for an encoded key, including text-associated protocol fields.
pub fn keyCapacity(text_len: usize) usize {
    return text_len + 128;
}

/// A paste adds only the two bracketed-paste markers.
pub const paste_overhead = 12;

/// Encode one key using the terminal's current modes.
pub fn encodeKey(
    terminal: c.GhosttyTerminal,
    encoder: c.GhosttyKeyEncoder,
    event_handle: c.GhosttyKeyEvent,
    event: KeyEvent,
    out: []u8,
) Error![]const u8 {
    try validateKey(event);
    try check(c.ghostty_key_encoder_set_from_terminal(encoder, terminal));

    try check(c.ghostty_key_event_set_action(event_handle, actionFromInt(event.action)));
    try check(c.ghostty_key_event_set_key(event_handle, keyFromInt(event.key)));
    try check(c.ghostty_key_event_set_mods(event_handle, event.mods));
    try check(c.ghostty_key_event_set_consumed_mods(event_handle, event.consumed_mods));
    try check(c.ghostty_key_event_set_unshifted_codepoint(event_handle, event.unshifted));
    try check(c.ghostty_key_event_set_utf8(event_handle, .{
        .ptr = if (event.text.len == 0) null else event.text.ptr,
        .len = event.text.len,
    }));

    var written: usize = 0;
    return encodeWith(c.ghostty_key_encoder_encode(encoder, event_handle, out.ptr, out.len, &written), out, written);
}

fn encodeWith(result: c.GhosttyResult, out: []u8, written: usize) Error![]const u8 {
    if (result == c.GHOSTTY_OUT_OF_SPACE) return error.OutOfSpace;
    try check(result);
    return out[0..written];
}

/// Encode one mouse event using the terminal's current tracking mode and
/// output format, plus the authoritative cell geometry.
pub fn encodeMouse(
    terminal: c.GhosttyTerminal,
    encoder: c.GhosttyMouseEncoder,
    event_handle: c.GhosttyMouseEvent,
    event: MouseEvent,
    geometry: Geometry,
    out: []u8,
) Error![]const u8 {
    try validateMouse(event);
    try check(c.ghostty_mouse_encoder_set_from_terminal(encoder, terminal));

    const size = c.GhosttyMouseEncoderSize{
        .size = @sizeOf(c.GhosttyMouseEncoderSize),
        .screen_width = geometry.screenWidth(),
        .screen_height = geometry.screenHeight(),
        .cell_width = geometry.cellWidth(),
        .cell_height = geometry.cellHeight(),
        .padding_top = 0,
        .padding_bottom = 0,
        .padding_right = 0,
        .padding_left = 0,
    };
    try check(c.ghostty_mouse_encoder_set(encoder, c.GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size));

    try check(c.ghostty_mouse_event_set_action(event_handle, actionFromInt(event.action)));
    if (event.button == 0) {
        try check(c.ghostty_mouse_event_clear_button(event_handle));
    } else {
        try check(c.ghostty_mouse_event_set_button(event_handle, buttonFromInt(event.button)));
    }
    try check(c.ghostty_mouse_event_set_mods(event_handle, event.mods));
    try check(c.ghostty_mouse_event_set_position(event_handle, .{ .x = event.x, .y = event.y }));

    var written: usize = 0;
    return encodeWith(c.ghostty_mouse_encoder_encode(encoder, event_handle, out.ptr, out.len, &written), out, written);
}

pub const Geometry = struct {
    columns: u16,
    rows: u16,
    cell_width_px: u32,
    cell_height_px: u32,

    fn cellWidth(self: Geometry) u32 {
        return if (self.cell_width_px == 0) 1 else self.cell_width_px;
    }

    fn cellHeight(self: Geometry) u32 {
        return if (self.cell_height_px == 0) 1 else self.cell_height_px;
    }

    fn screenWidth(self: Geometry) u32 {
        return @as(u32, self.columns) * self.cellWidth();
    }

    fn screenHeight(self: Geometry) u32 {
        return @as(u32, self.rows) * self.cellHeight();
    }
};

fn mode(terminal: c.GhosttyTerminal, value: c.GhosttyMode) Error!bool {
    var config = c.GhosttyTerminalModeConfig{ .mode = value, .value = false };
    try check(c.ghostty_terminal_get(terminal, c.GHOSTTY_TERMINAL_DATA_MODE, &config));
    return config.value;
}

/// Focus reports go out only while the program asked for mode 1004.
pub fn encodeFocus(terminal: c.GhosttyTerminal, focused: bool, out: []u8) Error![]const u8 {
    if (!try mode(terminal, c.GHOSTTY_MODE_FOCUS_EVENT)) return out[0..0];
    const event: c.GhosttyFocusEvent = if (focused) c.GHOSTTY_FOCUS_GAINED else c.GHOSTTY_FOCUS_LOST;
    var written: usize = 0;
    return encodeWith(c.ghostty_focus_encode(event, out.ptr, out.len, &written), out, written);
}

/// Encode paste bytes. `data` is owned by the caller and modified in place by
/// the engine; pass the reassembled paste buffer, never frame memory the
/// decoder still needs.
pub fn encodePaste(terminal: c.GhosttyTerminal, data: []u8, out: []u8) Error![]const u8 {
    const bracketed = try mode(terminal, c.GHOSTTY_MODE_BRACKETED_PASTE);
    if (data.len + paste_overhead > out.len) return error.OutOfSpace;
    var written: usize = 0;
    return encodeWith(c.ghostty_paste_encode(
        if (data.len == 0) null else @ptrCast(data.ptr),
        data.len,
        bracketed,
        out.ptr,
        out.len,
        &written,
    ), out, written);
}

fn actionFromInt(value: u8) c.GhosttyKeyAction {
    return @intCast(value);
}

fn keyFromInt(value: u32) c.GhosttyKey {
    return @intCast(value);
}

fn buttonFromInt(value: u8) c.GhosttyMouseButton {
    return @intCast(value);
}

const testing = std.testing;

test "key validation rejects actions, keys and text outside the engine contract" {
    try validateKey(.{ .action = 0, .key = 0, .mods = 0, .consumed_mods = 0 });
    try validateKey(.{ .action = 2, .key = c.GHOSTTY_KEY_PASTE, .mods = 0xffff, .consumed_mods = 0xffff, .text = "é", .unshifted = 'e' });
    try testing.expectError(error.InvalidValue, validateKey(.{ .action = 3, .key = 1, .mods = 0, .consumed_mods = 0 }));
    try testing.expectError(error.InvalidValue, validateKey(.{ .action = 0, .key = c.GHOSTTY_KEY_PASTE + 1, .mods = 0, .consumed_mods = 0 }));
    try testing.expectError(error.InvalidValue, validateKey(.{ .action = 0, .key = 1, .mods = 0, .consumed_mods = 0, .text = "\xff" }));
    try testing.expectError(error.InvalidValue, validateKey(.{ .action = 0, .key = 1, .mods = 0, .consumed_mods = 0, .text = "\x00" }));
    try testing.expectError(error.InvalidValue, validateKey(.{ .action = 0, .key = 1, .mods = 0, .consumed_mods = 0, .text = "a\x7f" }));
    try testing.expectError(error.InvalidValue, validateKey(.{ .action = 0, .key = 1, .mods = 0, .consumed_mods = 0, .unshifted = 0x110000 }));
    try testing.expectError(error.InvalidValue, validateKey(.{ .action = 0, .key = 1, .mods = 0, .consumed_mods = 0, .unshifted = 0xd800 }));
}

test "mouse validation rejects unknown actions, buttons and non-finite coordinates" {
    try validateMouse(.{ .action = 0, .button = 0, .mods = 0, .x = 0, .y = 0 });
    try validateMouse(.{ .action = 2, .button = c.GHOSTTY_MOUSE_BUTTON_ELEVEN, .mods = 0xffff, .x = -1.5, .y = 2.5 });
    try testing.expectError(error.InvalidValue, validateMouse(.{ .action = 3, .button = 1, .mods = 0, .x = 0, .y = 0 }));
    try testing.expectError(error.InvalidValue, validateMouse(.{ .action = 0, .button = c.GHOSTTY_MOUSE_BUTTON_ELEVEN + 1, .mods = 0, .x = 0, .y = 0 }));
    try testing.expectError(error.InvalidValue, validateMouse(.{ .action = 0, .button = 1, .mods = 0, .x = std.math.nan(f32), .y = 0 }));
    try testing.expectError(error.InvalidValue, validateMouse(.{ .action = 0, .button = 1, .mods = 0, .x = 0, .y = std.math.inf(f32) }));
}
