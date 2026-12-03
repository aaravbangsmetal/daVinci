//! Client core: daemon connections and pane mirrors, plus the C ABI in
//! include/. One `App` owns the I/O thread for the connection layer; the C
//! ABI adds immutable frame acquisition on top.

const std = @import("std");

const terminal = @import("terminal");
const protocol = @import("protocol");

pub const abi = @import("abi.zig");
pub const core = @import("client.zig");
pub const Client = core.Client;
pub const Session = core.Session;

pub const version = "0.0.0";
pub const machine = @import("id.zig");
pub const transport = @import("transport.zig");
pub const backoff = @import("backoff.zig");
pub const session = @import("session.zig");
pub const attach = @import("attach.zig");
pub const connection = @import("connection.zig");
pub const app = @import("app.zig");

pub const MachineId = machine.MachineId;
pub const ScopedId = machine.ScopedId;
pub const App = app.App;
pub const Connection = connection.Connection;

/// The first C ABI symbol, so the app shell (P0.3) can prove it links.
export fn davinci_client_version() [*:0]const u8 {
    return version;
}

export fn davinci_client_abi_version() u32 {
    return abi.abi_version;
}

export fn davinci_client_new(
    wake: ?*const fn (?*anyopaque) callconv(.c) void,
    context: ?*anyopaque,
) ?*Client {
    const callback: ?core.Wake = if (wake) |value| .{
        .context = context,
        .callback = value,
    } else null;
    return Client.init(std.heap.c_allocator, callback) catch null;
}

export fn davinci_client_free(client: ?*Client) void {
    const value = client orelse return;
    value.deinit();
}

export fn davinci_client_connect(client: ?*Client, socket_path: ?[*:0]const u8) abi.Status {
    const value = client orelse return .invalid_argument;
    _ = value;
    const path = socket_path orelse return .invalid_argument;
    if (std.mem.span(path).len == 0) return .invalid_argument;
    // P6.1 owns the transport. The ABI is fixed first so the app can build
    // and the frame path can be tested without a daemon.
    return .unavailable;
}

export fn davinci_client_request(
    client: ?*Client,
    request_id: u64,
    method: ?[*:0]const u8,
    json: ?[*]const u8,
    json_len: usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    _ = value;
    _ = request_id;
    const name = method orelse return .invalid_argument;
    if (std.mem.span(name).len == 0) return .invalid_argument;
    if (json == null and json_len != 0) return .invalid_argument;
    return .unavailable;
}

export fn davinci_client_attach(
    client: ?*Client,
    pane_id: ?[*]const u8,
    size: ?*const abi.ViewSize,
    out_stream_id: ?*u64,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const id = pane_id orelse return .invalid_argument;
    const requested = size orelse return .invalid_argument;
    const out = out_stream_id orelse return .invalid_argument;
    if (requested.size < @sizeOf(abi.ViewSize)) return .invalid_argument;

    var pane: [16]u8 = undefined;
    @memcpy(&pane, id[0..16]);
    const session = value.attach(pane, requested.*) catch |err| return statusFor(err);
    out.* = session.stream_id;
    return .ok;
}

export fn davinci_client_detach(client: ?*Client, stream_id: u64) abi.Status {
    const value = client orelse return .invalid_argument;
    if (!value.detach(stream_id)) return .not_found;
    return .ok;
}

export fn davinci_client_set_view_size(
    client: ?*Client,
    stream_id: u64,
    size: ?*const abi.ViewSize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const requested = size orelse return .invalid_argument;
    const session = value.find(stream_id) orelse return .not_found;
    session.resize(requested.*) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_send_key(
    client: ?*Client,
    stream_id: u64,
    key: ?*const abi.Key,
) abi.Status {
    const value = client orelse return .invalid_argument;
    _ = value.find(stream_id) orelse return .not_found;
    const event = key orelse return .invalid_argument;
    if (event.size < @sizeOf(abi.Key)) return .invalid_argument;
    if (event.text == null and event.text_len != 0) return .invalid_argument;
    return .not_connected;
}

export fn davinci_client_send_mouse(
    client: ?*Client,
    stream_id: u64,
    mouse: ?*const abi.Mouse,
) abi.Status {
    const value = client orelse return .invalid_argument;
    _ = value.find(stream_id) orelse return .not_found;
    const event = mouse orelse return .invalid_argument;
    if (event.size < @sizeOf(abi.Mouse)) return .invalid_argument;
    if (!std.math.isFinite(event.x) or !std.math.isFinite(event.y)) return .invalid_argument;
    return .not_connected;
}

export fn davinci_client_send_paste(
    client: ?*Client,
    stream_id: u64,
    paste_id: u32,
    last: u8,
    bytes: ?[*]const u8,
    len: usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    _ = value.find(stream_id) orelse return .not_found;
    _ = paste_id;
    _ = last;
    if (bytes == null and len != 0) return .invalid_argument;
    return .not_connected;
}

export fn davinci_client_send_text(
    client: ?*Client,
    stream_id: u64,
    bytes: ?[*]const u8,
    len: usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    _ = value.find(stream_id) orelse return .not_found;
    if (bytes == null and len != 0) return .invalid_argument;
    return .not_connected;
}

export fn davinci_client_acquire_frame(
    client: ?*Client,
    stream_id: u64,
    out_frame: ?*?*const abi.Frame,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const out = out_frame orelse return .invalid_argument;
    const session = value.find(stream_id) orelse return .not_found;
    const frame = session.acquireFrame(value.allocator) catch |err| return statusFor(err);
    out.* = &frame.abi;
    return .ok;
}

export fn davinci_client_release_frame(client: ?*Client, frame: ?*abi.Frame) void {
    const value = frame orelse return;
    const wrapper: *core.Frame = @fieldParentPtr("abi", value);
    const allocator = if (client) |entry| entry.allocator else std.heap.c_allocator;
    wrapper.deinit();
    allocator.destroy(wrapper);
}

export fn davinci_client_set_selection(
    client: ?*Client,
    stream_id: u64,
    selection: ?*const abi.Selection,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const session = value.find(stream_id) orelse return .not_found;
    const requested = selection orelse return .invalid_argument;
    session.setSelection(requested.*) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_selection_text(
    client: ?*Client,
    stream_id: u64,
    buffer: ?[*]u8,
    capacity: usize,
    out_len: ?*usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const session = value.find(stream_id) orelse return .not_found;
    const length = out_len orelse return .invalid_argument;
    const bytes = session.selectionText(value.allocator) catch |err| return statusFor(err);
    defer value.allocator.free(bytes);
    length.* = bytes.len;
    if (buffer == null) return .ok;
    if (capacity < bytes.len) return .limit_exceeded;
    @memcpy(buffer.?[0..bytes.len], bytes);
    return .ok;
}

export fn davinci_client_search(
    client: ?*Client,
    stream_id: u64,
    needle: ?[*]const u8,
    needle_len: usize,
    flags: u32,
    out_result: ?*abi.SearchResult,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const session = value.find(stream_id) orelse return .not_found;
    const text = needle orelse return .invalid_argument;
    const out = out_result orelse return .invalid_argument;
    if (needle_len == 0) return .invalid_argument;
    out.* = session.search(value.allocator, text[0..needle_len], flags) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_scroll(
    client: ?*Client,
    stream_id: u64,
    kind: u32,
    value: i32,
) abi.Status {
    const client_value = client orelse return .invalid_argument;
    const session = client_value.find(stream_id) orelse return .not_found;
    session.scroll(kind, value) catch |err| return statusFor(err);
    return .ok;
}

fn statusFor(err: anyerror) abi.Status {
    return switch (err) {
        error.InvalidArgument, error.InvalidValue => .invalid_argument,
        error.OutOfMemory => .out_of_memory,
        error.NotFound => .not_found,
        error.LimitExceeded, error.OutOfSpace => .limit_exceeded,
        error.TerminalFailed, error.ProcessingFailed => .protocol_error,
        else => .io_error,
    };
}


test {
    std.testing.refAllDecls(@This());
    _ = transport;
    _ = backoff;
    _ = session;
    _ = attach;
    _ = connection;
    _ = app;
    _ = machine;
    _ = @import("client.zig");
    _ = @import("frame-test.zig");
}

test "version is exported as a C string" {
    try std.testing.expectEqualStrings(version, std.mem.span(davinci_client_version()));
}

test "abi version matches the header" {
    try std.testing.expectEqual(@as(u32, 1), davinci_client_abi_version());
}

test "client sees terminal and protocol" {
    try std.testing.expectEqualStrings("terminal", terminal.module_name);
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
}

test "the client engine build matches the daemon's pinned identifier" {
    try std.testing.expect(protocol.handshake.validEngineId(connection.engine_build_id));
    try std.testing.expectEqualStrings("libghostty-vt-1.0.2", connection.engine_build_id);
}

test "C ABI symbols drive a local session end to end" {
    const testing = std.testing;
    const client = davinci_client_new(null, null) orelse return error.OutOfMemory;
    defer davinci_client_free(client);

    var pane: [16]u8 = @splat(0);
    pane[15] = 1;
    var requested = abi.ViewSize{
        .size = @sizeOf(abi.ViewSize),
        .cols = 16,
        .rows = 2,
        .cell_width = 8,
        .cell_height = 16,
    };
    var stream_id: u64 = 0;
    try testing.expectEqual(abi.Status.ok, davinci_client_attach(client, &pane, &requested, &stream_id));
    try testing.expect(stream_id != 0);

    const session = client.find(stream_id).?;
    try session.write("c abi");

    var out: ?*const abi.Frame = null;
    try testing.expectEqual(abi.Status.ok, davinci_client_acquire_frame(client, stream_id, &out));
    const frame = out.?;
    try testing.expectEqual(@as(u32, 'c'), frame.cells[0].text);
    try testing.expectEqual(@as(u32, 16), frame.cols);
    davinci_client_release_frame(client, @constCast(frame));

    try testing.expectEqual(abi.Status.ok, davinci_client_detach(client, stream_id));
    try testing.expectEqual(abi.Status.not_found, davinci_client_detach(client, stream_id));
}
