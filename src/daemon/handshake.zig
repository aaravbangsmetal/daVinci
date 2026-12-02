//! Version-independent HELLO/WELCOME bootstrap (docs/protocol.md, "Handshake").
//!
//! Payloads are bounded control JSON. The daemon parses the client offer,
//! selects the highest common version and publishes its limits. Engine build
//! equality is reported to the caller; it never decides whether the connection
//! can carry control requests.

const std = @import("std");
const protocol = @import("protocol");
const limits = protocol.limits;

pub const version: u32 = 0;
pub const version_min: u32 = 0;
pub const version_max: u32 = 0;

/// The pinned libghostty-vt release in build.zig.zon. Both endpoints compare
/// the full string; only equal values may open a terminal stream.
pub const default_engine_build_id = "libghostty-vt-1.0.2";

pub const ClientKind = enum { app, cli };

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

pub const Hello = struct {
    min_version: u32,
    max_version: u32,
    client_kind: ClientKind,
    /// Borrowed from `parsed`; valid until `deinit`.
    engine_build_id: []const u8,
    parsed: std.json.Parsed(std.json.Value),

    pub fn deinit(self: Hello) void {
        self.parsed.deinit();
    }
};

pub const Welcome = struct {
    version: u32 = version,
    daemon_id: [16]u8,
    engine_build_id: []const u8,
    limits: Limits = .{},
};

pub const Error = error{
    InvalidHeader,
    NotHello,
    InvalidHandshake,
    MissingCommonVersion,
};

/// Parses the first client frame. The frame must be a zero-stream, zero-
/// sequence HELLO with the shared control JSON limits.
pub fn decodeHello(allocator: std.mem.Allocator, frame: protocol.Frame) !Hello {
    const header = frame.header;
    if (header.message_type != .hello or header.payload_len != frame.payload.len) return Error.NotHello;
    if (header.stream_id != 0 or header.sequence != 0) return Error.InvalidHeader;

    const parsed = try protocol.control.parseObject(allocator, frame.payload);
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

/// Highest supported version in the inclusive intersection of the offer and
/// the daemon range.
pub fn selectVersion(hello: *const Hello) Error!u32 {
    if (hello.min_version > hello.max_version) return Error.InvalidHandshake;
    const low = @max(hello.min_version, version_min);
    const high = @min(hello.max_version, version_max);
    if (low > high) return Error.MissingCommonVersion;
    return high;
}

pub fn engineMatches(hello: *const Hello, engine_build_id: []const u8) bool {
    return std.mem.eql(u8, hello.engine_build_id, engine_build_id);
}

/// JSON payload for WELCOME. The caller owns the returned bytes.
pub fn encodeWelcome(allocator: std.mem.Allocator, welcome: *const Welcome) ![]u8 {
    if (!validEngineId(welcome.engine_build_id)) return Error.InvalidHandshake;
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

fn readUnsigned(comptime T: type, value: std.json.Value) ?T {
    if (value != .number_string) return null;
    const token = value.number_string;
    if (token.len == 0) return null;
    for (token) |byte| {
        if (byte < '0' or byte > '9') return null;
    }
    return std.fmt.parseInt(T, token, 10) catch null;
}

fn writeHex(id: *const [16]u8, out: *[32]u8) void {
    const digits = "0123456789abcdef";
    for (id, 0..) |byte, index| {
        out[index * 2] = digits[byte >> 4];
        out[index * 2 + 1] = digits[byte & 0x0f];
    }
}

const testing = std.testing;
const encoder = protocol.encoder;
const Decoder = protocol.Decoder;

fn helloPayload(allocator: std.mem.Allocator, min: u32, max: u32, kind: []const u8, engine: []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, .{
        .min_version = min,
        .max_version = max,
        .client_kind = kind,
        .engine_build_id = engine,
    }, .{});
}

fn decodeOne(allocator: std.mem.Allocator, message_type: protocol.MessageType, payload: []const u8) !protocol.Frame {
    var storage: [1024]u8 = undefined;
    const bytes = try encoder.encode(&storage, .{ .message_type = message_type, .payload = payload });
    var decoder = Decoder.init(limits.control_json_max);
    defer decoder.deinit(allocator);
    var rest: []const u8 = bytes;
    return (try decoder.next(allocator, &rest)) orelse error.NoFrame;
}

test "hello parses every required field and selects the highest common version" {
    const payload = try helloPayload(testing.allocator, 0, 7, "app", "libghostty-vt-1.0.2");
    defer testing.allocator.free(payload);
    const frame = try decodeOne(testing.allocator, .hello, payload);
    defer frame.deinit(testing.allocator);

    const hello = try decodeHello(testing.allocator, frame);
    defer hello.deinit();
    try testing.expectEqual(@as(u32, 0), hello.min_version);
    try testing.expectEqual(@as(u32, 7), hello.max_version);
    try testing.expectEqual(ClientKind.app, hello.client_kind);
    try testing.expectEqualStrings("libghostty-vt-1.0.2", hello.engine_build_id);
    try testing.expectEqual(@as(u32, 0), try selectVersion(&hello));
    try testing.expect(engineMatches(&hello, "libghostty-vt-1.0.2"));
    try testing.expect(!engineMatches(&hello, "libghostty-vt-1.0.3"));
}

test "hello rejects older and newer offers with no common version" {
    for ([_][2]u32{ .{ 1, 3 }, .{ 0, 0 } }) |range| {
        const payload = try helloPayload(testing.allocator, range[0], range[1], "cli", "x");
        defer testing.allocator.free(payload);
        const frame = try decodeOne(testing.allocator, .hello, payload);
        defer frame.deinit(testing.allocator);
        const hello = try decodeHello(testing.allocator, frame);
        defer hello.deinit();
        if (range[0] == 0) {
            try testing.expectEqual(@as(u32, 0), try selectVersion(&hello));
        } else {
            try testing.expectError(Error.MissingCommonVersion, selectVersion(&hello));
        }
    }
}

test "hello rejects malformed fields and a non-hello first frame" {
    const cases = [_][]const u8{
        "{}",
        "{\"min_version\":0}",
        "{\"min_version\":1,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"wire\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"\"}",
        "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"bad id\"}",
        "{\"min_version\":\"0\",\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":-1,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
        "{\"min_version\":4294967296,\"max_version\":4294967296,\"client_kind\":\"app\",\"engine_build_id\":\"x\"}",
    };
    for (cases) |payload| {
        const frame = try decodeOne(testing.allocator, .hello, payload);
        defer frame.deinit(testing.allocator);
        try testing.expectError(Error.InvalidHandshake, decodeHello(testing.allocator, frame));
    }

    const duplicate = try decodeOne(testing.allocator, .hello, "{\"min_version\":0,\"max_version\":0,\"client_kind\":\"app\",\"engine_build_id\":\"x\",\"min_version\":1}");
    defer duplicate.deinit(testing.allocator);
    try testing.expectError(error.DuplicateKey, decodeHello(testing.allocator, duplicate));

    const wrong = try decodeOne(testing.allocator, .welcome, "{}");
    defer wrong.deinit(testing.allocator);
    try testing.expectError(Error.NotHello, decodeHello(testing.allocator, wrong));
}

test "welcome carries the selected version, id, engine and limits" {
    const welcome: Welcome = .{
        .daemon_id = .{ 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10 },
        .engine_build_id = default_engine_build_id,
    };
    const payload = try encodeWelcome(testing.allocator, &welcome);
    defer testing.allocator.free(payload);

    const parsed = try protocol.control.parseObject(testing.allocator, payload);
    defer parsed.deinit();
    const object = parsed.value.object;
    try testing.expectEqualStrings("0", object.get("version").?.number_string);
    try testing.expectEqualStrings("0123456789abcdeffedcba9876543210", object.get("daemon_id").?.string);
    try testing.expectEqualStrings(default_engine_build_id, object.get("engine_build_id").?.string);
    const advertised = object.get("limits").?.object;
    try testing.expectEqualStrings("1048576", advertised.get("frame_payload_bytes").?.number_string);
    try testing.expectEqualStrings("64", advertised.get("clients").?.number_string);
    try testing.expectEqualStrings("16", advertised.get("control_json_depth").?.number_string);
}

test "engine ids are bounded to the documented alphabet" {
    try testing.expect(validEngineId("a"));
    try testing.expect(validEngineId("AZaz09._:+-"));
    try testing.expect(!validEngineId(""));
    try testing.expect(!validEngineId("space id"));
    try testing.expect(!validEngineId("slash/id"));
    const too_long: [129]u8 = @splat('a');
    try testing.expect(!validEngineId(&too_long));
    const at_limit: [128]u8 = @splat('a');
    try testing.expect(validEngineId(&at_limit));
}
