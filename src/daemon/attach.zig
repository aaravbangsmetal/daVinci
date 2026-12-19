//! Attach transaction and snapshot boundary for one pane.
//!
//! P5.3 owns the authoritative pane. This module owns the ordering that makes
//! attach safe: apply the attaching view's size, capture the snapshot at the
//! pane's current sequence N, then publish the subscription so the first live
//! event is N+1. All three steps run in one owner-thread turn; the caller must
//! not yield to PTY reads between them.

const std = @import("std");
const terminal = @import("terminal");
const protocol = @import("protocol");
const limits = protocol.limits;
const subscriptions = @import("subscriptions.zig");

/// Errors a pane may return while applying a size or capturing a snapshot.
/// P5.3 maps its PTY resize failure (`InvalidSize` or `Winsize`) into this set.
pub const PaneError = terminal.Error || error{ InvalidSize, Winsize };

pub const Error = error{
    InvalidViewSize,
    ScreenOnlyUnsupported,
    SnapshotTooSmall,
    SequenceExhausted,
    CompressionRequiresWindow,
    ClipboardRequiresWindow,
} || PaneError || subscriptions.Error || std.mem.Allocator.Error;

/// A view's pixel and grid size as it arrives on the wire.
pub const ViewSize = struct {
    cols: u16,
    rows: u16,
    cell_w: u16,
    cell_h: u16,

    pub fn validate(self: ViewSize) error{InvalidViewSize}!void {
        if (self.cols < limits.columns_min or self.cols > limits.columns_max or
            self.rows < limits.rows_min or self.rows > limits.rows_max)
            return error.InvalidViewSize;
    }

    pub fn terminalSize(self: ViewSize) terminal.Size {
        return .{
            .grid = .{ .columns = self.cols, .rows = self.rows },
            .cell_width_px = self.cell_w,
            .cell_height_px = self.cell_h,
        };
    }

    pub fn wire(self: ViewSize) protocol.binary.Size {
        return .{ .cols = self.cols, .rows = self.rows, .cell_w = self.cell_w, .cell_h = self.cell_h };
    }
};

/// Attach options documented in "Flow control". Legacy attach keeps the
/// existing no-window behavior; an opt-in attach needs a window in range.
pub const Options = struct {
    opted_in: bool = false,
    window: u32 = subscriptions.default_window,
    screen_only: bool = false,
    /// The client may accept gzip-compressed snapshot chunks. A transfer that
    /// does not shrink is still sent uncompressed.
    compression: bool = false,
    /// The client opts in to receiving bounded CLIPBOARD frames while active.
    clipboard_write: bool = false,

    fn validate(self: Options) Error!void {
        if (!self.opted_in) {
            // Screen-only, compression and clipboard delivery are opt-in subscription features.
            if (self.screen_only) return error.ScreenOnlyUnsupported;
            if (self.compression) return error.CompressionRequiresWindow;
            if (self.clipboard_write) return error.ClipboardRequiresWindow;
            return;
        }
        if (self.window < subscriptions.min_window or self.window > subscriptions.max_window)
            return error.InvalidWindow;
    }
};

/// The pane operations attach needs. P5.3 supplies the concrete pane.
pub const Pane = struct {
    context: *anyopaque,
    /// Apply the attaching view's size to the authoritative terminal and the
    /// kernel PTY. This must happen before the snapshot is captured.
    applyViewSize: *const fn (context: *anyopaque, size: terminal.Size) PaneError!void,
    /// Last sequence assigned to this pane's ordered output stream.
    sequence: *const fn (context: *anyopaque) u64,
    /// Bumped whenever pane history or sequence continuity is reset.
    epoch: *const fn (context: *anyopaque) u32,
    /// Capture the authoritative terminal after the size is applied.
    encodeSnapshot: *const fn (
        context: *anyopaque,
        allocator: std.mem.Allocator,
        max_bytes: usize,
    ) PaneError!terminal.Snapshot.Encoded,
    /// Capture only the renderable prefix through READY. A pane that cannot
    /// produce one leaves screen-only attach unsupported.
    encodeReadySnapshot: ?*const fn (
        context: *anyopaque,
        allocator: std.mem.Allocator,
        max_bytes: usize,
    ) PaneError!terminal.Snapshot.Encoded = null,

    fn apply(self: Pane, size: terminal.Size) PaneError!void {
        return self.applyViewSize(self.context, size);
    }

    fn lastSequence(self: Pane) u64 {
        return self.sequence(self.context);
    }

    fn currentEpoch(self: Pane) u32 {
        return self.epoch(self.context);
    }

    fn snapshot(self: Pane, allocator: std.mem.Allocator, max_bytes: usize) PaneError!terminal.Snapshot.Encoded {
        return self.encodeSnapshot(self.context, allocator, max_bytes);
    }

    fn readySnapshot(self: Pane, allocator: std.mem.Allocator, max_bytes: usize) Error!terminal.Snapshot.Encoded {
        const encode_ready = self.encodeReadySnapshot orelse return error.ScreenOnlyUnsupported;
        return encode_ready(self.context, allocator, max_bytes);
    }
};

/// One accepted attach: the snapshot boundary and the chunks to send.
/// `sequence` is N; live events start at N+1. The snapshot and subscription
/// become visible together, so no caller can observe one without the other.
pub const Attachment = struct {
    allocator: std.mem.Allocator,
    stream_id: u64,
    epoch: u32,
    sequence: u64,
    size: ViewSize,
    snapshot: terminal.Snapshot.Encoded,
    /// The transfer carries only the renderable prefix through READY.
    prefix_only: bool = false,
    /// Snapshot chunks are gzip-compressed; `snapshot_length` stays plain.
    compressed: bool = false,
    /// The client opted in to receiving bounded CLIPBOARD frames while active.
    clipboard_write: bool = false,
    /// Decompressed snapshot length declared in `SNAPSHOT_BEGIN`.
    snapshot_length: usize,
    next_chunk: usize = 0,

    pub fn deinit(self: *Attachment) void {
        self.snapshot.deinit();
        self.* = undefined;
    }

    pub fn chunkCount(self: *const Attachment) usize {
        return self.snapshot.chunkCount();
    }

    pub fn finished(self: *const Attachment) bool {
        return self.next_chunk >= self.snapshot.chunkCount();
    }

    /// Borrow the chunk the owner should send next. The cursor advances only
    /// through `advanceChunk`, so a full connection queue can retry the same
    /// chunk on a later turn without losing it.
    pub fn peekChunk(self: *const Attachment) ?[]const u8 {
        if (self.finished()) return null;
        return self.snapshot.chunk(self.next_chunk);
    }

    pub fn advanceChunk(self: *Attachment) void {
        if (!self.finished()) self.next_chunk += 1;
    }

    pub fn nextChunk(self: *Attachment) ?[]const u8 {
        const chunk = self.peekChunk() orelse return null;
        self.advanceChunk();
        return chunk;
    }

    /// Encode the SNAPSHOT_BEGIN payload. The caller sends it with the
    /// attachment's sequence before any chunk, then sends live events at
    /// `sequence + 1`.
    pub fn encodeBegin(self: *const Attachment, buffer: *[20]u8) (protocol.binary.EncodeError || error{NoSpaceLeft})![]const u8 {
        return protocol.binary.encode(buffer, .{
            .snapshot_begin = .{
                .epoch = self.epoch,
                .size = self.size.wire(),
                .length = self.snapshot_length,
            },
        });
    }

    /// Header flags for the SNAPSHOT_BEGIN frame carrying this transfer.
    /// docs/protocol.md defines bit 0 as the prefix-only marker.
    pub fn beginFlags(self: *const Attachment) u8 {
        var flags: u8 = 0;
        if (self.prefix_only) flags |= protocol.snapshot_prefix_only;
        if (self.compressed) flags |= protocol.snapshot_compressed;
        return flags;
    }
};

/// Apply the view size, capture the snapshot, then publish the subscription.
/// The three steps run without yielding, so a PTY cannot deliver output
/// between the snapshot boundary and the subscription's first live event.
pub fn begin(
    allocator: std.mem.Allocator,
    pane: Pane,
    view_size: ViewSize,
    options: Options,
    table: *subscriptions.Table,
    max_snapshot_bytes: usize,
) Error!Attachment {
    // Validate everything that can reject the attach before touching the
    // pane, so an invalid request never resizes an existing view.
    try view_size.validate();
    try options.validate();
    if (options.screen_only and pane.encodeReadySnapshot == null) return error.ScreenOnlyUnsupported;

    // Order matters (docs/architecture.md, "Mirroring invariants"):
    // 1. The attaching view's size becomes authoritative.
    // 2. The snapshot is captured at the size the view will draw.
    // 3. The subscription is published at that same sequence.
    try pane.apply(view_size.terminalSize());

    const sequence = pane.lastSequence();
    if (sequence == std.math.maxInt(u64)) return error.SequenceExhausted;
    const epoch = pane.currentEpoch();

    const prefix_only = options.screen_only;
    var snapshot = if (prefix_only)
        try pane.readySnapshot(allocator, max_snapshot_bytes)
    else
        try pane.snapshot(allocator, max_snapshot_bytes);
    errdefer snapshot.deinit();
    if (snapshot.len == 0) return error.SnapshotTooSmall;

    const plain_length = snapshot.len;
    const compressed = if (options.compression)
        try compressSnapshot(allocator, &snapshot, max_snapshot_bytes)
    else
        false;

    const window = if (options.opted_in) options.window else 0;
    const stream_id = try table.allocate(options.opted_in, window, sequence);
    return .{
        .allocator = allocator,
        .stream_id = stream_id,
        .epoch = epoch,
        .sequence = sequence,
        .size = view_size,
        .snapshot = snapshot,
        .prefix_only = prefix_only,
        .compressed = compressed,
        .clipboard_write = options.clipboard_write,
        .snapshot_length = plain_length,
    };
}

/// Replace a snapshot with its gzip form when it is actually smaller. A codec
/// failure or an incompressible snapshot leaves the original bytes and the
/// compression flag clear, so an old client still receives a valid transfer.
fn compressSnapshot(
    allocator: std.mem.Allocator,
    snapshot: *terminal.Snapshot.Encoded,
    max_snapshot_bytes: usize,
) std.mem.Allocator.Error!bool {
    const plain = try snapshot.flatten(allocator);
    defer allocator.free(plain);
    const bound = @min(max_snapshot_bytes, protocol.compression.compressedBound(snapshot.len));
    const compressed = protocol.compression.compress(allocator, plain, bound) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer allocator.free(compressed);
    if (compressed.len >= snapshot.len) return false;

    var replacement: terminal.Snapshot.Encoded = .{ .allocator = allocator };
    errdefer replacement.deinit();
    var offset: usize = 0;
    while (offset < compressed.len) {
        const length = @min(terminal.Snapshot.chunk_bytes, compressed.len - offset);
        const chunk = try allocator.alloc(u8, length);
        errdefer allocator.free(chunk);
        @memcpy(chunk, compressed[offset..][0..length]);
        try replacement.chunks.append(allocator, chunk);
        replacement.len += length;
        offset += length;
    }

    snapshot.deinit();
    snapshot.* = replacement;
    return true;
}

test {
    _ = @import("attach-test.zig");
}
