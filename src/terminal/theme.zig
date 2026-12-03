//! Theme values exchanged with the terminal engine.
//!
//! The engine owns the authoritative default colours and the answer to a
//! colour-scheme query. Drawing stays a client concern; a theme change only
//! changes what the engine reports, never the bytes already on screen.

const std = @import("std");

/// One sRGB colour. Values are not premultiplied and never contain alpha.
pub const Rgb = struct {
    r: u8,
    g: u8,
    b: u8,
};

/// Light or dark, matching the engine's GhosttyColorScheme values.
pub const Scheme = enum(u8) {
    light = 0,
    dark = 1,
};

/// A complete embedded theme. The 16 ANSI entries are the only palette
/// indices a program can rely on across terminals; the engine keeps its
/// conventional values for the extended cube and grey ramp.
pub const Theme = struct {
    foreground: Rgb,
    background: Rgb,
    cursor: Rgb,
    palette: [16]Rgb,
    scheme: Scheme,
};

/// Bytes a host writes to the child when the scheme changes. Programs ask
/// for this notification with mode 2031; an empty buffer means the mode is
/// off and nothing may be sent.
pub const report_len = 9;

pub fn reportSequence(scheme: Scheme) [report_len]u8 {
    const digit: u8 = switch (scheme) {
        .light => '2',
        .dark => '1',
    };
    return .{ 0x1b, '[', '?', '9', '9', '7', ';', digit, 'n' };
}

test "report sequence matches the color scheme contract" {
    try std.testing.expectEqualStrings("\x1b[?997;1n", &reportSequence(.dark));
    try std.testing.expectEqualStrings("\x1b[?997;2n", &reportSequence(.light));
}
