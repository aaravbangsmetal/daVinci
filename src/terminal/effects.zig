const std = @import("std");
const theme = @import("theme.zig");

pub const Progress = struct {
    pub const State = enum { remove, set, failed, indeterminate, paused };
    state: State,
    percent: ?u8,

    /// -1 means the program omitted the percentage. A value above 100 is
    /// clamped so a malformed report can never leave the contract's range.
    pub fn percentFromReport(value: i8) ?u8 {
        if (value < 0) return null;
        return @min(@as(u8, @intCast(value)), 100);
    }

    /// The names `pane.info` uses. A remove report is never stored, so it
    /// has no contract name.
    pub fn controlName(state: State) ?[]const u8 {
        return switch (state) {
            .set => "normal",
            .failed => "error",
            .indeterminate => "indeterminate",
            .paused => "paused",
            .remove => null,
        };
    }
};

pub const SemanticPrompt = union(enum) {
    pub const Kind = enum { primary, right, continuation, secondary };
    prompt_start: Kind,
    input_start,
    output_start: []const u8,
    command_end: struct { exit_code: ?i32, description: []const u8 },
};

pub const Effect = union(enum) {
    title: []const u8,
    cwd: []const u8,
    bell,
    notification: struct { title: []const u8, body: []const u8 },
    progress: Progress,
    semantic_prompt: SemanticPrompt,
    render_hold: bool,
};

/// A daemon-issued live view identity. Use identities that are never reused.
pub const ViewToken = u128;

pub const ClipboardWrite = struct {
    pub const Location = enum { standard, selection, primary };
    pub const Content = struct { mime: []const u8, data: []const u8 };

    location: Location,
    /// One atomic update. No representations means clear the clipboard.
    contents: []const Content,
};

/// Invoked only by drain, after the engine returns. Payloads are owned by the
/// queue and valid only during the sink call. Sinks enqueue work and return
/// without blocking. The clipboard sink must address only the supplied view.
pub const Sinks = struct {
    context: *anyopaque,
    reply: *const fn (*anyopaque, []const u8) void,
    effect: *const fn (*anyopaque, Effect) void,
    clipboard_write: *const fn (*anyopaque, ViewToken, ClipboardWrite) void,
};

pub const Drain = struct {
    /// An incomplete reply stream must be treated as a failed input operation.
    reply_overflow: bool,
    dropped_effects: usize,
    /// Current engine state, even if a hold transition missed the queue.
    render_held: bool,
    /// The program performed a full reset (RIS) during this mutation. A
    /// callback cannot enqueue a plain effect without a new variant, so the
    /// owner clears its own program state after the drain.
    reset: bool = false,
};

/// Holds everything the engine produced during one mutation. Callbacks only
/// copy and append; the owner drains after `write` returns, so a sink never
/// runs inside the engine and cannot re-enter it.
///
/// Overrun policy: when an event slot or payload byte runs out, the new effect
/// is dropped and counted in `dropped_effects`, while earlier events keep
/// their order. A reply that cannot be staged sets `reply_overflow` because a
/// truncated reply corrupts the child's input; the owner must treat that
/// mutation as failed. Clipboard writes are refused before staging any bytes
/// so a half-written atomic update never reaches a sink. `render_held` always
/// follows the engine's latest hold state, even when that transition could not
/// be queued, so a renderer can recover at drain.
pub const Queue = struct {
    pub const reply_limit = 1024 * 1024;
    pub const payload_limit = 128 * 1024;
    pub const event_limit = 128;
    pub const title_limit = 1024;
    pub const path_limit = 4096;
    pub const text_limit = 4096;
    pub const clipboard_limit = 64 * 1024;
    pub const clipboard_mime_limit = 128;
    pub const clipboard_parts_limit = 8;

    const Event = union(enum) {
        reply: []const u8,
        general: Effect,
        clipboard: struct { target: ViewToken, write: ClipboardWrite },
    };

    replies: []u8,
    payload: []u8,
    events: [event_limit]Event = undefined,
    clipboard_parts: [event_limit]ClipboardWrite.Content = undefined,
    event_count: usize = 0,
    clipboard_part_count: usize = 0,
    reply_len: usize = 0,
    payload_len: usize = 0,
    reply_overflow: bool = false,
    dropped_effects: usize = 0,
    render_held: bool = false,
    reset_pending: bool = false,
    active_view: ?ViewToken = null,
    /// The scheme the authority last declared. A queued authority's color
    /// scheme callback reads it; a mirror has no queue and never answers.
    color_scheme: theme.Scheme = .light,

    /// The queue must keep a stable address while it contains events.
    pub fn init(allocator: std.mem.Allocator) !*Queue {
        const self = try allocator.create(Queue);
        errdefer allocator.destroy(self);
        const replies = try allocator.alloc(u8, reply_limit);
        errdefer allocator.free(replies);
        const payload = try allocator.alloc(u8, payload_limit);
        self.* = .{ .replies = replies, .payload = payload };
        return self;
    }

    pub fn deinit(self: *Queue, allocator: std.mem.Allocator) void {
        allocator.free(self.payload);
        allocator.free(self.replies);
        allocator.destroy(self);
    }

    /// Clipboard writes are addressed to the view that is active when they
    /// arrive. Drain drops a write whose view is no longer active.
    pub fn setActiveView(self: *Queue, view: ?ViewToken) void {
        self.active_view = view;
    }

    pub fn appendReply(self: *Queue, bytes: []const u8) void {
        if (self.reply_overflow) return;
        if (self.event_count == event_limit or bytes.len > self.replies.len - self.reply_len) {
            self.reply_overflow = true;
            return;
        }
        const start = self.reply_len;
        @memcpy(self.replies[start..][0..bytes.len], bytes);
        self.reply_len = start + bytes.len;
        self.events[self.event_count] = .{ .reply = self.replies[start..self.reply_len] };
        self.event_count += 1;
    }

    fn copy(self: *Queue, bytes: []const u8) []const u8 {
        const owned = self.payload[self.payload_len..][0..bytes.len];
        @memcpy(owned, bytes);
        self.payload_len += bytes.len;
        return owned;
    }

    fn fits(self: *const Queue, bytes: usize) bool {
        return self.event_count < event_limit and bytes <= self.payload.len - self.payload_len;
    }

    pub fn drop(self: *Queue) void {
        self.dropped_effects +|= 1;
    }

    pub fn append(self: *Queue, value: Effect) void {
        switch (value) {
            .render_hold => |held| self.render_held = held,
            else => {},
        }

        const lengths, const limits = switch (value) {
            .title => |title| .{ [2]usize{ title.len, 0 }, [2]usize{ title_limit, 0 } },
            .cwd => |cwd| .{ [2]usize{ cwd.len, 0 }, [2]usize{ path_limit, 0 } },
            .notification => |n| .{ [2]usize{ n.title.len, n.body.len }, [2]usize{ title_limit, text_limit } },
            .semantic_prompt => |p| .{ [2]usize{ switch (p) {
                .output_start => |command| command.len,
                .command_end => |end| end.description.len,
                else => 0,
            }, 0 }, [2]usize{ text_limit, 0 } },
            .bell, .progress, .render_hold => .{ [2]usize{ 0, 0 }, [2]usize{ 0, 0 } },
        };
        if (lengths[0] > limits[0] or lengths[1] > limits[1] or !self.fits(lengths[0] + lengths[1])) {
            self.drop();
            return;
        }

        const owned: Effect = switch (value) {
            .title => |title| .{ .title = self.copy(title) },
            .cwd => |cwd| .{ .cwd = self.copy(cwd) },
            .notification => |n| .{ .notification = .{ .title = self.copy(n.title), .body = self.copy(n.body) } },
            .semantic_prompt => |p| .{ .semantic_prompt = switch (p) {
                .output_start => |command| .{ .output_start = self.copy(command) },
                .command_end => |end| .{ .command_end = .{
                    .exit_code = end.exit_code,
                    .description = self.copy(end.description),
                } },
                else => p,
            } },
            else => value,
        };
        self.events[self.event_count] = .{ .general = owned };
        self.event_count += 1;
    }

    pub fn appendClipboard(self: *Queue, write: ClipboardWrite) enum { accepted, inactive, too_large, full } {
        const target = self.active_view orelse return .inactive;
        if (write.contents.len > clipboard_parts_limit) {
            self.drop();
            return .too_large;
        }

        var size: usize = 0;
        for (write.contents) |part| {
            if (part.mime.len > clipboard_mime_limit or part.data.len > clipboard_limit) {
                self.drop();
                return .too_large;
            }
            // Both lengths are bounded above, so the sum cannot overflow.
            const part_size = part.mime.len + part.data.len;
            if (part_size > clipboard_limit - size) {
                self.drop();
                return .too_large;
            }
            size += part_size;
        }
        if (!self.fits(size) or write.contents.len > event_limit - self.clipboard_part_count) {
            self.drop();
            return .full;
        }

        const start = self.clipboard_part_count;
        for (write.contents) |part| {
            self.clipboard_parts[self.clipboard_part_count] = .{
                .mime = self.copy(part.mime),
                .data = self.copy(part.data),
            };
            self.clipboard_part_count += 1;
        }
        self.events[self.event_count] = .{ .clipboard = .{
            .target = target,
            .write = .{ .location = write.location, .contents = self.clipboard_parts[start..self.clipboard_part_count] },
        } };
        self.event_count += 1;
        return .accepted;
    }

    pub fn drain(self: *Queue, sinks: Sinks) Drain {
        var dropped = self.dropped_effects;
        for (self.events[0..self.event_count]) |event| switch (event) {
            .reply => |bytes| sinks.reply(sinks.context, bytes),
            .general => |effect| sinks.effect(sinks.context, effect),
            .clipboard => |request| {
                if (self.active_view == request.target) {
                    sinks.clipboard_write(sinks.context, request.target, request.write);
                } else {
                    dropped +|= 1;
                }
            },
        };

        const result: Drain = .{
            .reply_overflow = self.reply_overflow,
            .dropped_effects = dropped,
            .render_held = self.render_held,
            .reset = self.reset_pending,
        };
        self.event_count = 0;
        self.clipboard_part_count = 0;
        self.reply_len = 0;
        self.reply_overflow = false;
        self.payload_len = 0;
        self.dropped_effects = 0;
        self.reset_pending = false;
        return result;
    }
};

test "a full reset flag survives an overrun and clears on drain" {
    const Noop = struct {
        fn reply(_: *anyopaque, _: []const u8) void {}
        fn effect(_: *anyopaque, _: Effect) void {}
        fn clipboard(_: *anyopaque, _: ViewToken, _: ClipboardWrite) void {}
    };
    const sinks: Sinks = .{
        .context = undefined,
        .reply = Noop.reply,
        .effect = Noop.effect,
        .clipboard_write = Noop.clipboard,
    };
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    for (0..Queue.event_limit) |_| queue.append(.bell);
    queue.reset_pending = true;
    const first = queue.drain(sinks);
    try std.testing.expect(first.reset);
    const second = queue.drain(sinks);
    try std.testing.expect(!second.reset);
}

test "progress percent stays inside the contract range" {
    try std.testing.expectEqual(@as(?u8, null), Progress.percentFromReport(-1));
    try std.testing.expectEqual(@as(?u8, 0), Progress.percentFromReport(0));
    try std.testing.expectEqual(@as(?u8, 50), Progress.percentFromReport(50));
    try std.testing.expectEqual(@as(?u8, 100), Progress.percentFromReport(100));
    try std.testing.expectEqual(@as(?u8, 100), Progress.percentFromReport(127));
}

test "progress states use the pane.info names" {
    try std.testing.expectEqualStrings("normal", Progress.controlName(.set).?);
    try std.testing.expectEqualStrings("error", Progress.controlName(.failed).?);
    try std.testing.expectEqualStrings("indeterminate", Progress.controlName(.indeterminate).?);
    try std.testing.expectEqualStrings("paused", Progress.controlName(.paused).?);
    try std.testing.expect(Progress.controlName(.remove) == null);
}

test "queue init reports allocation failure" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    try std.testing.expectError(error.OutOfMemory, Queue.init(failing.allocator()));
}

test "reply limit marks the reply stream incomplete" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    const full = try std.testing.allocator.alloc(u8, Queue.reply_limit);
    defer std.testing.allocator.free(full);
    @memset(full, 'x');
    queue.appendReply(full);
    queue.appendReply("y");

    try std.testing.expect(queue.reply_overflow);
    try std.testing.expectEqual(@as(usize, 1), queue.event_count);
    try std.testing.expectEqual(@as(usize, 0), queue.dropped_effects);
}

test "title limit drops oversized titles" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    const oversized = try std.testing.allocator.alloc(u8, Queue.title_limit + 1);
    defer std.testing.allocator.free(oversized);
    @memset(oversized, 't');
    queue.append(.{ .title = oversized });

    try std.testing.expectEqual(@as(usize, 0), queue.event_count);
    try std.testing.expectEqual(@as(usize, 1), queue.dropped_effects);
}

test "cwd limit drops oversized paths" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    const oversized = try std.testing.allocator.alloc(u8, Queue.path_limit + 1);
    defer std.testing.allocator.free(oversized);
    @memset(oversized, '/');
    queue.append(.{ .cwd = oversized });

    try std.testing.expectEqual(@as(usize, 0), queue.event_count);
    try std.testing.expectEqual(@as(usize, 1), queue.dropped_effects);
}

test "bell limit drops effects beyond the event slots" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    for (0..Queue.event_limit + 1) |_| queue.append(.bell);

    try std.testing.expectEqual(@as(usize, Queue.event_limit), queue.event_count);
    try std.testing.expectEqual(@as(usize, 1), queue.dropped_effects);
}

test "notification limits bound the title and the body" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    const oversized_title = try std.testing.allocator.alloc(u8, Queue.title_limit + 1);
    defer std.testing.allocator.free(oversized_title);
    @memset(oversized_title, 't');
    queue.append(.{ .notification = .{ .title = oversized_title, .body = "body" } });

    const oversized_body = try std.testing.allocator.alloc(u8, Queue.text_limit + 1);
    defer std.testing.allocator.free(oversized_body);
    @memset(oversized_body, 'b');
    queue.append(.{ .notification = .{ .title = "title", .body = oversized_body } });

    try std.testing.expectEqual(@as(usize, 0), queue.event_count);
    try std.testing.expectEqual(@as(usize, 2), queue.dropped_effects);
}

test "progress limit drops effects beyond the event slots" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    for (0..Queue.event_limit + 1) |_| queue.append(.{ .progress = .{ .state = .set, .percent = 50 } });

    try std.testing.expectEqual(@as(usize, Queue.event_limit), queue.event_count);
    try std.testing.expectEqual(@as(usize, 1), queue.dropped_effects);
}

test "semantic prompt limit bounds carried text" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    const oversized = try std.testing.allocator.alloc(u8, Queue.text_limit + 1);
    defer std.testing.allocator.free(oversized);
    @memset(oversized, 'c');
    queue.append(.{ .semantic_prompt = .{ .output_start = oversized } });
    queue.append(.{ .semantic_prompt = .{ .command_end = .{ .exit_code = 1, .description = oversized } } });

    try std.testing.expectEqual(@as(usize, 0), queue.event_count);
    try std.testing.expectEqual(@as(usize, 2), queue.dropped_effects);
}

test "clipboard limits bound parts, mime, bytes and the active view" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    try std.testing.expectEqual(.inactive, queue.appendClipboard(.{ .location = .standard, .contents = &.{} }));

    queue.setActiveView(7);
    var too_many: [Queue.clipboard_parts_limit + 1]ClipboardWrite.Content = undefined;
    for (&too_many) |*part| part.* = .{ .mime = "text/plain", .data = "x" };
    try std.testing.expectEqual(.too_large, queue.appendClipboard(.{ .location = .standard, .contents = &too_many }));

    const long_mime = try std.testing.allocator.alloc(u8, Queue.clipboard_mime_limit + 1);
    defer std.testing.allocator.free(long_mime);
    @memset(long_mime, 'm');
    try std.testing.expectEqual(.too_large, queue.appendClipboard(.{
        .location = .standard,
        .contents = &.{.{ .mime = long_mime, .data = "x" }},
    }));

    const long_data = try std.testing.allocator.alloc(u8, Queue.clipboard_limit + 1);
    defer std.testing.allocator.free(long_data);
    @memset(long_data, 'd');
    try std.testing.expectEqual(.too_large, queue.appendClipboard(.{
        .location = .standard,
        .contents = &.{.{ .mime = "text/plain", .data = long_data }},
    }));

    try std.testing.expectEqual(@as(usize, 0), queue.event_count);
    try std.testing.expectEqual(@as(usize, 3), queue.dropped_effects);
}

test "render hold state survives an overrun" {
    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);

    for (0..Queue.event_limit) |_| queue.append(.bell);
    queue.append(.{ .render_hold = true });

    try std.testing.expect(queue.render_held);
    try std.testing.expectEqual(@as(usize, Queue.event_limit), queue.event_count);
    try std.testing.expectEqual(@as(usize, 1), queue.dropped_effects);
}

test "drain delivers effects in engine order exactly once" {
    const Recorder = struct {
        const Kind = enum { reply, title, bell, clipboard };
        count: usize = 0,
        kinds: [4]Kind = undefined,
        title: [16]u8 = undefined,
        title_len: usize = 0,

        fn sinks(self: *@This()) Sinks {
            return .{ .context = self, .reply = reply, .effect = effect, .clipboard_write = clipboard };
        }

        fn push(self: *@This(), kind: Kind) void {
            self.kinds[self.count] = kind;
            self.count += 1;
        }

        fn reply(context: *anyopaque, bytes: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            std.debug.assert(bytes.len != 0);
            self.push(.reply);
        }

        fn effect(context: *anyopaque, value: Effect) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            switch (value) {
                .title => |value_title| {
                    const len = @min(value_title.len, self.title.len);
                    @memcpy(self.title[0..len], value_title[0..len]);
                    self.title_len = len;
                    self.push(.title);
                },
                .bell => self.push(.bell),
                else => unreachable,
            }
        }

        fn clipboard(context: *anyopaque, _: ViewToken, _: ClipboardWrite) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.push(.clipboard);
        }
    };

    const queue = try Queue.init(std.testing.allocator);
    defer queue.deinit(std.testing.allocator);
    queue.setActiveView(1);

    queue.appendReply("R");
    queue.append(.{ .title = "T" });
    queue.append(.bell);
    _ = queue.appendClipboard(.{ .location = .standard, .contents = &.{.{ .mime = "text/plain", .data = "C" }} });

    var recorder: Recorder = .{};
    const first = queue.drain(recorder.sinks());
    try std.testing.expectEqual(@as(usize, 4), recorder.count);
    try std.testing.expectEqualSlices(Recorder.Kind, &.{ .reply, .title, .bell, .clipboard }, recorder.kinds[0..recorder.count]);
    try std.testing.expectEqualStrings("T", recorder.title[0..recorder.title_len]);
    try std.testing.expect(!first.reply_overflow);
    try std.testing.expectEqual(@as(usize, 0), first.dropped_effects);

    const second = queue.drain(recorder.sinks());
    try std.testing.expectEqual(@as(usize, 4), recorder.count);
    try std.testing.expectEqual(@as(usize, 0), second.dropped_effects);
}
