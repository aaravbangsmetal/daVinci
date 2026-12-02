const std = @import("std");

pub const Progress = struct {
    pub const State = enum { remove, set, failed, indeterminate, paused };
    state: State,
    percent: ?u8,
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
};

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
        general: Effect,
        clipboard: struct { target: ViewToken, write: ClipboardWrite },
    };

    replies: []u8,
    payload: []u8,
    events: std.BoundedArray(Event, event_limit) = .{},
    clipboard_parts: std.BoundedArray(ClipboardWrite.Content, event_limit) = .{},
    reply_len: usize = 0,
    payload_len: usize = 0,
    reply_overflow: bool = false,
    dropped_effects: usize = 0,
    render_held: bool = false,
    active_view: ?ViewToken = null,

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

    pub fn appendReply(self: *Queue, bytes: []const u8) void {
        if (self.reply_overflow) return;
        if (bytes.len > self.replies.len - self.reply_len) {
            self.reply_overflow = true;
            return;
        }
        @memcpy(self.replies[self.reply_len..][0..bytes.len], bytes);
        self.reply_len += bytes.len;
    }

    fn copy(self: *Queue, bytes: []const u8) []const u8 {
        const owned = self.payload[self.payload_len..][0..bytes.len];
        @memcpy(owned, bytes);
        self.payload_len += bytes.len;
        return owned;
    }

    fn fits(self: *const Queue, bytes: usize) bool {
        return self.events.len < event_limit and bytes <= self.payload.len - self.payload_len;
    }

    pub fn drop(self: *Queue) void {
        self.dropped_effects +|= 1;
    }

    pub fn append(self: *Queue, value: Effect) void {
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
        if (value == .render_hold) self.render_held = value.render_hold;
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
        self.events.appendAssumeCapacity(.{ .general = owned });
    }

    pub fn appendClipboard(self: *Queue, write: ClipboardWrite) enum { accepted, inactive, too_large, full } {
        const target = self.active_view orelse return .inactive;
        if (write.contents.len > clipboard_parts_limit) {
            self.drop();
            return .too_large;
        }

        var size: usize = 0;
        for (write.contents) |part| {
            if (part.mime.len > clipboard_mime_limit or part.data.len > clipboard_limit - size) {
                self.drop();
                return .too_large;
            }
            size += part.data.len;
        }
        for (write.contents) |part| size += part.mime.len;
        if (!self.fits(size) or write.contents.len > event_limit - self.clipboard_parts.len) {
            self.drop();
            return .full;
        }

        const start = self.clipboard_parts.len;
        for (write.contents) |part| {
            self.clipboard_parts.appendAssumeCapacity(.{ .mime = self.copy(part.mime), .data = self.copy(part.data) });
        }
        self.events.appendAssumeCapacity(.{ .clipboard = .{
            .target = target,
            .write = .{ .location = write.location, .contents = self.clipboard_parts.constSlice()[start..] },
        } });
        return .accepted;
    }

    pub fn drain(self: *Queue, sinks: Sinks) Drain {
        if (self.reply_len != 0) sinks.reply(sinks.context, self.replies[0..self.reply_len]);
        var dropped = self.dropped_effects;
        for (self.events.constSlice()) |event| switch (event) {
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
        };
        self.reply_len = 0;
        self.reply_overflow = false;
        self.events.len = 0;
        self.clipboard_parts.len = 0;
        self.payload_len = 0;
        self.dropped_effects = 0;
        return result;
    }
};
