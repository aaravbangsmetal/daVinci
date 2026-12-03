//! Synchronous formatting of the active screen through the pinned engine API.
const std = @import("std");
const c = @import("engine_c");
const Error = @import("root.zig").Error;
const EngineAllocator = @import("engine-allocator.zig").EngineAllocator;

pub const Format = enum {
    /// Physical rows separated by LF. Trim trailing spaces from each line.
    plain,
    /// Join soft wraps, preserve hard line breaks and trim trailing spaces.
    plain_unwrapped,
    /// Serialize cells and their styles, including styled blanks, with no state extras.
    styled_vt,
};

pub const Range = struct {
    pub const Cell = struct {
        column: u16,
        row: u32,
    };

    /// Zero-based, inclusive endpoints in the active screen, including scrollback.
    /// Resolve these against the current grid before another feed, resize or reset.
    start: Cell,
    end: Cell,
    rectangle: bool = false,
};

pub const Options = struct {
    format: Format,
    /// Maximum bytes returned. Larger output fails with error.LimitExceeded.
    max_bytes: usize,
    /// Use the engine's whole-screen selection by default.
    range: ?Range = null,
    /// Also serialize modes, the cursor, regions, tab stops, keyboard state and
    /// hyperlinks. Used by the differential suite to compare semantic state
    /// without the engine's interned style ids.
    include_state: bool = false,
};

pub fn format(
    terminal: c.GhosttyTerminal,
    allocator: std.mem.Allocator,
    options: Options,
    comptime check: fn (c.GhosttyResult) Error!void,
) Error![]u8 {
    var engine_allocator: EngineAllocator = undefined;
    engine_allocator.init(allocator);
    var formatter: c.GhosttyFormatter = null;
    const created = c.ghostty_formatter_terminal_new(&engine_allocator.interface, &formatter, terminal);
    defer c.ghostty_formatter_free(formatter);
    if (engine_allocator.allocation_failed) return error.OutOfMemory;
    try check(created);
    if (formatter == null) return error.UnexpectedEngineResult;

    const emit: c.GhosttyFormatterFormat = if (options.format == .styled_vt)
        c.GHOSTTY_FORMATTER_FORMAT_VT
    else
        c.GHOSTTY_FORMATTER_FORMAT_PLAIN;
    const unwrap = options.format == .plain_unwrapped;
    const trim = options.format != .styled_vt;
    const extras: c.GhosttyFormatterExtras = if (options.include_state)
        c.GHOSTTY_FORMATTER_EXTRAS_ALL
    else
        c.GHOSTTY_FORMATTER_EXTRAS_NONE;
    try check(c.ghostty_formatter_set(formatter, c.GHOSTTY_FORMATTER_OPT_EMIT, &emit));
    try check(c.ghostty_formatter_set(formatter, c.GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap));
    try check(c.ghostty_formatter_set(formatter, c.GHOSTTY_FORMATTER_OPT_TRIM, &trim));
    try check(c.ghostty_formatter_set(formatter, c.GHOSTTY_FORMATTER_OPT_EXTRAS, &extras));
    if (options.range) |range| {
        var selection: c.GhosttySelection = .{ .rectangle = range.rectangle, .start = undefined, .end = undefined };
        try check(c.ghostty_terminal_grid_ref(terminal, screenPoint(range.start), &selection.start));
        try check(c.ghostty_terminal_grid_ref(terminal, screenPoint(range.end), &selection.end));
        try check(c.ghostty_formatter_set(formatter, c.GHOSTTY_FORMATTER_OPT_SELECTION, &selection));
    }

    // Sizing first keeps the output allocation inside the caller's budget.
    // The formatter borrows this terminal and neither pass mutates its cells.
    var needed: usize = 0;
    const measured = c.ghostty_formatter_format_buf(formatter, null, 0, &needed);
    if (engine_allocator.allocation_failed) return error.OutOfMemory;
    if (measured != c.GHOSTTY_OUT_OF_SPACE) {
        try check(measured);
        if (needed != 0) return error.UnexpectedEngineResult;
        return &.{};
    }
    if (needed == 0) return error.UnexpectedEngineResult;
    if (needed > options.max_bytes) return error.LimitExceeded;

    const bytes = try allocator.alloc(u8, needed);
    errdefer allocator.free(bytes);
    var written: usize = 0;
    const result = c.ghostty_formatter_format_buf(formatter, bytes.ptr, bytes.len, &written);
    if (engine_allocator.allocation_failed) return error.OutOfMemory;
    try check(result);
    if (written != bytes.len) return error.UnexpectedEngineResult;
    return bytes;
}

fn screenPoint(cell: Range.Cell) c.GhosttyPoint {
    return .{
        .tag = c.GHOSTTY_POINT_TAG_SCREEN,
        .value = .{ .coordinate = .{ .x = cell.column, .y = cell.row } },
    };
}
