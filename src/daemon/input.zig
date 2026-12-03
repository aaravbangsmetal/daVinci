//! Ordered terminal input for one daemon.
//!
//! Clients send physical key, mouse, paste, focus and committed-text events.
//! The daemon resolves the pane, encodes with that pane's authoritative
//! terminal modes, and appends the result to the pane's existing input FIFO.
//! Encoding and appending happen in the same turn, so a mode change that
//! arrives before a key is visible to it and a key already encoded is never
//! rewritten by a later mode change.
//!
//! Each connection owns one monotonic client input counter. A repeated or
//! older number is a no-op, so a reconnect cannot replay input. The returned
//! acknowledgment is the last input number actually appended to a FIFO.

const std = @import("std");
const terminal = @import("terminal");
const protocol = @import("protocol");
const limits = protocol.limits;

pub const Error = error{
    InvalidInput,
    UnknownPane,
    PasteLimit,
    PasteInterrupted,
    PasteStreamMismatch,
} || terminal.Error || std.mem.Allocator.Error || anyerror;

/// The encoded bytes are handed to the pane's FIFO by the owner. Tests and
/// the service supply this adapter; the router never touches a descriptor.
pub const Target = struct {
    context: *anyopaque,
    authority: *terminal.Authority,
    enqueue: *const fn (context: *anyopaque, kind: EnqueueKind, bytes: []const u8) anyerror!void,
};

pub const EnqueueKind = union(enum) {
    user,
    paste: u32,
};

pub const Lookup = struct {
    context: *anyopaque,
    find: *const fn (context: *anyopaque, stream_id: u64) ?Target,
};

pub const Ack = struct {
    stream_id: u64,
    last_accepted: u64,

    /// The `INPUT_ACK` payload. The owner sends it to the client on
    /// `stream_id` with a zero header sequence.
    pub fn encodePayload(self: Ack, buffer: *[8]u8) protocol.binary.EncodeError![]const u8 {
        return protocol.binary.encode(buffer, .{ .input_ack = self.last_accepted });
    }
};

pub const Options = struct {
    /// Reassembled paste bytes one connection may hold before the whole
    /// operation is refused.
    max_paste_bytes: usize = limits.pending_input_per_pane_max,
};

const Paste = struct {
    id: u32,
    stream_id: u64,
    bytes: std.ArrayList(u8) = .empty,

    fn deinit(self: *Paste, allocator: std.mem.Allocator) void {
        self.bytes.deinit(allocator);
        self.* = undefined;
    }
};

const State = struct {
    used: bool = false,
    key: u64 = 0,
    /// Highest client input number processed, including buffered paste
    /// chunks. Used only to reject replays.
    last_seen: ?u64 = null,
    /// Highest client input number fully appended to a FIFO.
    last_accepted: ?u64 = null,
    paste: ?Paste = null,

    fn deinit(self: *State, allocator: std.mem.Allocator) void {
        if (self.paste) |*paste| paste.deinit(allocator);
        self.* = .{};
    }
};

pub const Input = struct {
    allocator: std.mem.Allocator,
    options: Options,
    states: [limits.clients_max]State = @splat(.{}),

    pub fn init(allocator: std.mem.Allocator, options: Options) Input {
        return .{ .allocator = allocator, .options = options };
    }

    pub fn deinit(self: *Input) void {
        for (&self.states) |*slot| {
            if (slot.used) slot.deinit(self.allocator);
        }
        self.* = undefined;
    }

    /// Drops reassembly state when a connection closes. A later connection
    /// reusing the same handle starts with a fresh counter and no paste.
    pub fn forget(self: *Input, connection_key: u64) void {
        for (&self.states) |*slot| {
            if (slot.used and stateKey(slot) == connection_key) {
                slot.deinit(self.allocator);
                return;
            }
        }
    }

    /// Decode one input frame and either append its encoded bytes or return
    /// an acknowledgment for a duplicate. The service closes the connection
    /// on error, which makes a refused paste visible rather than silent.
    pub fn onFrame(self: *Input, connection_key: u64, frame: protocol.Frame, lookup: Lookup) !?Ack {
        const stream_id = frame.header.stream_id;
        if (stream_id == 0) return error.InvalidInput;
        const target = lookup.find(lookup.context, stream_id) orelse return error.UnknownPane;

        switch (frame.header.message_type) {
            .key => {
                const payload = protocol.binary.decode(.key, frame.payload) catch return error.InvalidInput;
                return self.key(connection_key, stream_id, frame.header.sequence, target, .{
                    .action = payload.key.action,
                    .key = payload.key.key,
                    .mods = payload.key.mods,
                    .consumed_mods = payload.key.consumed_mods,
                    .unshifted = payload.key.unshifted,
                    .text = payload.key.text,
                });
            },
            .mouse => {
                const payload = protocol.binary.decode(.mouse, frame.payload) catch return error.InvalidInput;
                return self.mouse(connection_key, stream_id, frame.header.sequence, target, .{
                    .action = payload.mouse.action,
                    .button = payload.mouse.button,
                    .mods = payload.mouse.mods,
                    .x = payload.mouse.x,
                    .y = payload.mouse.y,
                });
            },
            .paste => {
                const payload = protocol.binary.decode(.paste, frame.payload) catch return error.InvalidInput;
                return self.paste(connection_key, stream_id, frame.header.sequence, target, payload.paste);
            },
            .focus => {
                const payload = protocol.binary.decode(.focus, frame.payload) catch return error.InvalidInput;
                return self.focus(connection_key, stream_id, frame.header.sequence, target, payload.focus);
            },
            .input => return self.text(connection_key, stream_id, frame.header.sequence, target, frame.payload),
            else => return error.InvalidInput,
        }
    }

    pub fn key(self: *Input, connection_key: u64, stream_id: u64, sequence: u64, target: Target, event: terminal.Input.KeyEvent) !?Ack {
        const maybe = try self.begin(connection_key, sequence);
        if (maybe == null) return self.duplicate(connection_key, stream_id);
        const slot = maybe.?;
        if (slot.paste != null) return error.PasteInterrupted;

        const buffer = try self.allocator.alloc(u8, terminal.Input.keyCapacity(event.text.len));
        defer self.allocator.free(buffer);
        const bytes = try target.authority.encodeKey(event, buffer);
        try target.enqueue(target.context, .user, bytes);
        return self.accept(slot, stream_id, sequence);
    }

    pub fn mouse(self: *Input, connection_key: u64, stream_id: u64, sequence: u64, target: Target, event: terminal.Input.MouseEvent) !?Ack {
        const maybe = try self.begin(connection_key, sequence);
        if (maybe == null) return self.duplicate(connection_key, stream_id);
        const slot = maybe.?;
        if (slot.paste != null) return error.PasteInterrupted;

        var buffer: [128]u8 = undefined;
        const bytes = try target.authority.encodeMouse(event, &buffer);
        try target.enqueue(target.context, .user, bytes);
        return self.accept(slot, stream_id, sequence);
    }

    pub fn focus(self: *Input, connection_key: u64, stream_id: u64, sequence: u64, target: Target, focused: bool) !?Ack {
        const maybe = try self.begin(connection_key, sequence);
        if (maybe == null) return self.duplicate(connection_key, stream_id);
        const slot = maybe.?;
        if (slot.paste != null) return error.PasteInterrupted;

        var buffer: [16]u8 = undefined;
        const bytes = try target.authority.encodeFocus(focused, &buffer);
        try target.enqueue(target.context, .user, bytes);
        return self.accept(slot, stream_id, sequence);
    }

    /// Committed text is already user bytes, so it goes straight to the
    /// FIFO. Empty committed text still consumes its sequence number.
    pub fn text(self: *Input, connection_key: u64, stream_id: u64, sequence: u64, target: Target, bytes: []const u8) !?Ack {
        const maybe = try self.begin(connection_key, sequence);
        if (maybe == null) return self.duplicate(connection_key, stream_id);
        const slot = maybe.?;
        if (slot.paste != null) return error.PasteInterrupted;

        if (bytes.len != 0) try target.enqueue(target.context, .user, bytes);
        return self.accept(slot, stream_id, sequence);
    }

    /// Buffer paste chunks until the last one, then encode and append the
    /// complete paste as one FIFO entry. An over-limit assembly is discarded
    /// and no encoded byte reaches the PTY.
    pub fn paste(self: *Input, connection_key: u64, stream_id: u64, sequence: u64, target: Target, chunk: protocol.binary.Paste) !?Ack {
        const maybe = try self.begin(connection_key, sequence);
        if (maybe == null) return self.duplicate(connection_key, stream_id);
        const slot = maybe.?;

        if (slot.paste) |*pending| {
            if (pending.id != chunk.paste_id) return error.PasteInterrupted;
            if (pending.stream_id != stream_id) return error.PasteStreamMismatch;
        } else {
            slot.paste = .{ .id = chunk.paste_id, .stream_id = stream_id };
        }

        const pending = &slot.paste.?;
        if (chunk.bytes.len > self.options.max_paste_bytes -| pending.bytes.items.len) {
            pending.deinit(self.allocator);
            slot.paste = null;
            return error.PasteLimit;
        }
        try pending.bytes.appendSlice(self.allocator, chunk.bytes);

        if (!chunk.last) {
            // The chunks are not on the FIFO yet, so there is nothing to
            // acknowledge beyond an earlier completed input.
            slot.last_seen = sequence;
            return null;
        }

        const data = pending.bytes.items;
        const out = try self.allocator.alloc(u8, data.len + terminal.Input.paste_overhead);
        defer self.allocator.free(out);
        const bytes = try target.authority.encodePaste(data, out);
        try target.enqueue(target.context, .{ .paste = chunk.paste_id }, bytes);

        pending.deinit(self.allocator);
        slot.paste = null;
        return self.accept(slot, stream_id, sequence);
    }

    fn begin(self: *Input, connection_key: u64, sequence: u64) !?*State {
        const slot = try self.stateFor(connection_key);
        if (slot.last_seen) |last| {
            if (sequence <= last) return null;
        }
        return slot;
    }

    fn duplicate(self: *Input, connection_key: u64, stream_id: u64) ?Ack {
        for (&self.states) |*slot| {
            if (slot.used and stateKey(slot) == connection_key) {
                const last = slot.last_accepted orelse return null;
                return .{ .stream_id = stream_id, .last_accepted = last };
            }
        }
        return null;
    }

    fn accept(_: *Input, slot: *State, stream_id: u64, sequence: u64) Ack {
        slot.last_seen = sequence;
        slot.last_accepted = sequence;
        return .{ .stream_id = stream_id, .last_accepted = sequence };
    }

    fn stateFor(self: *Input, connection_key: u64) !*State {
        for (&self.states) |*slot| {
            if (slot.used and stateKey(slot) == connection_key) return slot;
        }
        for (&self.states) |*slot| {
            if (!slot.used) {
                slot.* = .{ .used = true, .key = connection_key };
                return slot;
            }
        }
        return error.TooManyConnections;
    }

    fn stateKey(slot: *const State) u64 {
        return slot.key;
    }
};

const testing = std.testing;
