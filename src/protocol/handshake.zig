//! Version-independent HELLO/WELCOME bootstrap (docs/protocol.md, "Handshake").
//!
//! The payloads are bounded control JSON. This module owns the typed codec,
//! the version intersection rule and the engine build identifier rule. It
//! performs no I/O and keeps no connection state: an endpoint closes the
//! transport itself when a codec or negotiation check fails, without sending
//! a protocol error frame.

const std = @import("std");
const control_json = @import("control-json.zig");
const Frame = @import("decoder.zig").Frame;
const limits = @import("limits.zig");

/// The only control version implemented in v0.
pub const version: u32 = 0;
pub const version_min: u32 = 0;
pub const version_max: u32 = 0;

pub const ClientKind = enum { app, cli };

/// Limits a daemon advertises in WELCOME. Every field is required on the wire
/// and positive. The daemon may lower a ceiling, except the fixed v0 JSON
/// depth.
pub const Limits = struct {
    frame_payload_bytes: u32 = limits.frame_payload_max,
    clients: u32 = limits.clients_max,
    windows: u32 = limits.windows_max,
    tabs: u32 = limits.tabs_max,
    panes: u32 = limits.panes_max,
    control_json_depth: u32 = limits.control_json_depth_max,
    queued_bytes_per_stream: u32 = limits.live_queue_per_subscription_max,
    queued_bytes_per_client: u32 = limits.live_queue_per_client_max,
    input_bytes_per_pane: u32 = limits.pending_input_per_pane_max,
    snapshot_bytes: u64 = limits.scrollback_total_max,
    snapshot_chunk_bytes: u32 = limits.snapshot_chunk_max,
    image_bytes_per_pane: u32 = limits.image_data_per_pane_max,
};

/// A decoded HELLO. `engine_build_id` borrows from `parsed`; free both with
/// `deinit`.
pub const Hello = struct {
    min_version: u32,
    max_version: u32,
    client_kind: ClientKind,
    engine_build_id: []const u8,
    parsed: std.json.Parsed(std.json.Value),

    pub fn deinit(self: Hello) void {
        self.parsed.deinit();
    }
};

/// The fields a client puts in HELLO. Encoding never owns the engine string.
pub const HelloOffer = struct {
    min_version: u32,
    max_version: u32,
    client_kind: ClientKind,
    engine_build_id: []const u8,
};

/// The fields a daemon puts in WELCOME. Encoding never owns the engine string.
pub const Welcome = struct {
    version: u32 = version,
    daemon_id: [16]u8,
    engine_build_id: []const u8,
    limits: Limits = .{},
};

/// A decoded WELCOME. `engine_build_id` borrows from `parsed`; free both with
/// `deinit`.
pub const DecodedWelcome = struct {
    version: u32,
    daemon_id: [16]u8,
    engine_build_id: []const u8,
    limits: Limits,
    parsed: std.json.Parsed(std.json.Value),

    pub fn deinit(self: DecodedWelcome) void {
        self.parsed.deinit();
    }
};

pub const Error = error{
    InvalidHeader,
    NotHello,
    NotWelcome,
    InvalidHandshake,
    MissingCommonVersion,
    UnsupportedSelection,
};

/// Parses the first client frame. The frame must be a zero-stream, zero-
/// sequence HELLO with the shared control JSON limits.
pub fn decodeHello(allocator: std.mem.Allocator, frame: Frame) !Hello {
    const header = frame.header;
    if (header.message_type != .hello or header.payload_len != frame.payload.len) return Error.NotHello;
    if (header.stream_id != 0 or header.sequence != 0) return Error.InvalidHeader;

    const parsed = try control_json.parseObject(allocator, frame.payload);
    errdefer parsed.deinit();
    const object = parsed.value.object;

    const min_version = readUnsigned(u32, object.get("min_version") orelse return Error.InvalidHandshake) orelse
        return Error.InvalidHandshake;
    const max_version = readUnsigned(u32, object.get("max_version") orelse return Error.InvalidHandshake) orelse
        return Error.InvalidHandshake;
    if (min_version > max_version) return Error.InvalidHandshake;

    const kind = object.get("client_kind") orelse return Error.InvalidHandshake;
    if (kind != .string) return Error.InvalidHandshake;
    const client_kind = std.meta.stringToEnum(ClientKind, kind.string) orelse return Error.InvalidHandshake;

    const engine = object.get("engine_build_id") orelse return Error.InvalidHandshake;
    if (engine != .string or !validEngineId(engine.string)) return Error.InvalidHandshake;

    return .{
        .min_version = min_version,
        .max_version = max_version,
        .client_kind = client_kind,
        .engine_build_id = engine.string,
        .parsed = parsed,
    };
}

/// Parses the daemon's first frame. The frame must be a zero-stream, zero-
/// sequence WELCOME with the shared control JSON limits.
pub fn decodeWelcome(allocator: std.mem.Allocator, frame: Frame) !DecodedWelcome {
    const header = frame.header;
    if (header.message_type != .welcome or header.payload_len != frame.payload.len) return Error.NotWelcome;
    if (header.stream_id != 0 or header.sequence != 0) return Error.InvalidHeader;

    const parsed = try control_json.parseObject(allocator, frame.payload);
    errdefer parsed.deinit();
    const object = parsed.value.object;

    const selected = readUnsigned(u32, object.get("version") orelse return Error.InvalidHandshake) orelse
        return Error.InvalidHandshake;
    const id_value = object.get("daemon_id") orelse return Error.InvalidHandshake;
    if (id_value != .string) return Error.InvalidHandshake;
    const daemon_id = parseDaemonId(id_value.string) orelse return Error.InvalidHandshake;

    const engine = object.get("engine_build_id") orelse return Error.InvalidHandshake;
    if (engine != .string or !validEngineId(engine.string)) return Error.InvalidHandshake;

    const advertised = object.get("limits") orelse return Error.InvalidHandshake;
    if (advertised != .object) return Error.InvalidHandshake;
    const advertised_limits = try decodeLimits(advertised.object);

    return .{
        .version = selected,
        .daemon_id = daemon_id,
        .engine_build_id = engine.string,
        .limits = advertised_limits,
        .parsed = parsed,
    };
}

/// Highest supported version in the inclusive intersection of the offer and
/// the daemon range.
pub fn selectVersion(hello: *const Hello) Error!u32 {
    if (hello.min_version > hello.max_version) return Error.InvalidHandshake;
    const low = @max(hello.min_version, version_min);
    const high = @min(hello.max_version, version_max);
    if (low > high) return Error.MissingCommonVersion;
    return high;
}

/// A client checks the daemon's selection against its own offer. The daemon
/// must select the highest common version; anything else is unoffered or
/// unsupported and closes the connection.
pub fn validateWelcome(hello: *const Hello, welcome: *const DecodedWelcome) Error!u32 {
    const selected = try selectVersion(hello);
    if (welcome.version != selected) return Error.UnsupportedSelection;
    return selected;
}

pub fn engineMatches(hello: *const Hello, engine_build_id: []const u8) bool {
    return std.mem.eql(u8, hello.engine_build_id, engine_build_id);
}

pub fn enginesEqual(left: []const u8, right: []const u8) bool {
    return std.mem.eql(u8, left, right);
}

/// JSON payload for HELLO. The caller owns the returned bytes.
pub fn encodeHello(allocator: std.mem.Allocator, hello: *const HelloOffer) ![]u8 {
    if (!validEngineId(hello.engine_build_id)) return Error.InvalidHandshake;
    if (hello.min_version > hello.max_version) return Error.InvalidHandshake;
    return std.json.Stringify.valueAlloc(allocator, .{
        .min_version = hello.min_version,
        .max_version = hello.max_version,
        .client_kind = @tagName(hello.client_kind),
        .engine_build_id = hello.engine_build_id,
    }, .{});
}

/// JSON payload for WELCOME. The caller owns the returned bytes.
pub fn encodeWelcome(allocator: std.mem.Allocator, welcome: *const Welcome) ![]u8 {
    if (!validEngineId(welcome.engine_build_id)) return Error.InvalidHandshake;
    if (!validLimits(welcome.limits)) return Error.InvalidHandshake;
    if (daemonIdZero(&welcome.daemon_id)) return Error.InvalidHandshake;
    if (welcome.version > version_max) return Error.UnsupportedSelection;

    var id: [32]u8 = undefined;
    writeHex(&welcome.daemon_id, &id);
    return std.json.Stringify.valueAlloc(allocator, .{
        .version = welcome.version,
        .daemon_id = &id,
        .engine_build_id = welcome.engine_build_id,
        .limits = welcome.limits,
    }, .{});
}

pub fn validEngineId(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    for (id) |byte| {
        switch (byte) {
            'A'...'Z', 'a'...'z', '0'...'9', '.', '_', ':', '+', '-' => {},
            else => return false,
        }
    }
    return true;
}

pub fn validLimits(advertised: Limits) bool {
    if (advertised.frame_payload_bytes == 0 or advertised.frame_payload_bytes > limits.frame_payload_max) return false;
    if (advertised.clients == 0 or advertised.clients > limits.clients_max) return false;
    if (advertised.windows == 0 or advertised.windows > limits.windows_max) return false;
    if (advertised.tabs == 0 or advertised.tabs > limits.tabs_max) return false;
    if (advertised.panes == 0 or advertised.panes > limits.panes_max) return false;
    if (advertised.control_json_depth != limits.control_json_depth_max) return false;
    if (advertised.queued_bytes_per_stream == 0 or advertised.queued_bytes_per_stream > limits.live_queue_per_subscription_max) return false;
    if (advertised.queued_bytes_per_client == 0 or advertised.queued_bytes_per_client > limits.live_queue_per_client_max) return false;
    if (advertised.input_bytes_per_pane == 0 or advertised.input_bytes_per_pane > limits.pending_input_per_pane_max) return false;
    if (advertised.snapshot_bytes == 0) return false;
    if (advertised.snapshot_chunk_bytes == 0 or advertised.snapshot_chunk_bytes > limits.snapshot_chunk_max) return false;
    if (advertised.image_bytes_per_pane == 0 or advertised.image_bytes_per_pane > limits.image_data_per_pane_max) return false;

    // Cross-field guarantees from the advertised-limits table.
    if (advertised.queued_bytes_per_stream > advertised.queued_bytes_per_client) return false;
    if (advertised.snapshot_chunk_bytes > advertised.frame_payload_bytes) return false;
    if (@as(u64, advertised.snapshot_chunk_bytes) > advertised.snapshot_bytes) return false;
    return true;
}

fn decodeLimits(object: std.json.ObjectMap) Error!Limits {
    const advertised: Limits = .{
        .frame_payload_bytes = readSheet(object, "frame_payload_bytes", u32) orelse return Error.InvalidHandshake,
        .clients = readSheet(object, "clients", u32) orelse return Error.InvalidHandshake,
        .windows = readSheet(object, "windows", u32) orelse return Error.InvalidHandshake,
        .tabs = readSheet(object, "tabs", u32) orelse return Error.InvalidHandshake,
        .panes = readSheet(object, "panes", u32) orelse return Error.InvalidHandshake,
        .control_json_depth = readSheet(object, "control_json_depth", u32) orelse return Error.InvalidHandshake,
        .queued_bytes_per_stream = readSheet(object, "queued_bytes_per_stream", u32) orelse return Error.InvalidHandshake,
        .queued_bytes_per_client = readSheet(object, "queued_bytes_per_client", u32) orelse return Error.InvalidHandshake,
        .input_bytes_per_pane = readSheet(object, "input_bytes_per_pane", u32) orelse return Error.InvalidHandshake,
        .snapshot_bytes = readSheet(object, "snapshot_bytes", u64) orelse return Error.InvalidHandshake,
        .snapshot_chunk_bytes = readSheet(object, "snapshot_chunk_bytes", u32) orelse return Error.InvalidHandshake,
        .image_bytes_per_pane = readSheet(object, "image_bytes_per_pane", u32) orelse return Error.InvalidHandshake,
    };
    if (!validLimits(advertised)) return Error.InvalidHandshake;
    return advertised;
}

fn readSheet(object: std.json.ObjectMap, name: []const u8, comptime T: type) ?T {
    return readUnsigned(T, object.get(name) orelse return null);
}

fn readUnsigned(comptime T: type, value: std.json.Value) ?T {
    if (value != .number_string) return null;
    const token = value.number_string;
    if (token.len == 0) return null;
    for (token) |byte| {
        if (byte < '0' or byte > '9') return null;
    }
    return std.fmt.parseInt(T, token, 10) catch null;
}

fn parseDaemonId(text: []const u8) ?[16]u8 {
    if (text.len != 32) return null;
    var id: [16]u8 = undefined;
    var nonzero = false;
    for (&id, 0..) |*byte, index| {
        const high = hexDigit(text[index * 2]) orelse return null;
        const low = hexDigit(text[index * 2 + 1]) orelse return null;
        byte.* = (high << 4) | low;
        if (byte.* != 0) nonzero = true;
    }
    return if (nonzero) id else null;
}

fn hexDigit(byte: u8) ?u8 {
    return switch (byte) {
        '0'...'9' => byte - '0',
        'a'...'f' => byte - 'a' + 10,
        else => null,
    };
}

fn daemonIdZero(id: *const [16]u8) bool {
    for (id) |byte| if (byte != 0) return false;
    return true;
}

fn writeHex(id: *const [16]u8, out: *[32]u8) void {
    const digits = "0123456789abcdef";
    for (id, 0..) |byte, index| {
        out[index * 2] = digits[byte >> 4];
        out[index * 2 + 1] = digits[byte & 0x0f];
    }
}

const testing = std.testing;

test "default limits satisfy the advertised contract" {
    try testing.expect(validLimits(.{}));
    try testing.expect(!validLimits(.{ .control_json_depth = limits.control_json_depth_max + 1 }));
    try testing.expect(!validLimits(.{ .queued_bytes_per_stream = limits.live_queue_per_client_max + 1 }));
    try testing.expect(!validLimits(.{ .snapshot_chunk_bytes = limits.frame_payload_max }));
    try testing.expect(!validLimits(.{ .frame_payload_bytes = 0 }));
    try testing.expect(!validLimits(.{ .snapshot_bytes = 0 }));
}
