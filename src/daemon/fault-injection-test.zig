//! Fault injection at the daemon's client boundary.
//!
//! A client can die at any byte of the handshake or a request. The daemon
//! must release that connection without leaking state or disturbing a later
//! client. The in-memory client suite covers mirror consistency at the same
//! boundaries; this suite covers the owning daemon.

const std = @import("std");
const c = std.c;
const testing = std.testing;
const protocol = @import("protocol");
const limits = protocol.limits;
const socket = @import("socket.zig");
const service_mod = @import("service.zig");
const handshake = @import("handshake.zig");

const Service = service_mod.Service;

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
extern "c" fn fork() std.c.pid_t;

const wait: c.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };

fn connectPath(path: [:0]const u8) !c.fd_t {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = try std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0);
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    if (c.connect(fd, @ptrCast(&address), address.len) != 0) return error.Connect;
    _ = c.fcntl(fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true })));
    return fd;
}

fn writeAll(fd: c.fd_t, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const count = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (count > 0) {
            offset += @intCast(count);
            continue;
        }
        if (count < 0 and c.errno(count) == .INTR) continue;
        return error.WriteFailed;
    }
}

fn drainPeer(service: *Service) !void {
    var turns: usize = 0;
    while (service.peerCount() != 0) : (turns += 1) {
        if (turns == 200) return error.PeerStuck;
        try service.step(&wait);
    }
}

fn buildScript(allocator: std.mem.Allocator) ![]u8 {
    var script: std.ArrayList(u8) = .empty;
    errdefer script.deinit(allocator);

    const hello = try std.json.Stringify.valueAlloc(allocator, .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = "cli",
        .engine_build_id = handshake.default_engine_build_id,
    }, .{});
    defer allocator.free(hello);
    var buffer: [2048]u8 = undefined;
    try script.appendSlice(allocator, try protocol.encode(&buffer, .{ .message_type = .hello, .payload = hello }));

    const request = "{\"request_id\":0,\"method\":\"server.status\",\"params\":{}}";
    try script.appendSlice(allocator, try protocol.encode(&buffer, .{ .message_type = .request, .payload = request }));
    return script.toOwnedSlice(allocator);
}

fn readResponse(service: *Service, fd: c.fd_t) !protocol.Frame {
    var decoder = protocol.Decoder.init(limits.control_json_max);
    defer decoder.deinit(testing.allocator);
    var scratch: [4096]u8 = undefined;
    var turns: usize = 0;
    while (turns < 200) : (turns += 1) {
        const count = c.read(fd, &scratch, scratch.len);
        if (count > 0) {
            var rest: []const u8 = scratch[0..@intCast(count)];
            while (try decoder.next(testing.allocator, &rest)) |frame| {
                if (frame.header.message_type == .response) return frame;
                frame.deinit(testing.allocator);
            }
            continue;
        }
        if (count < 0 and c.errno(count) != .AGAIN) return error.ReadFailed;
        try service.step(&wait);
    }
    return error.Timeout;
}

test "killing a client at every byte boundary leaves the daemon serving" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-fault.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 8);
    var service = try Service.init(testing.allocator, listener, .{ .daemon_id = @splat(0x15) });
    defer service.deinit();

    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try std.fmt.bufPrintSentinel(
        &socket_buffer,
        "{s}/Library/Application Support/daVinci/run/davincid.sock",
        .{home_path},
        0,
    );

    const script = try buildScript(testing.allocator);
    defer testing.allocator.free(script);

    var split: usize = 0;
    while (split <= script.len) : (split += 1) {
        const client = try connectPath(socket_path);
        try service.step(&wait);
        try testing.expectEqual(@as(usize, 1), service.peerCount());

        writeAll(client, script[0..split]) catch {};
        _ = c.close(client);
        try drainPeer(&service);
    }

    // A complete client still gets its response after every earlier kill.
    const client = try connectPath(socket_path);
    defer _ = c.close(client);
    try service.step(&wait);
    try writeAll(client, script);
    const response = try readResponse(&service, client);
    defer response.deinit(testing.allocator);
    const parsed = try protocol.control.parseObject(testing.allocator, response.payload);
    defer parsed.deinit();
    try testing.expect(parsed.value.object.get("result") != null);

    _ = c.close(client);
    try drainPeer(&service);
}

test "a client killed during a slow handshake does not hold a peer slot" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-fault-slow.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 8);
    var service = try Service.init(testing.allocator, listener, .{ .daemon_id = @splat(0x16) });
    defer service.deinit();

    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try std.fmt.bufPrintSentinel(
        &socket_buffer,
        "{s}/Library/Application Support/daVinci/run/davincid.sock",
        .{home_path},
        0,
    );

    // Fill every peer slot with an incomplete handshake, then kill them all.
    var clients: [limits.clients_max]c.fd_t = undefined;
    var opened: usize = 0;
    defer {
        for (clients[0..opened]) |fd| _ = c.close(fd);
    }
    while (opened < limits.clients_max) : (opened += 1) {
        clients[opened] = try connectPath(socket_path);
        try service.step(&wait);
    }
    try testing.expectEqual(limits.clients_max, service.peerCount());

    for (clients[0..opened]) |fd| _ = c.close(fd);
    opened = 0;
    try drainPeer(&service);

    // The slots are reusable after the kills.
    const client = try connectPath(socket_path);
    defer _ = c.close(client);
    try service.step(&wait);
    try testing.expectEqual(@as(usize, 1), service.peerCount());
}

test "descriptor exhaustion while opening the listener leaves the runtime reusable" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-fault-fd.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const pid = fork();
    if (pid == 0) {
        var lim: std.c.rlimit = undefined;
        if (c.getrlimit(.NOFILE, &lim) != 0) c._exit(1);
        const original = lim.cur;
        lim.cur = @min(original, 64);
        if (c.setrlimit(.NOFILE, &lim) != 0) c._exit(2);

        var held: [256]c.fd_t = undefined;
        var count: usize = 0;
        while (count < held.len) {
            const fd = c.open("/dev/null", .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
            if (fd < 0) break;
            held[count] = fd;
            count += 1;
        }
        if (count == 0) c._exit(3);

        if (socket.Listener.open(home_path, 4)) |listener| {
            listener.close();
            c._exit(4);
        } else |_| {}

        for (held[0..count]) |fd| _ = c.close(fd);
        lim.cur = original;
        if (c.setrlimit(.NOFILE, &lim) != 0) c._exit(5);

        var listener = socket.Listener.open(home_path, 4) catch c._exit(6);
        listener.close();
        c._exit(0);
    }
    if (pid < 0) return error.ForkFailed;
    var status: c_int = 0;
    if (c.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    try testing.expectEqual(@as(c_int, 0), status);

    // The lock and runtime directory are reusable after the failed attempt.
    var listener = try socket.Listener.open(home_path, 4);
    listener.close();
}
