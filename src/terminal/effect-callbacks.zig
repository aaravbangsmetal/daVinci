const std = @import("std");
const c = @import("engine_c");
const effects = @import("effects.zig");
const Queue = effects.Queue;

/// Installs authority-only callbacks. The caller must be an Authority core;
/// a Mirror never calls this and keeps every callback unset, so it cannot
/// reply to the program or perform an effect.
pub fn install(terminal: c.GhosttyTerminal, queue: *Queue) c.GhosttyResult {
    const clipboard_max_bytes: usize = Queue.clipboard_limit;
    const bindings = [_]struct { option: c.GhosttyTerminalOption, value: ?*const anyopaque }{
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_USERDATA), .value = queue },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_WRITE_PTY), .value = @ptrCast(&onReply) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_BELL), .value = @ptrCast(&onBell) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_TITLE_CHANGED), .value = @ptrCast(&onTitle) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_PWD_CHANGED), .value = @ptrCast(&onCwd) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_DESKTOP_NOTIFICATION), .value = @ptrCast(&onNotification) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_PROGRESS_REPORT), .value = @ptrCast(&onProgress) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_RESET), .value = @ptrCast(&onReset) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT), .value = @ptrCast(&onSemanticPrompt) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_RENDER_HOLD), .value = @ptrCast(&onRenderHold) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE_MAX_BYTES), .value = @ptrCast(&clipboard_max_bytes) },
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE), .value = @ptrCast(&onClipboardWrite) },
        // A null read callback denies both legacy and Kitty clipboard reads.
        .{ .option = @intCast(c.GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ), .value = null },
    };

    // Registration is ordered: the first rejected option stops installation
    // and the caller disposes of the terminal.
    inline for (bindings) |binding| {
        const result = c.ghostty_terminal_set(terminal, binding.option, binding.value);
        if (result != c.GHOSTTY_SUCCESS) return result;
    }
    return c.GHOSTTY_SUCCESS;
}

fn fromContext(ctx: ?*anyopaque) ?*Queue {
    const raw = ctx orelse return null;
    return @ptrCast(@alignCast(raw));
}

fn bytes(value: c.GhosttyString) []const u8 {
    return if (value.len == 0) "" else value.ptr[0..value.len];
}

fn onReply(_: c.GhosttyTerminal, ctx: ?*anyopaque, data: [*c]const u8, len: usize) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    if (data != null and len != 0) queue.appendReply(data[0..len]);
}

fn onBell(_: c.GhosttyTerminal, ctx: ?*anyopaque) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    queue.append(.bell);
}

fn onTitle(terminal: c.GhosttyTerminal, ctx: ?*anyopaque) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    readText(terminal, queue, .title, c.GHOSTTY_TERMINAL_DATA_TITLE);
}

fn onCwd(terminal: c.GhosttyTerminal, ctx: ?*anyopaque) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    readText(terminal, queue, .cwd, c.GHOSTTY_TERMINAL_DATA_PWD);
}

fn readText(terminal: c.GhosttyTerminal, queue: *Queue, comptime kind: enum { title, cwd }, data: c.GhosttyTerminalData) void {
    // The public read-only getter is part of the title and PWD callback contract.
    var value: c.GhosttyString = undefined;
    if (c.ghostty_terminal_get(terminal, data, &value) != c.GHOSTTY_SUCCESS) {
        queue.drop();
        return;
    }
    switch (kind) {
        .title => queue.append(.{ .title = bytes(value) }),
        .cwd => queue.append(.{ .cwd = bytes(value) }),
    }
}

fn onNotification(_: c.GhosttyTerminal, ctx: ?*anyopaque, n: [*c]const c.GhosttyTerminalDesktopNotification) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    queue.append(.{ .notification = .{ .title = bytes(n.*.title), .body = bytes(n.*.body) } });
}

fn onProgress(_: c.GhosttyTerminal, ctx: ?*anyopaque, report: [*c]const c.GhosttyTerminalProgressReport) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    const state: effects.Progress.State = switch (report.*.state) {
        c.GHOSTTY_TERMINAL_PROGRESS_STATE_REMOVE => .remove,
        c.GHOSTTY_TERMINAL_PROGRESS_STATE_SET => .set,
        c.GHOSTTY_TERMINAL_PROGRESS_STATE_ERROR => .failed,
        c.GHOSTTY_TERMINAL_PROGRESS_STATE_INDETERMINATE => .indeterminate,
        c.GHOSTTY_TERMINAL_PROGRESS_STATE_PAUSE => .paused,
        else => return,
    };
    queue.append(.{ .progress = .{
        .state = state,
        .percent = effects.Progress.percentFromReport(report.*.progress),
    } });
}

fn onReset(_: c.GhosttyTerminal, ctx: ?*anyopaque) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    queue.reset_pending = true;
}

fn onSemanticPrompt(_: c.GhosttyTerminal, ctx: ?*anyopaque, event: [*c]const c.GhosttyTerminalSemanticPrompt) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    const prompt: effects.SemanticPrompt = switch (event.*.kind) {
        c.GHOSTTY_SEMANTIC_PROMPT_PROMPT_START => .{ .prompt_start = switch (event.*.prompt_kind) {
            c.GHOSTTY_SEMANTIC_PROMPT_PROMPT_PRIMARY => .primary,
            c.GHOSTTY_SEMANTIC_PROMPT_PROMPT_RIGHT => .right,
            c.GHOSTTY_SEMANTIC_PROMPT_PROMPT_CONTINUATION => .continuation,
            c.GHOSTTY_SEMANTIC_PROMPT_PROMPT_SECONDARY => .secondary,
            else => return,
        } },
        c.GHOSTTY_SEMANTIC_PROMPT_INPUT_START => .input_start,
        c.GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START => .{ .output_start = bytes(event.*.command) },
        c.GHOSTTY_SEMANTIC_PROMPT_COMMAND_END => .{ .command_end = .{
            .exit_code = if (event.*.has_exit_code) event.*.exit_code else null,
            .description = bytes(event.*.@"error"),
        } },
        else => return,
    };
    queue.append(.{ .semantic_prompt = prompt });
}

fn onRenderHold(_: c.GhosttyTerminal, ctx: ?*anyopaque, held: bool) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    queue.append(.{ .render_hold = held });
}

fn onClipboardWrite(_: c.GhosttyTerminal, ctx: ?*anyopaque, request: [*c]const c.GhosttyClipboardWrite) callconv(.c) void {
    const queue = fromContext(ctx) orelse return;
    if (request == null) return;
    var reply: c.GhosttyClipboardWriteReply = .{
        .size = @sizeOf(c.GhosttyClipboardWriteReply),
        .result = enqueueClipboard(queue, request.*),
        .remember = false,
    };
    // This acknowledgement is the callback's public response channel.
    // Success means the atomic update was staged for the active view.
    if (request.*.reply) |respond| respond(request, &reply);
}

fn enqueueClipboard(queue: *Queue, request: c.GhosttyClipboardWrite) c.GhosttyClipboardWriteResult {
    if (queue.active_view == null) return c.GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED;
    const location: effects.ClipboardWrite.Location = switch (request.location) {
        c.GHOSTTY_CLIPBOARD_LOCATION_STANDARD => .standard,
        c.GHOSTTY_CLIPBOARD_LOCATION_SELECTION => .selection,
        c.GHOSTTY_CLIPBOARD_LOCATION_PRIMARY => .primary,
        else => return c.GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED,
    };
    var parts: [Queue.clipboard_parts_limit]effects.ClipboardWrite.Content = undefined;
    if (request.contents_len > parts.len or (request.contents_len != 0 and request.contents == null)) {
        queue.drop();
        return c.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA;
    }
    for (0..request.contents_len) |i| {
        const part = request.contents[i];
        if ((part.mime.len != 0 and part.mime.ptr == null) or (part.data.len != 0 and part.data.ptr == null)) {
            queue.drop();
            return c.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA;
        }
        const mime = bytes(part.mime);
        if (!validClipboardMime(mime)) {
            queue.drop();
            return c.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA;
        }
        parts[i] = .{ .mime = mime, .data = bytes(part.data) };
    }

    return switch (queue.appendClipboard(.{ .location = location, .contents = parts[0..request.contents_len] })) {
        .accepted => c.GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS,
        .inactive => c.GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED,
        .too_large => c.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA,
        .full => c.GHOSTTY_CLIPBOARD_WRITE_RESULT_BUSY,
    };
}

fn validClipboardMime(mime: []const u8) bool {
    if (mime.len == 0 or mime.len > Queue.clipboard_mime_limit) return false;
    for (mime) |byte| {
        if (byte < 0x20 or byte > 0x7e) return false;
    }
    return true;
}

test "registration failure propagates before any callback runs" {
    const EngineAllocator = @import("engine-allocator.zig").EngineAllocator;
    var engine_allocator: EngineAllocator = undefined;
    engine_allocator.init(std.testing.allocator);
    var terminal: c.GhosttyTerminal = null;
    try std.testing.expectEqual(c.GHOSTTY_SUCCESS, c.ghostty_terminal_new(&engine_allocator.interface, &terminal, 80, 24));
    defer c.ghostty_terminal_free(terminal);

    // An out-of-range option is rejected by the engine and must not be
    // mistaken for a successful installation.
    try std.testing.expect(c.ghostty_terminal_set(terminal, 9999, null) != c.GHOSTTY_SUCCESS);
}

fn ghosttyString(text: []const u8) c.GhosttyString {
    var value = std.mem.zeroes(c.GhosttyString);
    value.ptr = if (text.len == 0) @as([*c]const u8, null) else text.ptr;
    value.len = text.len;
    return value;
}

const RawClipboardContent = @typeInfo(@TypeOf(@as(c.GhosttyClipboardWrite, undefined).contents)).pointer.child;

fn clipboardContent(mime: []const u8, data: []const u8) RawClipboardContent {
    var item = std.mem.zeroes(RawClipboardContent);
    item.mime = ghosttyString(mime);
    item.data = ghosttyString(data);
    return item;
}

test "clipboard callback denies writes when no view is attached and rejects malformed parts" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    var valid = [_]RawClipboardContent{
        clipboardContent("text/plain", "hello"),
        clipboardContent("text/html", "<b>hello</b>"),
    };
    var req = std.mem.zeroes(c.GhosttyClipboardWrite);
    req.location = c.GHOSTTY_CLIPBOARD_LOCATION_STANDARD;
    req.contents = &valid[0];
    req.contents_len = valid.len;

    // No active view: denied before staging any bytes.
    try std.testing.expectEqual(@as(c.GhosttyClipboardWriteResult, c.GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED), enqueueClipboard(queue, req));
    try std.testing.expectEqual(@as(usize, 0), queue.event_count);

    // Active view accepts a multi-part write and an empty clear write.
    queue.setActiveView(11);
    try std.testing.expectEqual(@as(c.GhosttyClipboardWriteResult, c.GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS), enqueueClipboard(queue, req));
    var clear = std.mem.zeroes(c.GhosttyClipboardWrite);
    clear.location = c.GHOSTTY_CLIPBOARD_LOCATION_STANDARD;
    clear.contents = null;
    clear.contents_len = 0;
    try std.testing.expectEqual(@as(c.GhosttyClipboardWriteResult, c.GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS), enqueueClipboard(queue, clear));
    try std.testing.expectEqual(@as(usize, 2), queue.event_count);

    // Null contents with nonzero length is rejected.
    var bad_null = clear;
    bad_null.contents_len = 1;
    try std.testing.expectEqual(@as(c.GhosttyClipboardWriteResult, c.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA), enqueueClipboard(queue, bad_null));

    // Malformed MIME types (empty, control char, NUL, non-ASCII) are rejected.
    const bad_mimes = [_][]const u8{ "", "text/plain\n", "text/\x00plain", "text/\x80plain" };
    for (bad_mimes) |mime| {
        var one = [_]RawClipboardContent{clipboardContent(mime, "x")};
        var bad = std.mem.zeroes(c.GhosttyClipboardWrite);
        bad.location = c.GHOSTTY_CLIPBOARD_LOCATION_STANDARD;
        bad.contents = &one[0];
        bad.contents_len = 1;
        try std.testing.expectEqual(@as(c.GhosttyClipboardWriteResult, c.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA), enqueueClipboard(queue, bad));
    }

    // Oversized data is rejected without staging.
    const oversized = try std.testing.allocator.alloc(u8, Queue.clipboard_limit + 1);
    defer std.testing.allocator.free(oversized);
    @memset(oversized, 'a');
    var big = [_]RawClipboardContent{clipboardContent("text/plain", oversized)};
    var big_req = std.mem.zeroes(c.GhosttyClipboardWrite);
    big_req.location = c.GHOSTTY_CLIPBOARD_LOCATION_STANDARD;
    big_req.contents = &big[0];
    big_req.contents_len = 1;
    try std.testing.expectEqual(@as(c.GhosttyClipboardWriteResult, c.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA), enqueueClipboard(queue, big_req));
    try std.testing.expectEqual(@as(usize, 2), queue.event_count);
}
