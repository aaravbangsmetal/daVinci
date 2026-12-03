//! The pinned engine's snapshot stream, split into bounded transport chunks.
const std = @import("std");
const c = @import("engine_c");
const engine_result = @import("engine-result.zig");

const Error = engine_result.Error;
const check = engine_result.check;

pub const chunk_bytes = 64 * 1024;

/// The caller owns these bytes. Each chunk except the last is full.
pub const Encoded = struct {
    allocator: std.mem.Allocator,
    chunks: std.ArrayList([]u8) = .empty,
    len: usize = 0,

    pub fn deinit(self: *Encoded) void {
        for (self.chunks.items) |buffer| self.allocator.free(buffer);
        self.chunks.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn chunkCount(self: *const Encoded) usize {
        return self.chunks.items.len;
    }

    /// Borrow a chunk until deinit. The final chunk may be short.
    pub fn chunk(self: *const Encoded, index: usize) []const u8 {
        const offset = index * chunk_bytes;
        const length = @min(self.len - offset, chunk_bytes);
        return self.chunks.items[index][0..length];
    }

    /// Drop everything after the first `length` bytes. The retained chunks
    /// keep their allocation, so a READY prefix costs only the bytes sent.
    pub fn keepPrefix(self: *Encoded, length: usize) void {
        std.debug.assert(length <= self.len);
        const retained = if (length == 0) 0 else (length - 1) / chunk_bytes + 1;
        for (self.chunks.items[retained..]) |buffer| self.allocator.free(buffer);
        self.chunks.shrinkRetainingCapacity(retained);
        self.len = length;
    }

    /// Copy the encoded stream into one contiguous caller-owned buffer so a
    /// decoder can borrow it.
    pub fn flatten(self: *const Encoded, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        const bytes = try allocator.alloc(u8, self.len);
        errdefer allocator.free(bytes);
        var end: usize = 0;
        for (0..self.chunkCount()) |index| {
            const part = self.chunk(index);
            @memcpy(bytes[end..][0..part.len], part);
            end += part.len;
        }
        std.debug.assert(end == bytes.len);
        return bytes;
    }
};

pub const Step = union(enum) {
    history_page: usize,
    image_pixels: usize,
    finished,
};

pub fn encode(terminal: c.GhosttyTerminal, allocator: std.mem.Allocator, max_bytes: usize) Error!Encoded {
    var writer: Writer = .{
        .encoded = .{ .allocator = allocator },
        .max_bytes = max_bytes,
    };
    errdefer writer.encoded.deinit();
    const result = c.ghostty_snapshot_encode(terminal, .{ .write = Writer.write, .userdata = &writer });
    if (writer.failure) |failure| return failure;
    try check(result);
    return writer.encoded;
}

const Writer = struct {
    encoded: Encoded,
    max_bytes: usize,
    failure: ?Error = null,

    fn write(context: ?*anyopaque, data: [*c]const u8, length: usize) callconv(.c) bool {
        const self: *Writer = @ptrCast(@alignCast(context));
        if (self.failure != null) return false;
        self.append(data[0..length]) catch |err| {
            self.failure = err;
            return false;
        };
        return true;
    }

    fn append(self: *Writer, bytes: []const u8) Error!void {
        const encoded = &self.encoded;
        if (bytes.len > self.max_bytes - encoded.len) return error.LimitExceeded;

        var remaining = bytes;
        while (remaining.len != 0) {
            const offset = encoded.len % chunk_bytes;
            if (offset == 0) {
                const capacity = @min(chunk_bytes, self.max_bytes - encoded.len);
                const buffer = try encoded.allocator.alloc(u8, capacity);
                errdefer encoded.allocator.free(buffer);
                try encoded.chunks.append(encoded.allocator, buffer);
            }
            const buffer = encoded.chunks.items[encoded.chunks.items.len - 1];
            const length = @min(buffer.len - offset, remaining.len);
            @memcpy(buffer[offset..][0..length], remaining[0..length]);
            encoded.len += length;
            remaining = remaining[length..];
        }
    }
};

pub const Decoder = struct {
    handle: c.GhosttySnapshotDecoder = null,
    source_length: usize,

    pub fn init(
        allocator: *const c.GhosttyAllocator,
        bytes: []const u8,
        continuation_bytes: usize,
        image_bytes_per_screen: u64,
    ) Error!Decoder {
        var self: Decoder = .{ .source_length = bytes.len };
        try check(c.ghostty_snapshot_decoder_new_buf(allocator, &self.handle, bytes.ptr, bytes.len));
        errdefer self.deinit();
        if (self.handle == null) return error.UnexpectedEngineResult;
        const enabled = true;
        try self.set(c.GHOSTTY_SNAPSHOT_DECODER_OPT_MAX_CONTINUATION_BYTES, &continuation_bytes);
        try self.set(c.GHOSTTY_SNAPSHOT_DECODER_OPT_RETAIN_CONTINUATION, &enabled);
        try self.set(c.GHOSTTY_SNAPSHOT_DECODER_OPT_COMPRESS_HISTORY, &enabled);
        try self.set(c.GHOSTTY_SNAPSHOT_DECODER_OPT_KITTY_IMAGE_STORAGE_LIMIT, &image_bytes_per_screen);
        return self;
    }

    pub fn deinit(self: Decoder) void {
        c.ghostty_snapshot_decoder_free(self.handle);
    }

    pub fn ready(self: Decoder, terminal: *c.GhosttyTerminal) Error!void {
        try check(c.ghostty_snapshot_decoder_ready(self.handle, terminal));
        if (terminal.* == null) return error.UnexpectedEngineResult;
    }

    pub fn next(self: Decoder) Error!Step {
        const result = c.ghostty_snapshot_decoder_next(self.handle);
        if (result == c.GHOSTTY_NO_VALUE) {
            const consumed = try self.get(usize, c.GHOSTTY_SNAPSHOT_DECODER_DATA_SOURCE_OFFSET);
            if (consumed != self.source_length) return error.InvalidValue;
            return .finished;
        }
        try check(result);
        return switch (try self.get(c.GhosttySnapshotDecoderProgressKind, c.GHOSTTY_SNAPSHOT_DECODER_DATA_PROGRESS_KIND)) {
            c.GHOSTTY_SNAPSHOT_DECODER_PROGRESS_KIND_PAGE => .{
                .history_page = try self.get(usize, c.GHOSTTY_SNAPSHOT_DECODER_DATA_PROGRESS_ROWS),
            },
            c.GHOSTTY_SNAPSHOT_DECODER_PROGRESS_KIND_IMAGE => .{
                .image_pixels = try self.get(usize, c.GHOSTTY_SNAPSHOT_DECODER_DATA_PROGRESS_IMAGE_BYTES),
            },
            else => error.UnexpectedEngineResult,
        };
    }

    fn set(self: Decoder, option: c.GhosttySnapshotDecoderOption, value: *const anyopaque) Error!void {
        try check(c.ghostty_snapshot_decoder_set(self.handle, option, value));
    }

    fn get(self: Decoder, comptime T: type, data: c.GhosttySnapshotDecoderData) Error!T {
        var value: T = undefined;
        try check(c.ghostty_snapshot_decoder_get(self.handle, data, &value));
        return value;
    }
};

/// Length of the renderable prefix of a complete snapshot. The decoder
/// validates the bytes through READY and reports how many source bytes it
/// consumed, so the boundary is a verified decode of the pinned format rather
/// than a layout assumption.
pub fn readyLength(
    allocator: *const c.GhosttyAllocator,
    bytes: []const u8,
    continuation_bytes: usize,
    image_bytes_per_screen: u64,
) Error!usize {
    if (bytes.len == 0) return error.InvalidValue;
    var decoder = try Decoder.init(allocator, bytes, continuation_bytes, image_bytes_per_screen);
    defer decoder.deinit();
    var terminal: c.GhosttyTerminal = null;
    defer if (terminal != null) c.ghostty_terminal_free(terminal);
    try decoder.ready(&terminal);
    const consumed = try decoder.get(usize, c.GHOSTTY_SNAPSHOT_DECODER_DATA_SOURCE_OFFSET);
    if (consumed == 0 or consumed > bytes.len) return error.InvalidValue;
    return consumed;
}
