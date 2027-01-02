//! One connection to one machine.
//!
//! The connection owns framing, the HELLO/WELCOME bootstrap, one pane
//! subscription and a bounded outgoing queue. It never runs I/O on its own;
//! `step` is called by the app's single I/O thread. Every failure is local:
//! the transport is discarded and, when a connector is available, a new
//! connection starts after a backoff delay. Queued input is reported as
//! incomplete and is never copied onto the next connection.

const std = @import("std");
const protocol = @import("protocol");
const terminal = @import("terminal");
const attach = @import("attach.zig");
const backoff = @import("backoff.zig");
const id = @import("id.zig");
const session_mod = @import("session.zig");
const transport_mod = @import("transport.zig");
const Mutex = @import("mutex.zig").Mutex;

const limits = protocol.limits;
const handshake = protocol.handshake;
const binary = protocol.binary;
const transport = transport_mod.Transport;

/// One cumulative OUTPUT_ACK frame: header plus the 16-byte payload. A single
/// in-flight ack may borrow this much beyond the input budget, so a full queue
/// can never strand an exhausted daemon window. The queue stays bounded to
/// `max_outgoing_bytes + ack_frame_len`.
pub const ack_frame_len = protocol.header_len + @sizeOf(binary.OutputAck);

/// Both endpoints are built from the same pinned libghostty-vt release.
pub const engine_build_id = "libghostty-vt-1.0.2";

/// A shared network outage must not make every machine retry in one tick.
/// One second of phase also spreads a wake and a link return without making
/// the first retry feel slow.
pub const default_reconnect_stagger_ms: u64 = 1_000;

pub const AttachOptions = struct {
    pane_id: u128,
    view_size: attach.ViewSize,
};

pub const Options = struct {
    machine: id.MachineId,
    client_kind: handshake.ClientKind = .app,
    engine_build_id: []const u8 = engine_build_id,
    attach: ?AttachOptions = null,
    session_limits: session_mod.Limits = .{},
    backoff: backoff.Options = .{ .stagger_ms = default_reconnect_stagger_ms },
    resync_backoff: backoff.Options = .{
        .initial_ms = limits.resync_backoff_initial_ms,
        .max_ms = limits.resync_backoff_max_ms,
    },
    max_outgoing_bytes: usize = limits.live_queue_per_client_max,
    read_budget: usize = limits.pty_read_budget,
    write_budget: usize = limits.pty_read_budget,
    /// Window requested for a full attach and for READY-only catch-up.
    initial_window_bytes: u32 = limits.remote_output_window_max,
    catch_up_window_bytes: u32 = limits.remote_output_window_min,
    compression: bool = true,
    /// Opt in to receiving bounded daemon-to-client CLIPBOARD frames. Only
    /// local interactive views set this; remote connections and CLI mirrors
    /// leave it false and never stage clipboard writes.
    clipboard_write: bool = false,
    handshake_deadline_ms: u64 = limits.handshake_deadline_ms,
    partial_frame_deadline_ms: u64 = limits.partial_frame_deadline_ms,
};

pub const Connector = struct {
    context: *anyopaque,
    connect: *const fn (context: *anyopaque, allocator: std.mem.Allocator) transport_mod.ConnectError!transport,

    pub fn open(self: Connector, allocator: std.mem.Allocator) transport_mod.ConnectError!transport {
        return self.connect(self.context, allocator);
    }
};

pub const State = enum { disconnected, handshaking, ready, closed };

pub const DisconnectReason = enum {
    eof,
    transport,
    protocol,
    handshake_timeout,
    frame_timeout,
    stopped,
};

pub const AttachFailure = enum {
    unsupported,
    unknown,
    other,
};

pub const Event = union(enum) {
    connected: struct {
        machine: id.MachineId,
        daemon_id: [16]u8,
        version: u32,
        engine_matches: bool,
    },
    disconnected: struct {
        machine: id.MachineId,
        reason: DisconnectReason,
    },
    reconnecting: struct {
        machine: id.MachineId,
        attempt: u32,
        delay_ms: u64,
    },
    attached: struct {
        machine: id.MachineId,
        stream_id: u64,
        epoch: u32,
    },
    attach_failed: struct {
        machine: id.MachineId,
        failure: AttachFailure,
    },
    mirror_ready: struct {
        machine: id.MachineId,
        stream_id: u64,
        generation: u64,
    },
    gap: struct {
        machine: id.MachineId,
        stream_id: u64,
        reason: session_mod.GapReason,
    },
    input_incomplete: struct {
        machine: id.MachineId,
        frames: usize,
        bytes: usize,
    },
    exited: struct {
        machine: id.MachineId,
        stream_id: u64,
        exit: protocol.binary.Exit,
    },
    closed: struct {
        machine: id.MachineId,
    },
};

const FrameKind = enum { administrative, input, ack };

/// The newest attach request in flight. Only one runs at a time; a size change
/// that arrives meanwhile is applied once this reply lands.
const PendingAttach = struct {
    request_id: u64,
    pane_id: u128,
    size: attach.ViewSize,
};

/// The newest live `pane.resize` request in flight. Only one runs at a time;
/// further drag updates wait for this reply and then send the latest size.
const PendingResize = struct {
    request_id: u64,
    pane_id: u128,
    size: attach.ViewSize,
};

const OutgoingFrame = struct {
    bytes: []u8,
    offset: usize = 0,
    kind: FrameKind,
};

const event_limit = 256;

/// One owned clipboard write received from a local daemon for an opted-in
/// view. All part MIME types and payloads live inside `storage`.
pub const ClipboardWrite = struct {
    location: binary.Clipboard.Location,
    count: u8,
    mime_lens: [binary.Clipboard.parts_max]u16,
    data_lens: [binary.Clipboard.parts_max]u32,
    storage: []u8,

    pub fn deinit(self: *ClipboardWrite, allocator: std.mem.Allocator) void {
        allocator.free(self.storage);
        self.* = undefined;
    }
};

pub const Connection = struct {
    allocator: std.mem.Allocator,
    options: Options,
    source: ?Connector,
    transport: ?transport = null,
    decoder: ?protocol.Decoder = null,
    state: State,

    session: session_mod.Session,
    events: std.ArrayList(Event) = .empty,
    dropped_events: usize = 0,
    outgoing: std.ArrayList(OutgoingFrame) = .empty,
    outgoing_bytes: usize = 0,

    /// Serializes the session mirror with frame acquisition. The I/O thread
    /// holds it while a step mutates the mirror; acquire holds it only for
    /// the engine's begin-update phase.
    mirror_mutex: Mutex = .{},

    reconnect: backoff.Backoff,
    reattach: backoff.Backoff,
    retry_at: u64 = 0,
    reattach_at: u64 = 0,
    handshake_deadline: u64 = 0,
    frame_started: ?u64 = null,

    version: u32 = 0,
    engine_matches: bool = false,
    pending_attach: ?PendingAttach = null,
    pending_resize: ?PendingResize = null,
    /// Cleared if the daemon answers `unsupported` or `unknown_method` to
    /// `pane.resize`, falling back to `pane.attach` for older daemons.
    resize_supported: bool = true,
    /// The view size the daemon applied for the current subscription.
    attached_size: attach.ViewSize = .{ .cols = 0, .rows = 0 },
    next_request_id: u64 = 0,
    next_input_sequence: u64 = 1,
    last_ready_generation: u64 = 0,
    frame_generation: u64 = 0,
    exit_reported: bool = false,

    /// Set only when the daemon echoed a window, which is what distinguishes
    /// a windowed attach from legacy attach. Without it the client never
    /// sends OUTPUT_ACK and never expects a prefix-only flag.
    flow_window: ?u32 = null,
    last_ack: ?protocol.binary.OutputAck = null,
    deferred_ack: ?protocol.binary.OutputAck = null,
    /// True while an OUTPUT_ACK frame is still in the outgoing queue. At most
    /// one is outstanding; a newer cumulative reading waits in `deferred_ack`.
    ack_queued: bool = false,
    catch_up: bool = false,
    history_requested: bool = false,
    /// Latest atomic clipboard write staged for this local opted-in view.
    /// Bounded to one write (<= 64 KiB); newer writes overwrite earlier ones.
    pending_clipboard: ?ClipboardWrite = null,

    pub fn initAt(
        allocator: std.mem.Allocator,
        options: Options,
        initial: ?transport,
        source: ?Connector,
        now_ms: u64,
    ) !Connection {
        errdefer if (initial) |value| value.close();
        if (options.attach) |options_attach| {
            if (options_attach.pane_id == 0) return error.InvalidAttach;
            try options_attach.view_size.validate();
        }
        if (options.initial_window_bytes < limits.remote_output_window_min or
            options.initial_window_bytes > limits.remote_output_window_max)
            return error.InvalidWindow;
        if (options.catch_up_window_bytes < limits.remote_output_window_min or
            options.catch_up_window_bytes > limits.remote_output_window_max)
            return error.InvalidWindow;
        if (!handshake.validEngineId(options.engine_build_id)) return error.InvalidEngineId;

        var effective = options;
        if (effective.backoff.stagger_ms == 0)
            effective.backoff.stagger_ms = default_reconnect_stagger_ms;
        if (effective.backoff.seed == 0)
            effective.backoff.seed = seedForMachine(options.machine);

        var connection: Connection = .{
            .allocator = allocator,
            .options = effective,
            .source = source,
            .state = .disconnected,
            .session = .init(allocator, .{
                .pane_id = if (effective.attach) |options_attach| options_attach.pane_id else 1,
                .view_size = if (effective.attach) |options_attach| options_attach.view_size else .{
                    .cols = 80,
                    .rows = 24,
                },
                .limits = effective.session_limits,
            }),
            .reconnect = .init(effective.backoff),
            .reattach = .init(effective.resync_backoff),
        };
        errdefer connection.deinit();

        if (initial) |value| {
            connection.adopt(value, now_ms);
        } else if (source != null) {
            connection.retry_at = now_ms;
        } else {
            connection.state = .closed;
        }
        return connection;
    }

    pub fn init(allocator: std.mem.Allocator, options: Options, initial: ?transport, source: ?Connector) !Connection {
        return initAt(allocator, options, initial, source, monotonicMs());
    }

    pub fn deinit(self: *Connection) void {
        self.clearPendingClipboard();
        self.dropTransport();
        self.clearOutgoing();
        self.outgoing.deinit(self.allocator);
        self.session.deinit();
        self.events.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn machine(self: *const Connection) id.MachineId {
        return self.options.machine;
    }

    pub fn streamId(self: *const Connection) u64 {
        return self.session.stream_id;
    }

    pub fn mirror(self: *Connection) ?*terminal.Mirror {
        return self.session.mirror;
    }

    /// Start a frame copy from the current mirror. The terminal lock is held
    /// only for the engine's begin-update phase; the caller finishes with
    /// `RenderState.end` and `RenderState.copy` after this returns.
    /// Changes whenever the mirror content a renderer should draw changes.
    pub fn generation(self: *const Connection) u64 {
        return self.frame_generation;
    }

    /// Request the full-history snapshot after a READY-only catch-up. This is
    /// a user action (scroll or search); the client never fetches history on
    /// its own while a slow link is recovering.
    pub fn requestHistory(self: *Connection) !void {
        if (self.options.attach == null) return error.NoAttach;
        if (self.state != .ready) return error.NotConnected;
        self.history_requested = true;
        self.catch_up = false;
        // A response for the attach already in flight must not become
        // unsolicited. Let it land, then ask again from `handleUpdate`.
        if (self.pending_attach != null) return;
        self.session.requestReattach();
        self.reattach_at = monotonicMs();
        self.maybeAttach(self.reattach_at);
    }

    pub fn isScreenOnly(self: *const Connection) bool {
        return self.session.isScreenOnly();
    }

    pub fn beginFrame(self: *Connection, render: *terminal.RenderState) !bool {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        const current = self.session.mirror orelse return false;
        try render.begin(current);
        return true;
    }

    /// Format from the current mirror under the same lock as output.
    pub fn formatText(
        self: *Connection,
        allocator: std.mem.Allocator,
        options: terminal.TextOptions,
    ) !?[]u8 {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        const current = self.session.mirror orelse return null;
        return try current.formatText(allocator, options);
    }

    /// Return the explicit hyperlink at a viewport cell, or null when there is
    /// no mirror or the cell has none. Reads under the same lock as output.
    pub fn hyperlinkUri(
        self: *Connection,
        allocator: std.mem.Allocator,
        column: u16,
        row: u32,
    ) !?[]u8 {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        const current = self.session.mirror orelse return null;
        return try current.hyperlinkUri(allocator, column, row);
    }

    /// Copy the mirror's latest program title into `out`. No mirror reads as
    /// no title. Reads under the same lock as output, so the title is the one
    /// applied with the output already drawn.
    pub fn title(self: *Connection, out: []u8) ![]u8 {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        const current = self.session.mirror orelse return out[0..0];
        return try current.title(out);
    }

    /// Take the latest pending clipboard write, transferring an owned copy to
    /// the caller. Returns null when none is pending or when this connection
    /// did not opt in (remote connections and mirrors).
    pub fn takeClipboard(self: *Connection, allocator: std.mem.Allocator) error{OutOfMemory}!?ClipboardWrite {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        if (!self.options.clipboard_write) return null;
        var pending = self.pending_clipboard orelse return null;
        const copy = try allocator.dupe(u8, pending.storage);
        const result: ClipboardWrite = .{
            .location = pending.location,
            .count = pending.count,
            .mime_lens = pending.mime_lens,
            .data_lens = pending.data_lens,
            .storage = copy,
        };
        self.pending_clipboard = null;
        pending.deinit(self.allocator);
        return result;
    }

    /// Scroll the current mirror viewport. Returns false when no mirror
    /// exists yet.
    pub fn scroll(self: *Connection, kind: u32, value: i32) !bool {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        const current = self.session.mirror orelse return false;
        if (value == std.math.minInt(i32)) return error.InvalidArgument;
        switch (kind) {
            0 => try current.scrollBy(if (value > 0) -value else value),
            1 => try current.scrollBy(if (value < 0) -value else value),
            2 => try current.scrollTop(),
            3 => try current.scrollBottom(),
            4 => {
                if (value < 0) return error.InvalidArgument;
                try current.scrollTo(@intCast(value));
            },
            else => return error.InvalidArgument,
        }
        return true;
    }

    pub fn takeEvent(self: *Connection) ?Event {
        if (self.events.items.len == 0) return null;
        const event = self.events.items[0];
        _ = self.events.orderedRemove(0);
        return event;
    }

    pub fn wantsWrite(self: *const Connection) bool {
        return self.outgoing.items.len != 0;
    }

    pub fn pollFd(self: *const Connection) ?std.c.fd_t {
        const current = self.transport orelse return null;
        return current.readFd();
    }

    /// The app observed reachability return. Reconnect on the initial delay
    /// instead of waiting out a long outage backoff, but keep this machine's
    /// stable phase so sixty-four machines never connect in one tick.
    pub fn networkRestored(self: *Connection, now_ms: u64) void {
        if (self.state != .disconnected or self.source == null) return;
        self.reconnect.reset();
        const delay = self.reconnect.peek();
        self.retry_at = std.math.add(u64, now_ms, delay) catch now_ms;
        self.pushEvent(.{ .reconnecting = .{
            .machine = self.options.machine,
            .attempt = 1,
            .delay_ms = delay,
        } });
    }

    pub fn nextWake(self: *const Connection, now_ms: u64) ?u64 {
        if (self.state == .closed) return null;
        var earliest: ?u64 = null;
        if (self.state == .disconnected and self.source != null) {
            earliest = self.retry_at;
        }
        if (self.state == .handshaking) {
            earliest = earlier(earliest, self.handshake_deadline);
        }
        if (self.frame_started) |started| {
            earliest = earlier(earliest, started + self.options.partial_frame_deadline_ms);
        }
        if (self.state == .ready and self.needsAttach() and self.pending_attach == null) {
            earliest = earlier(earliest, self.reattach_at);
        }
        // Nothing has to arrive for a parked ack: its own step must run even
        // when the daemon is paused waiting for it.
        if (self.deferred_ack != null and self.state == .ready and self.outgoing.items.len == 0) {
            earliest = earlier(earliest, now_ms);
        }
        return earliest;
    }

    pub fn step(self: *Connection, now_ms: u64) void {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        self.stepLocked(now_ms);
    }

    fn stepLocked(self: *Connection, now_ms: u64) void {
        if (self.state == .closed) return;
        if (self.state == .disconnected and self.source != null and now_ms >= self.retry_at) {
            self.connect(now_ms);
        }
        if (self.transport == null) return;

        if (self.state == .handshaking and now_ms >= self.handshake_deadline) {
            self.disconnect(.handshake_timeout, now_ms);
            return;
        }
        if (self.frame_started) |started| {
            if (now_ms >= started + self.options.partial_frame_deadline_ms) {
                self.disconnect(.frame_timeout, now_ms);
                return;
            }
        }

        self.readAvailable(now_ms);
        if (self.transport == null) return;
        self.flush(now_ms);
        if (self.transport == null) return;
        self.maybeAttach(now_ms);
        // A parked ack is retried on every step, not only when a frame
        // arrives; the daemon may be paused waiting for exactly that ack.
        self.maybeAck();
        self.flush(now_ms);
    }

    pub fn onReadable(self: *Connection, now_ms: u64) void {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        self.readAvailable(now_ms);
    }

    pub fn onWritable(self: *Connection, now_ms: u64) void {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        self.flush(now_ms);
    }

    /// Sends raw client input. The call succeeds only once the frame is
    /// queued; if this connection dies first it is reported as incomplete and
    /// is never replayed on the next connection.
    pub fn writeFd(self: *const Connection) ?std.c.fd_t {
        if (!self.wantsWrite()) return null;
        const current = self.transport orelse return null;
        return current.writeFd();
    }

    pub fn sendInput(self: *Connection, bytes: []const u8) !void {
        return self.sendInputPayload(.input, bytes);
    }

    /// Queues one already-encoded client input event with the next client
    /// counter. KEY, PASTE, FOCUS and INPUT share the counter so their order is
    /// the order the daemon applies them.
    pub fn sendInputPayload(self: *Connection, message_type: protocol.MessageType, bytes: []const u8) !void {
        if (self.state != .ready) return error.NotConnected;
        switch (message_type) {
            .input, .key, .mouse, .paste, .focus => {},
            else => return error.InvalidInput,
        }
        // Focus can change with no user input, including while a reconnected
        // client waits for its attach reply. The daemon closes a connection
        // that sends input for stream 0, so refuse the report here.
        if (message_type == .focus and self.session.stream_id == 0) return error.NotAttached;
        if (bytes.len == 0 and message_type == .input) return;
        if (bytes.len > protocol.limits.frame_payload_max) return error.PayloadTooLarge;
        const sequence = self.next_input_sequence;
        self.next_input_sequence +%= 1;
        if (self.next_input_sequence == 0) self.next_input_sequence = 1;
        try self.queueFrame(message_type, self.session.stream_id, sequence, bytes, .input);
    }

    pub fn setAttach(self: *Connection, value: ?AttachOptions, now_ms: u64) !void {
        self.mirror_mutex.lock();
        defer self.mirror_mutex.unlock();
        if (value) |options_attach| {
            if (options_attach.pane_id == 0) return error.InvalidAttach;
            try options_attach.view_size.validate();
        }
        const previous = self.options.attach;
        self.options.attach = value;
        if (value) |options_attach| {
            if (previous) |old| {
                if (old.pane_id != options_attach.pane_id) self.clearPendingClipboard();
            }
            self.session.pane_id = options_attach.pane_id;
            self.session.view_size = options_attach.view_size;
        } else {
            self.clearPendingClipboard();
        }
        if (self.state == .ready) {
            const changed = if (value) |options_attach| blk: {
                const old = previous orelse break :blk true;
                break :blk old.pane_id != options_attach.pane_id or
                    !std.meta.eql(old.view_size, options_attach.view_size);
            } else false;
            const same_pane = if (value) |options_attach| blk: {
                const old = previous orelse break :blk false;
                break :blk old.pane_id == options_attach.pane_id;
            } else false;
            if (changed and value != null) {
                if (same_pane and self.session.isLive() and self.pending_attach == null and self.resize_supported) {
                    self.maybeResize();
                    return;
                }
                // A snapshot already in flight is allowed to finish. Asking
                // again on every layout step would discard it forever under a
                // continuous drag; the newest size follows once it is live.
                switch (self.session.state) {
                    // A response with no snapshot frame yet is not a transfer
                    // in progress; the next attach replaces it.
                    .snapshotting => {},
                    else => {
                        self.pending_resize = null;
                        self.session.requestReattach();
                    },
                }
            }
            self.reattach_at = now_ms;
            // While an attach is in flight the newest size is applied after
            // its reply, so a drag never builds a queue of subscriptions.
            self.maybeAttach(now_ms);
        }
    }

    fn needsAttach(self: *const Connection) bool {
        return self.options.attach != null and self.engine_matches and self.session.needsAttach();
    }

    fn connect(self: *Connection, now_ms: u64) void {
        const source = self.source orelse return;
        const value = source.open(self.allocator) catch {
            const delay = self.reconnect.next();
            self.retry_at = std.math.add(u64, now_ms, delay) catch now_ms;
            self.pushEvent(.{ .reconnecting = .{
                .machine = self.options.machine,
                .attempt = self.reconnect.attempt,
                .delay_ms = delay,
            } });
            return;
        };
        self.adopt(value, now_ms);
    }

    fn adopt(self: *Connection, value: transport, now_ms: u64) void {
        self.transport = value;
        self.decoder = protocol.Decoder.init(limits.frame_payload_max);
        self.state = .handshaking;
        self.version = 0;
        self.engine_matches = false;
        self.pending_attach = null;
        self.pending_resize = null;
        self.resize_supported = true;
        self.next_request_id = 0;
        self.next_input_sequence = 1;
        self.exit_reported = false;
        self.frame_started = null;
        self.flow_window = null;
        self.last_ack = null;
        self.deferred_ack = null;
        self.ack_queued = false;
        self.attached_size = .{ .cols = 0, .rows = 0 };
        self.clearPendingClipboard();
        self.handshake_deadline = now_ms + self.options.handshake_deadline_ms;
        self.session.disconnected();
        self.sendHello(now_ms);
    }

    fn sendHello(self: *Connection, now_ms: u64) void {
        const offer: handshake.HelloOffer = .{
            .min_version = handshake.version_min,
            .max_version = handshake.version_max,
            .client_kind = self.options.client_kind,
            .engine_build_id = self.options.engine_build_id,
        };
        const payload = handshake.encodeHello(self.allocator, &offer) catch {
            self.disconnect(.protocol, now_ms);
            return;
        };
        defer self.allocator.free(payload);
        self.queueFrame(.hello, 0, 0, payload, .administrative) catch {
            self.disconnect(.protocol, now_ms);
        };
    }

    fn readAvailable(self: *Connection, now_ms: u64) void {
        const current = self.transport orelse return;
        var total: usize = 0;
        var scratch: [4096]u8 = undefined;
        while (total < self.options.read_budget) {
            const want = @min(scratch.len, self.options.read_budget - total);
            const count = current.read(scratch[0..want]) catch |err| switch (err) {
                error.WouldBlock => break,
                error.EndOfStream => {
                    self.disconnect(.eof, now_ms);
                    return;
                },
                error.Failed => {
                    self.disconnect(.transport, now_ms);
                    return;
                },
            };
            if (count == 0) break;
            total += count;
            self.consume(scratch[0..count], now_ms) catch {
                self.disconnect(.protocol, now_ms);
                return;
            };
        }
        if (self.decoder) |decoder| {
            if (decoder.inFrame() and self.frame_started == null) self.frame_started = now_ms;
        }
    }

    fn consume(self: *Connection, bytes: []const u8, now_ms: u64) !void {
        var input = bytes;
        var decoder = &(self.decoder orelse return error.NoDecoder);
        while (true) {
            const maybe = try decoder.next(self.allocator, &input);
            const frame = maybe orelse return;
            self.frame_started = null;
            defer frame.deinit(self.allocator);
            try self.handleFrame(frame, now_ms);
        }
    }

    fn handleFrame(self: *Connection, frame: protocol.Frame, now_ms: u64) !void {
        switch (self.state) {
            .closed, .disconnected => return error.UnexpectedFrame,
            .handshaking => return self.handleWelcome(frame, now_ms),
            .ready => return self.handleReady(frame, now_ms),
        }
    }

    fn handleWelcome(self: *Connection, frame: protocol.Frame, now_ms: u64) !void {
        if (frame.header.message_type != .welcome) return error.UnexpectedFrame;
        const welcome = handshake.decodeWelcome(self.allocator, frame) catch return error.InvalidWelcome;
        defer welcome.deinit();

        const selected = self.selectVersion(welcome.version) catch return error.InvalidWelcome;
        self.version = selected;
        self.engine_matches = handshake.enginesEqual(self.options.engine_build_id, welcome.engine_build_id);
        self.session.applyAdvertisedLimits(welcome.limits.snapshot_bytes, welcome.limits.queued_bytes_per_stream);
        self.state = .ready;
        self.reconnect.reset();
        self.reattach_at = now_ms;
        self.pushEvent(.{ .connected = .{
            .machine = self.options.machine,
            .daemon_id = welcome.daemon_id,
            .version = selected,
            .engine_matches = self.engine_matches,
        } });
        self.maybeAttach(now_ms);
    }

    fn selectVersion(self: *const Connection, selected: u32) !u32 {
        _ = self;
        if (selected < handshake.version_min or selected > handshake.version_max) return error.UnsupportedSelection;
        if (selected != handshake.version_max) return error.UnsupportedSelection;
        return selected;
    }

    fn handleReady(self: *Connection, frame: protocol.Frame, now_ms: u64) !void {
        const header = frame.header;
        if (isStreamFrame(header.message_type) and header.stream_id != self.session.stream_id) {
            // An attach does not end the previous subscription. Frames for an
            // older stream may cross the new response; they belong to a mirror
            // this connection no longer owns and must never patch the new one.
            return;
        }
        switch (header.message_type) {
            .hello, .welcome => return error.UnexpectedHandshake,
            .response => try self.handleResponse(frame, now_ms),
            .snapshot_begin => {
                const update = self.session.onSnapshotBegin(header.stream_id, header.sequence, header.flags, frame.payload);
                try self.handleUpdate(update, now_ms);
            },
            .snapshot_chunk => {
                const update = try self.session.onSnapshotChunk(header.stream_id, frame.payload);
                try self.handleUpdate(update, now_ms);
            },
            .snapshot_end => {
                const update = try self.session.onSnapshotEnd(header.stream_id);
                try self.handleUpdate(update, now_ms);
            },
            .output => {
                const update = try self.session.onOutput(header.stream_id, header.sequence, frame.payload);
                try self.handleUpdate(update, now_ms);
            },
            .resize => {
                const update = try self.session.onResize(header.stream_id, header.sequence, frame.payload);
                try self.handleUpdate(update, now_ms);
            },
            .reset => {
                const update = try self.session.onReset(header.stream_id, header.sequence, frame.payload);
                try self.handleUpdate(update, now_ms);
            },
            .exit => {
                const update = try self.session.onExit(header.stream_id, header.sequence, frame.payload);
                try self.handleUpdate(update, now_ms);
            },
            .resync => {
                const update = self.session.onResync(header.stream_id);
                try self.handleUpdate(update, now_ms);
            },
            .clipboard => try self.handleClipboard(frame.payload),
            .event, .input_ack => {},
            .request => return error.UnexpectedRequest,
            else => return error.UnexpectedFrame,
        }
    }

    fn handleResponse(self: *Connection, frame: protocol.Frame, now_ms: u64) !void {
        // A response to a request this connection no longer waits for, or one
        // it never sent, is untrusted: ignore it instead of ending the link.
        if (self.pending_resize) |pending_resize| {
            const pending: protocol.control.PendingRequest = .{
                .request_id = pending_resize.request_id,
                .method = .@"pane.resize",
            };
            const response = protocol.control.decodeResponse(self.allocator, self.version, frame, pending) catch |err| switch (err) {
                error.UnexpectedRequestId => return,
                else => return error.InvalidResponse,
            };
            defer response.deinit();
            self.pending_resize = null;
            self.handleResizeResponse(pending_resize, &response, now_ms);
            return;
        }
        const pending_attach = self.pending_attach orelse return;
        const pending: protocol.control.PendingRequest = .{
            .request_id = pending_attach.request_id,
            .method = .@"pane.attach",
        };
        const response = protocol.control.decodeResponse(self.allocator, self.version, frame, pending) catch |err| switch (err) {
            // An older attach was replaced while its reply was in flight. The
            // newest request is still pending; its reply will arrive.
            error.UnexpectedRequestId => return,
            else => return error.InvalidResponse,
        };
        defer response.deinit();
        self.pending_attach = null;

        const wanted = self.options.attach orelse {
            // The view detached before the reply. The connection owns the
            // subscription, so it ends with this transport.
            return;
        };
        if (wanted.pane_id != pending_attach.pane_id) {
            // The view switched panes while this request was in flight. Its
            // stream belongs to the pane nobody is watching; ask for the new
            // pane now that the id is free.
            self.reattach_at = now_ms;
            self.maybeAttach(now_ms);
            return;
        }

        if (response.outcome == .failure) {
            const failure: AttachFailure = if (response.outcome.failure.code) |code| switch (code) {
                .unsupported => .unsupported,
                else => .other,
            } else .unknown;
            self.pushEvent(.{ .attach_failed = .{ .machine = self.options.machine, .failure = failure } });
            self.scheduleReattach(now_ms);
            return;
        }

        const attached = attach.readResponse(&response) catch return error.InvalidResponse;
        self.flow_window = attached.output_window_bytes;
        self.last_ack = null;
        self.deferred_ack = null;
        self.ack_queued = false;
        self.attached_size = pending_attach.size;
        self.session.beginAttach(attached.stream_id, attached.epoch);
        self.exit_reported = false;
        self.reattach.reset();
        self.reattach_at = 0;
        self.catch_up = false;
        self.pushEvent(.{ .attached = .{
            .machine = self.options.machine,
            .stream_id = attached.stream_id,
            .epoch = attached.epoch,
        } });
    }

    fn handleResizeResponse(
        self: *Connection,
        pending: PendingResize,
        response: *const protocol.control.Response,
        now_ms: u64,
    ) void {
        if (response.outcome == .failure) {
            if (response.outcome.failure.code) |code| switch (code) {
                .unsupported, .unknown_method => {
                    self.resize_supported = false;
                    const wanted = self.options.attach orelse return;
                    if (wanted.pane_id == pending.pane_id and self.session.isLive() and
                        !std.meta.eql(wanted.view_size, self.attached_size))
                    {
                        self.session.requestReattach();
                        self.reattach_at = now_ms;
                        self.maybeAttach(now_ms);
                    }
                    return;
                },
                else => {},
            };
            return;
        }
        if (self.session.pane_id == pending.pane_id) {
            self.attached_size = pending.size;
        }
        const wanted = self.options.attach orelse return;
        if (wanted.pane_id == pending.pane_id and self.session.isLive() and
            !std.meta.eql(wanted.view_size, self.attached_size))
        {
            self.maybeResize();
        }
    }

    fn handleUpdate(self: *Connection, update: session_mod.Update, now_ms: u64) !void {
        if (update.gap) |reason| {
            self.pushEvent(.{ .gap = .{
                .machine = self.options.machine,
                .stream_id = self.session.stream_id,
                .reason = reason,
            } });
            self.scheduleReattach(now_ms);
            return;
        }
        if (self.session.state == .exited and !self.exit_reported) {
            if (self.session.exit_status) |exit| {
                self.exit_reported = true;
                self.pushEvent(.{ .exited = .{
                    .machine = self.options.machine,
                    .stream_id = self.session.stream_id,
                    .exit = exit,
                } });
            }
        }
        if (self.session.generation != self.last_ready_generation) {
            self.last_ready_generation = self.session.generation;
            self.reattach.reset();
            self.reattach_at = 0;
            if (!self.session.isScreenOnly()) self.history_requested = false;
            self.pushEvent(.{ .mirror_ready = .{
                .machine = self.options.machine,
                .stream_id = self.session.stream_id,
                .generation = self.session.generation,
            } });
            if (self.history_requested and self.session.isScreenOnly()) {
                self.session.requestReattach();
                self.reattach_at = now_ms;
                self.maybeAttach(now_ms);
            }
        }
        if (update.changed) self.frame_generation +%= 1;
        // The first snapshot after an attach applies any size change that
        // arrived while its request was in flight, so the settled grid wins.
        if (self.options.attach) |wanted| {
            if (self.session.isLive() and !std.meta.eql(wanted.view_size, self.attached_size)) {
                if (self.resize_supported and self.pending_attach == null) {
                    self.maybeResize();
                } else {
                    self.pending_resize = null;
                    self.session.requestReattach();
                    self.reattach_at = now_ms;
                    self.maybeAttach(now_ms);
                }
            }
        }
        self.maybeAck();
    }

    fn retryDeferredAck(self: *Connection) void {
        if (self.deferred_ack == null) return;
        self.maybeAck();
    }

    fn maybeAck(self: *Connection) void {
        if (self.flow_window == null) return;
        if (self.state != .ready) return;

        // Acks are cumulative, so the newest reading supersedes any parked
        // one. Keeping one slot also bounds the borrowed queue headroom.
        if (self.session.takeAck()) |ack| self.deferred_ack = ack;
        const ack = self.deferred_ack orelse return;
        if (self.last_ack) |previous| {
            if (previous.highest_sequence_applied == ack.highest_sequence_applied and
                previous.total_output_bytes_consumed == ack.total_output_bytes_consumed)
            {
                self.deferred_ack = null;
                return;
            }
        }
        if (self.ack_queued) return;
        if (!self.sendAck(ack)) return;
        self.deferred_ack = null;
    }

    fn sendAck(self: *Connection, ack: protocol.binary.OutputAck) bool {
        var payload: [16]u8 = undefined;
        const encoded = protocol.binary.encode(&payload, .{ .output_ack = ack }) catch return false;
        self.queueFrame(.output_ack, self.session.stream_id, 0, encoded, .ack) catch return false;
        self.last_ack = ack;
        self.ack_queued = true;
        return true;
    }

    fn scheduleReattach(self: *Connection, now_ms: u64) void {
        const delay = self.reattach.next();
        self.reattach_at = std.math.add(u64, now_ms, delay) catch now_ms;
        // Every gap or RESYNC is a fall-behind event: the next attach asks
        // only for the renderable screen, then history is fetched on demand.
        self.catch_up = true;
    }

    fn maybeAttach(self: *Connection, now_ms: u64) void {
        if (self.state != .ready) return;
        if (!self.needsAttach()) return;
        if (self.pending_attach != null) return;
        if (now_ms < self.reattach_at) return;
        const options_attach = self.options.attach orelse return;

        self.pending_resize = null;
        const screen_only = self.catch_up and !self.history_requested;
        const request_id = self.next_request_id;
        self.next_request_id +%= 1;
        const payload = (attach.Request{
            .request_id = request_id,
            .pane_id = options_attach.pane_id,
            .view_size = options_attach.view_size,
            .subscription = .{
                .initial_window_bytes = if (screen_only)
                    self.options.catch_up_window_bytes
                else
                    self.options.initial_window_bytes,
                .screen_only = screen_only,
                .compression = self.options.compression,
                .clipboard_write = self.options.clipboard_write,
            },
        }).encode(self.allocator) catch return;
        defer self.allocator.free(payload);
        self.queueFrame(.request, 0, 0, payload, .administrative) catch return;
        self.pending_attach = .{
            .request_id = request_id,
            .pane_id = options_attach.pane_id,
            .size = options_attach.view_size,
        };
    }

    fn maybeResize(self: *Connection) void {
        if (self.state != .ready) return;
        if (!self.resize_supported) return;
        if (!self.session.isLive()) return;
        if (self.pending_attach != null or self.pending_resize != null) return;
        const wanted = self.options.attach orelse return;
        if (wanted.pane_id != self.session.pane_id) return;
        if (std.meta.eql(wanted.view_size, self.attached_size)) return;

        const request_id = self.next_request_id;
        self.next_request_id +%= 1;
        const payload = encodeResizeRequest(self.allocator, request_id, wanted.pane_id, wanted.view_size) catch return;
        defer self.allocator.free(payload);
        self.queueFrame(.request, 0, 0, payload, .administrative) catch return;
        self.pending_resize = .{
            .request_id = request_id,
            .pane_id = wanted.pane_id,
            .size = wanted.view_size,
        };
    }

    fn queueFrame(
        self: *Connection,
        message_type: protocol.MessageType,
        stream_id: u64,
        sequence: u64,
        payload: []const u8,
        kind: FrameKind,
    ) !void {
        const encoded_len = try protocol.encodedLen(payload.len);
        // Input and other administration stay inside the configured budget;
        // one outstanding ack may borrow its fixed frame size so it can never
        // be stranded behind a full queue.
        const limit = if (kind == .ack)
            self.options.max_outgoing_bytes + ack_frame_len
        else
            self.options.max_outgoing_bytes;
        if (encoded_len > limit -| self.outgoing_bytes) return error.QueueFull;
        const bytes = try self.allocator.alloc(u8, encoded_len);
        errdefer self.allocator.free(bytes);
        _ = try protocol.encode(bytes, .{
            .message_type = message_type,
            .stream_id = stream_id,
            .sequence = sequence,
            .payload = payload,
        });
        try self.outgoing.append(self.allocator, .{ .bytes = bytes, .kind = kind });
        self.outgoing_bytes += encoded_len;
    }

    fn flush(self: *Connection, now_ms: u64) void {
        if (self.transport == null) return;
        var written: usize = 0;
        while (true) {
            if (written >= self.options.write_budget) return;
            if (self.outgoing.items.len == 0) {
                // Space just freed: a parked ack must use it now.
                self.retryDeferredAck();
                if (self.outgoing.items.len == 0) return;
            }
            const current_transport = self.transport orelse return;
            const frame = &self.outgoing.items[0];
            if (frame.offset == frame.bytes.len) {
                self.finishFirstFrame();
                continue;
            }
            const want = @min(frame.bytes.len - frame.offset, self.options.write_budget - written);
            const count = current_transport.write(frame.bytes[frame.offset..][0..want]) catch |err| switch (err) {
                error.WouldBlock => return,
                error.EndOfStream => {
                    self.disconnect(.eof, now_ms);
                    return;
                },
                error.Failed => {
                    self.disconnect(.transport, now_ms);
                    return;
                },
            };
            if (count == 0) return;
            frame.offset += count;
            written += count;
            if (frame.offset == frame.bytes.len) self.finishFirstFrame();
        }
    }

    fn finishFirstFrame(self: *Connection) void {
        const frame = self.outgoing.orderedRemove(0);
        self.outgoing_bytes -= frame.bytes.len;
        if (frame.kind == .ack) self.ack_queued = false;
        self.allocator.free(frame.bytes);
    }

    fn disconnect(self: *Connection, reason: DisconnectReason, now_ms: u64) void {
        if (self.state == .disconnected or self.state == .closed) return;

        var input_frames: usize = 0;
        var input_bytes: usize = 0;
        for (self.outgoing.items) |frame| {
            if (frame.kind != .input) continue;
            input_frames += 1;
            input_bytes += frame.bytes.len - frame.offset;
        }
        self.dropTransport();
        self.clearOutgoing();
        self.clearPendingClipboard();
        self.catch_up = self.session.mirror != null;
        self.session.disconnected();
        self.pending_attach = null;
        self.pending_resize = null;
        self.frame_started = null;
        self.flow_window = null;
        self.last_ack = null;
        self.deferred_ack = null;
        self.ack_queued = false;
        self.pushEvent(.{ .disconnected = .{ .machine = self.options.machine, .reason = reason } });
        if (input_frames != 0) {
            self.pushEvent(.{ .input_incomplete = .{
                .machine = self.options.machine,
                .frames = input_frames,
                .bytes = input_bytes,
            } });
        }

        if (self.source != null) {
            const delay = self.reconnect.next();
            self.retry_at = std.math.add(u64, now_ms, delay) catch now_ms;
            self.state = .disconnected;
            self.pushEvent(.{ .reconnecting = .{
                .machine = self.options.machine,
                .attempt = self.reconnect.attempt,
                .delay_ms = delay,
            } });
        } else {
            self.state = .closed;
            self.pushEvent(.{ .closed = .{ .machine = self.options.machine } });
        }
    }

    fn dropTransport(self: *Connection) void {
        if (self.transport) |value| {
            value.close();
            self.transport = null;
        }
        if (self.decoder) |*decoder| decoder.deinit(self.allocator);
        self.decoder = null;
    }

    fn clearOutgoing(self: *Connection) void {
        for (self.outgoing.items) |frame| self.allocator.free(frame.bytes);
        self.outgoing.clearRetainingCapacity();
        self.outgoing_bytes = 0;
        self.ack_queued = false;
    }

    fn clearPendingClipboard(self: *Connection) void {
        if (self.pending_clipboard) |*pending| pending.deinit(self.allocator);
        self.pending_clipboard = null;
    }

    fn handleClipboard(self: *Connection, payload: []const u8) !void {
        // Only local connections that opted in accept clipboard frames. Remote
        // connections and CLI mirrors ignore unsolicited CLIPBOARD frames.
        if (!self.options.clipboard_write) return;
        if (!self.session.isLive()) return;
        const decoded = (binary.decode(.clipboard, payload) catch return error.InvalidClipboard).clipboard;

        var total: usize = 0;
        for (decoded.parts()) |part| total += part.mime.len + part.data.len;
        const storage = try self.allocator.alloc(u8, total);

        var pending: ClipboardWrite = .{
            .location = decoded.location,
            .count = decoded.count,
            .mime_lens = @splat(0),
            .data_lens = @splat(0),
            .storage = storage,
        };
        var offset: usize = 0;
        for (decoded.parts(), 0..) |part, i| {
            pending.mime_lens[i] = @intCast(part.mime.len);
            pending.data_lens[i] = @intCast(part.data.len);
            @memcpy(storage[offset..][0..part.mime.len], part.mime);
            offset += part.mime.len;
            @memcpy(storage[offset..][0..part.data.len], part.data);
            offset += part.data.len;
        }

        self.clearPendingClipboard();
        self.pending_clipboard = pending;
        self.frame_generation +%= 1;
    }

    fn pushEvent(self: *Connection, event: Event) void {
        if (self.events.items.len == event_limit) {
            _ = self.events.orderedRemove(0);
            self.dropped_events += 1;
        }
        self.events.append(self.allocator, event) catch {
            self.dropped_events += 1;
        };
    }
};

fn encodeResizeRequest(
    allocator: std.mem.Allocator,
    request_id: u64,
    pane_id: u128,
    view_size: attach.ViewSize,
) ![]u8 {
    try view_size.validate();
    var pane_text: [32]u8 = undefined;
    if (!id.writeHexId(pane_id, &pane_text)) return error.InvalidPaneId;
    const Params = struct {
        pane_id: []const u8,
        view_size: attach.ViewSize,
    };
    const Message = struct {
        request_id: u64,
        method: []const u8,
        params: Params,
    };
    return std.json.Stringify.valueAlloc(allocator, Message{
        .request_id = request_id,
        .method = "pane.resize",
        .params = .{
            .pane_id = &pane_text,
            .view_size = view_size,
        },
    }, .{});
}

fn seedForMachine(machine: id.MachineId) u64 {
    return @as(u64, @truncate(machine)) ^ @as(u64, @truncate(machine >> 64));
}

fn isStreamFrame(message_type: protocol.MessageType) bool {
    return switch (message_type) {
        .snapshot_begin, .snapshot_chunk, .snapshot_end, .output, .resize, .reset, .exit, .resync, .clipboard => true,
        else => false,
    };
}

fn earlier(current: ?u64, candidate: u64) ?u64 {
    return if (current) |value| @min(value, candidate) else candidate;
}

pub fn monotonicMs() u64 {
    var time: std.c.timespec = undefined;
    if (std.c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

test {
    _ = @import("connection-test.zig");
    _ = @import("hostile-test.zig");
}
