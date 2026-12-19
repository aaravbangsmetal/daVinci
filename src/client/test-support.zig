//! Test-only in-memory transport.
//!
//! It implements the same interface as a socket or pipe pair, with explicit
//! control over chunk sizes, EOF and partial writes. That lets the tests stop
//! a daemon at any byte of any frame without timing or socket-buffer luck.

const std = @import("std");
const protocol = @import("protocol");
const terminal = @import("terminal");
const attach = @import("attach.zig");
const transport_mod = @import("transport.zig");

const testing = std.testing;
const limits = protocol.limits;
const binary = protocol.binary;

pub const Memory = struct {
    allocator: std.mem.Allocator,
    incoming: std.ArrayList(u8) = .empty,
    read_pos: usize = 0,
    read_chunk: usize = std.math.maxInt(usize),
    eof: bool = true,
    outgoing: std.ArrayList(u8) = .empty,
    write_chunk: usize = std.math.maxInt(usize),
    write_fail_after: ?usize = null,
    writes: usize = 0,
    closed: bool = false,

    pub fn init(allocator: std.mem.Allocator) !*Memory {
        const self = try allocator.create(Memory);
        self.* = .{ .allocator = allocator };
        return self;
    }

    pub fn deinit(self: *Memory) void {
        self.incoming.deinit(self.allocator);
        self.outgoing.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn push(self: *Memory, bytes: []const u8) !void {
        try self.incoming.appendSlice(self.allocator, bytes);
    }

    pub fn setEof(self: *Memory, value: bool) void {
        self.eof = value;
    }

    pub fn written(self: *const Memory) []const u8 {
        return self.outgoing.items;
    }

    pub fn clearWritten(self: *Memory) void {
        self.outgoing.clearRetainingCapacity();
        self.writes = 0;
    }

    pub fn transport(self: *Memory) transport_mod.Transport {
        return .{ .context = self, .vtable = &vtable };
    }

    const vtable: transport_mod.VTable = .{
        .read = read,
        .write = write,
        .close = close,
        .read_fd = readFd,
        .write_fd = writeFd,
    };

    fn read(context: *anyopaque, buffer: []u8) transport_mod.Error!usize {
        const self: *Memory = @ptrCast(@alignCast(context));
        if (self.closed) return transport_mod.Error.EndOfStream;
        if (buffer.len == 0) return 0;
        if (self.read_pos >= self.incoming.items.len)
            return if (self.eof) transport_mod.Error.EndOfStream else transport_mod.Error.WouldBlock;

        const take = @min(@min(buffer.len, self.incoming.items.len - self.read_pos), self.read_chunk);
        @memcpy(buffer[0..take], self.incoming.items[self.read_pos..][0..take]);
        self.read_pos += take;
        return take;
    }

    fn write(context: *anyopaque, bytes: []const u8) transport_mod.Error!usize {
        const self: *Memory = @ptrCast(@alignCast(context));
        if (self.closed) return transport_mod.Error.EndOfStream;
        if (bytes.len == 0) return 0;

        var limit = self.write_chunk;
        if (self.write_fail_after) |fail_at| {
            if (self.outgoing.items.len >= fail_at) return transport_mod.Error.EndOfStream;
            limit = @min(limit, fail_at - self.outgoing.items.len);
        }
        const take = @min(bytes.len, limit);
        if (take == 0) return transport_mod.Error.WouldBlock;
        self.outgoing.appendSlice(self.allocator, bytes[0..take]) catch return transport_mod.Error.Failed;
        self.writes += 1;
        return take;
    }

    fn close(context: *anyopaque) void {
        const self: *Memory = @ptrCast(@alignCast(context));
        self.closed = true;
    }

    fn readFd(_: *anyopaque) ?std.c.fd_t {
        return null;
    }

    fn writeFd(_: *anyopaque) ?std.c.fd_t {
        return null;
    }
};

pub const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

pub fn makeSnapshot(
    allocator: std.mem.Allocator,
    view: attach.ViewSize,
    text: []const u8,
) ![]u8 {
    var sink: u8 = 0;
    const authority = try terminal.Authority.init(allocator, view.terminalSize(), .{
        .continuation_bytes = limits.parser_continuation_max,
        .scrollback_bytes = limits.scrollback_per_pane_max,
        .image_bytes = limits.image_data_per_pane_max,
    }, .{ .context = &sink, .reply = NoCallbacks.reply, .effect = NoCallbacks.effect });
    defer authority.deinit();
    try authority.write(text);
    var encoded = try authority.encodeSnapshot(allocator, 4 * 1024 * 1024);
    defer encoded.deinit();

    const bytes = try allocator.alloc(u8, encoded.len);
    var offset: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[offset..][0..chunk.len], chunk);
        offset += chunk.len;
    }
    return bytes;
}

pub fn appendFrame(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    message_type: protocol.MessageType,
    stream_id: u64,
    sequence: u64,
    payload: []const u8,
) !void {
    const length = try protocol.encodedLen(payload.len);
    const bytes = try allocator.alloc(u8, length);
    defer allocator.free(bytes);
    _ = try protocol.encode(bytes, .{
        .message_type = message_type,
        .stream_id = stream_id,
        .sequence = sequence,
        .payload = payload,
    });
    try list.appendSlice(allocator, bytes);
}

pub fn appendWelcome(list: *std.ArrayList(u8), allocator: std.mem.Allocator) !void {
    const payload = try protocol.handshake.encodeWelcome(allocator, &.{
        .daemon_id = @splat(9),
        .engine_build_id = "libghostty-vt-1.0.2",
        .limits = .{},
    });
    defer allocator.free(payload);
    try appendFrame(list, allocator, .welcome, 0, 0, payload);
}

pub fn appendAttachResponse(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    request_id: u64,
    stream_id: u64,
    attach_epoch: u32,
) !void {
    const Result = struct { stream_id: u64, epoch: u32 };
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .request_id = request_id,
        .result = Result{ .stream_id = stream_id, .epoch = attach_epoch },
    }, .{});
    defer allocator.free(payload);
    try appendFrame(list, allocator, .response, 0, 0, payload);
}

pub fn appendSnapshot(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    view: attach.ViewSize,
    stream_id: u64,
    begin_sequence: u64,
    attach_epoch: u32,
    bytes: []const u8,
) !void {
    var begin: [20]u8 = undefined;
    const begin_payload = try binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = attach_epoch,
        .size = view.wire(),
        .length = bytes.len,
    } });
    try appendFrame(list, allocator, .snapshot_begin, stream_id, begin_sequence, begin_payload);

    var offset: usize = 0;
    while (offset < bytes.len) {
        const length = @min(terminal.Snapshot.chunk_bytes, bytes.len - offset);
        try appendFrame(list, allocator, .snapshot_chunk, stream_id, 0, bytes[offset..][0..length]);
        offset += length;
    }
    try appendFrame(list, allocator, .snapshot_end, stream_id, 0, &.{});
}

pub fn appendOutput(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    sequence: u64,
    bytes: []const u8,
) !void {
    try appendFrame(list, allocator, .output, stream_id, sequence, bytes);
}

pub fn appendClipboard(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    stream_id: u64,
    location: binary.Clipboard.Location,
    parts: []const binary.Clipboard.Part,
) !void {
    const clipboard = try binary.Clipboard.init(location, parts);
    const len = try binary.encodedLen(.{ .clipboard = clipboard });
    const payload = try allocator.alloc(u8, len);
    defer allocator.free(payload);
    const encoded = try binary.encode(payload, .{ .clipboard = clipboard });
    try appendFrame(list, allocator, .clipboard, stream_id, 0, encoded);
}
