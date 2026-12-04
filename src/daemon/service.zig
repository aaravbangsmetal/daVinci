//! Local daemon service: accept authenticated peers, run the HELLO/WELCOME
//! bootstrap and bound per-connection state on the one kqueue loop.

const std = @import("std");
const c = std.c;
const limits = @import("protocol").limits;
const protocol = @import("protocol");
const model = @import("model");
const pty = @import("pty");
const event_loop = @import("event-loop.zig");
const panes = @import("panes.zig");
const socket = @import("socket.zig");
const peer = @import("peer.zig");
const handshake = @import("handshake.zig");
const requests = @import("requests.zig");
const subscriptions = @import("subscriptions.zig");
const lifecycle = @import("lifecycle.zig");
const signals = @import("signals.zig");

const EventLoop = event_loop.EventLoop;
const ControlHandle = event_loop.ControlHandle;
const PaneHandle = event_loop.PaneHandle;
const ControlReady = event_loop.ControlReady;
const Stop = event_loop.Stop;

pub const Options = struct {
    daemon_id: ?[16]u8 = null,
    engine_build_id: []const u8 = handshake.default_engine_build_id,
    advertised_limits: handshake.Limits = .{},
    handshake_deadline_ms: u64 = limits.handshake_deadline_ms,
    partial_frame_deadline_ms: u64 = limits.partial_frame_deadline_ms,
};

pub const StopReason = union(enum) {
    signal: c_int,
    request,
};

pub const Peer = struct {
    connection: peer.Connection,
    handle: ControlHandle,
    requests: requests.Table = .{},
    subscriptions: subscriptions.Table = .{},
};

pub const Service = struct {
    allocator: std.mem.Allocator,
    loop: EventLoop,
    listener: socket.Listener,
    listener_handle: ControlHandle,
    peers: [limits.clients_max]?Peer = @splat(null),
    pane_slots: [limits.panes_max]?*panes.Pane = @splat(null),
    scratch: [limits.pty_read_budget]u8 = undefined,
    daemon_id: [16]u8,
    engine_build_id: []const u8,
    advertised_limits: handshake.Limits,
    handshake_deadline_ms: u64,
    partial_frame_deadline_ms: u64,
    /// The model revision advertised by `server.status` and checked by
    /// `server.stop`. P5.3 updates this when it applies model actions; a
    /// daemon without a model starts at zero.
    model_revision: u64 = 0,
    stop_reason: ?StopReason = null,
    wake: ?*signals.Relay = null,
    wake_handle: ?ControlHandle = null,

    /// Takes ownership of `listener` on success. On error the caller still
    /// owns it and must close it.
    pub fn init(allocator: std.mem.Allocator, listener: socket.Listener, options: Options) !Service {
        if (!handshake.validEngineId(options.engine_build_id)) return error.InvalidEngineId;
        var daemon_id = options.daemon_id orelse blk: {
            var id: [16]u8 = undefined;
            c.arc4random_buf(&id, id.len);
            break :blk id;
        };
        if (std.mem.allEqual(u8, &daemon_id, 0)) daemon_id[15] = 1;

        var loop = try EventLoop.init(allocator);
        errdefer loop.deinit();
        const listener_handle = try loop.watchControl(listener.fd);
        errdefer loop.unwatchControl(listener_handle) catch {};

        return .{
            .allocator = allocator,
            .loop = loop,
            .listener = listener,
            .listener_handle = listener_handle,
            .daemon_id = daemon_id,
            .engine_build_id = options.engine_build_id,
            .advertised_limits = options.advertised_limits,
            .handshake_deadline_ms = options.handshake_deadline_ms,
            .partial_frame_deadline_ms = options.partial_frame_deadline_ms,
        };
    }

    pub fn deinit(self: *Service) void {
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| {
                pane.deinit();
                slot.* = null;
            }
        }
        for (&self.peers) |*slot| {
            if (slot.*) |*entry| {
                self.loop.unwatchControl(entry.handle) catch {};
                entry.subscriptions.deinit(self.allocator);
                entry.requests.clear();
                entry.connection.deinit(self.allocator);
                slot.* = null;
            }
        }
        if (self.wake_handle) |handle| self.loop.unwatchControl(handle) catch {};
        self.loop.unwatchControl(self.listener_handle) catch {};
        self.loop.deinit();
        self.listener.close();
        self.* = undefined;
    }

    pub fn peerCount(self: *const Service) usize {
        var count: usize = 0;
        for (self.peers) |slot| if (slot != null) {
            count += 1;
        };
        return count;
    }

    pub fn revision(self: *const Service) u64 {
        return self.model_revision;
    }

    pub fn stopReason(self: *const Service) ?StopReason {
        return self.stop_reason;
    }

    /// Borrow a signal relay's read end as a control descriptor. The relay
    /// outlives the service; draining it records the stop reason.
    pub fn watchWake(self: *Service, relay: *signals.Relay) !void {
        if (self.wake_handle != null) return error.AlreadyWatchingWake;
        const handle = try self.loop.watchControl(relay.read_fd);
        self.wake = relay;
        self.wake_handle = handle;
    }

    /// Close every authenticated or handshaking peer. Panes are terminated by
    /// their owning task before this is used on a clean stop.
    pub fn disconnectAll(self: *Service) usize {
        var count: usize = 0;
        for (&self.peers) |*slot| {
            if (slot.*) |entry| {
                self.closePeer(entry.handle);
                count += 1;
            }
        }
        return count;
    }

    pub fn paneCount(self: *const Service) usize {
        var count: usize = 0;
        for (self.pane_slots) |slot| {
            if (slot != null) count += 1;
        }
        return count;
    }

    fn freePaneSlot(self: *Service) ?usize {
        for (&self.pane_slots, 0..) |*slot, index| {
            if (slot.* == null) return index;
        }
        return null;
    }

    fn findPaneRuntime(self: *Service, handle: PaneHandle) ?*panes.Pane {
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| {
                if (pane.handle) |owned| if (owned == handle) return pane;
            }
        }
        return null;
    }

    fn removePaneRuntime(self: *Service, handle: PaneHandle) ?*panes.Pane {
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| {
                if (pane.handle) |owned| if (owned == handle) {
                    slot.* = null;
                    return pane;
                };
            }
        }
        return null;
    }

    /// Adopts a spawned child as an authoritative pane. The service takes
    /// ownership of the child and its runtime on success. A failure before
    /// adoption leaves the caller owning `child`, which is aborted here.
    pub fn spawnPane(self: *Service, id: model.Id, child: pty.Child) !*panes.Pane {
        var owned = child;
        const slot = self.freePaneSlot() orelse {
            owned.abort();
            return error.PaneLimit;
        };
        const runtime = panes.Pane.create(self.allocator, &self.loop, id, owned.pty.size) catch |err| {
            owned.abort();
            return err;
        };
        errdefer runtime.deinit();
        const handle = self.loop.addChild(owned) catch |err| {
            owned.abort();
            return err;
        };
        runtime.attachHandle(handle);
        self.pane_slots[slot] = runtime;
        return runtime;
    }

    /// Registers a pane already attached to this service's loop. Used by
    /// owners that built the PTY and runtime together before handing them off.
    pub fn adoptPaneRuntime(self: *Service, runtime: *panes.Pane) !void {
        if (runtime.loop != &self.loop) return error.ForeignPaneLoop;
        const slot = self.freePaneSlot() orelse return error.PaneLimit;
        self.pane_slots[slot] = runtime;
    }

    /// Waits for readiness once and services every reported control.
    pub fn step(self: *Service, timeout: ?*const c.timespec) !void {
        var sink: Sink = .{ .service = self };
        try self.loop.runOnce(timeout, &sink);
    }

    pub fn run(self: *Service) !void {
        while (true) {
            if (self.stop_reason != null) {
                self.flushAllPeers();
                return;
            }
            const now = peer.monotonicMs();
            self.closeExpired(now);
            var timeout: ?*const c.timespec = null;
            var timeout_value: c.timespec = undefined;
            if (self.nextDeadline()) |deadline| {
                const delta = if (deadline > now) deadline - now else 0;
                timeout_value = .{
                    .sec = @intCast(delta / 1000),
                    .nsec = @intCast((delta % 1000) * std.time.ns_per_ms),
                };
                timeout = &timeout_value;
            }
            try self.step(timeout);
        }
    }

    fn flushAllPeers(self: *Service) void {
        for (&self.peers) |*slot| {
            if (slot.*) |*entry| {
                _ = entry.connection.flush() catch {
                    self.closePeer(entry.handle);
                    continue;
                };
                self.loop.setControlWrite(entry.handle, entry.connection.hasPendingWrite()) catch {
                    self.closePeer(entry.handle);
                };
            }
        }
    }

    fn nextDeadline(self: *const Service) ?u64 {
        var earliest: ?u64 = null;
        for (self.peers) |slot| {
            if (slot) |entry| {
                const deadline = entry.connection.nextDeadline() orelse continue;
                earliest = if (earliest) |current| @min(current, deadline) else deadline;
            }
        }
        return earliest;
    }

    fn closeExpired(self: *Service, now: u64) void {
        for (&self.peers) |*slot| {
            if (slot.*) |entry| {
                if (!entry.connection.expired(now)) continue;
                self.closePeer(entry.handle);
            }
        }
    }

    fn closePeer(self: *Service, handle: ControlHandle) void {
        for (&self.peers) |*slot| {
            const entry = &(slot.* orelse continue);
            if (entry.handle != handle) continue;
            self.loop.unwatchControl(handle) catch {};
            entry.subscriptions.deinit(self.allocator);
            entry.requests.clear();
            entry.connection.deinit(self.allocator);
            slot.* = null;
            return;
        }
    }

    fn findPeer(self: *Service, handle: ControlHandle) ?*Peer {
        for (&self.peers) |*slot| {
            if (slot.*) |*entry| if (entry.handle == handle) return entry;
        }
        return null;
    }

    fn addPeer(self: *Service, fd: c.fd_t) !void {
        const slot = for (&self.peers, 0..) |*candidate, index| {
            if (candidate.* == null) break index;
        } else {
            _ = c.close(fd);
            return error.PeerLimit;
        };
        const handle = self.loop.watchControl(fd) catch |err| {
            _ = c.close(fd);
            return err;
        };
        self.peers[slot] = .{
            .connection = peer.Connection.init(fd, .{
                .daemon_id = self.daemon_id,
                .engine_build_id = self.engine_build_id,
                .advertised_limits = self.advertised_limits,
                .handshake_deadline_ms = self.handshake_deadline_ms,
                .partial_frame_deadline_ms = self.partial_frame_deadline_ms,
            }, peer.monotonicMs()),
            .handle = handle,
        };
    }

    fn acceptReady(self: *Service) !void {
        var accepted: usize = 0;
        while (accepted < limits.clients_max) {
            const acceptance = self.listener.accept() catch return;
            switch (acceptance) {
                .exhausted => return,
                .skipped => continue,
                .peer => |fd| {
                    if (self.peerCount() >= limits.clients_max) {
                        _ = c.close(fd);
                        return;
                    }
                    accepted += 1;
                    self.addPeer(fd) catch continue;
                },
            }
        }
    }

    fn peerReady(self: *Service, handle: ControlHandle, ready: ControlReady) void {
        const entry = self.findPeer(handle) orelse return;
        if (ready.read) {
            var sink: FrameSink = .{ .service = self };
            entry.connection.onReadable(self.allocator, &self.scratch, peer.monotonicMs(), &sink) catch {
                self.closePeer(handle);
                return;
            };
        }
        if (ready.write) {
            _ = entry.connection.flush() catch {
                self.closePeer(handle);
                return;
            };
        }
        const want_write = entry.connection.hasPendingWrite();
        self.loop.setControlWrite(handle, want_write) catch {
            self.closePeer(handle);
        };
    }

    fn onPeerFrame(self: *Service, entry: *Peer, frame: protocol.Frame) !void {
        switch (frame.header.message_type) {
            .request => try self.handleRequest(entry, frame),
            .output_ack => try applyOutputAck(entry, frame, peer.monotonicMs()),
            else => {},
        }
    }

    /// The protocol codec validates the 16-byte payload; the subscription
    /// table alone decides whether the stream and counters are valid.
    fn applyOutputAck(entry: *Peer, frame: protocol.Frame, now_ms: u64) !void {
        const ack = (try protocol.binary.decode(.output_ack, frame.payload)).output_ack;
        _ = try entry.subscriptions.ackPayloadAt(frame.header.stream_id, ack, now_ms);
    }

    /// Structural errors close the connection. Valid requests are dispatched
    /// in arrival order; methods owned by later tasks receive a stable
    /// `unsupported` reply so clients can distinguish them from a bad frame.
    fn handleRequest(self: *Service, entry: *Peer, frame: protocol.Frame) !void {
        const request = try protocol.control.decodeRequest(self.allocator, entry.connection.version, frame);
        defer request.deinit();
        try entry.requests.add(.{ .request_id = request.request_id });
        defer _ = entry.requests.remove(request.request_id);

        switch (request.outcome) {
            .rejected => |rejection| try self.replyError(entry, request.request_id, @tagName(rejection), "The request was rejected."),
            .call => |call| switch (call.method) {
                .@"server.status" => try self.replyStatus(entry, request.request_id),
                .@"server.stop" => try self.stopDaemon(entry, request.request_id, call.params),
                else => try self.replyError(entry, request.request_id, "unsupported", "The daemon does not implement this method yet."),
            },
        }
    }

    fn replyStatus(self: *Service, entry: *Peer, request_id: u64) !void {
        var id: [32]u8 = undefined;
        lifecycle.writeId(&self.daemon_id, &id);
        const Result = struct { daemon_id: []const u8, revision: u64 };
        try self.replyResult(entry, request_id, Result{ .daemon_id = &id, .revision = self.model_revision });
    }

    fn stopDaemon(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id_value = params.get("daemon_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The request is missing a daemon ID.");
        if (id_value != .string) return self.replyError(entry, request_id, "invalid_params", "The daemon ID is invalid.");
        const requested_id = lifecycle.parseId(id_value.string) orelse
            return self.replyError(entry, request_id, "invalid_params", "The daemon ID is invalid.");
        if (!std.mem.eql(u8, &requested_id, &self.daemon_id))
            return self.replyError(entry, request_id, "not_found", "The daemon ID does not match.");

        const revision_value = params.get("expected_revision") orelse
            return self.replyError(entry, request_id, "invalid_params", "The request is missing a revision.");
        if (revision_value != .number_string)
            return self.replyError(entry, request_id, "invalid_params", "The revision is invalid.");
        const expected = std.fmt.parseInt(u64, revision_value.number_string, 10) catch
            return self.replyError(entry, request_id, "invalid_params", "The revision is invalid.");
        if (expected != self.model_revision)
            return self.replyError(entry, request_id, "revision_conflict", "The layout changed.");
        if (self.stop_reason != null)
            return self.replyError(entry, request_id, "invalid_params", "The daemon is already stopping.");

        try self.replyResult(entry, request_id, .{});
        self.stop_reason = .request;
    }

    fn replyResult(self: *Service, entry: *Peer, request_id: u64, result: anytype) !void {
        const payload = try std.json.Stringify.valueAlloc(self.allocator, .{
            .request_id = request_id,
            .result = result,
        }, .{});
        defer self.allocator.free(payload);
        try entry.connection.queue(self.allocator, .{ .message_type = .response, .payload = payload });
    }

    fn replyError(self: *Service, entry: *Peer, request_id: u64, code: []const u8, message: []const u8) !void {
        const payload = try std.json.Stringify.valueAlloc(self.allocator, .{
            .request_id = request_id,
            .@"error" = .{ .code = code, .message = message },
        }, .{});
        defer self.allocator.free(payload);
        try entry.connection.queue(self.allocator, .{ .message_type = .response, .payload = payload });
    }
};

const Sink = struct {
    service: *Service,

    pub fn onControl(self: *Sink, _: *EventLoop, handle: ControlHandle, ready: ControlReady) !void {
        if (handle == self.service.listener_handle) {
            if (ready.read) try self.service.acceptReady();
            return;
        }
        if (self.service.wake_handle) |wake| if (handle == wake) {
            if (ready.read) {
                if (self.service.wake.?.drain()) |number| {
                    if (self.service.stop_reason == null) self.service.stop_reason = .{ .signal = number };
                }
            }
            return;
        };
        self.service.peerReady(handle, ready);
    }

    pub fn onOutput(self: *Sink, _: *EventLoop, handle: PaneHandle, bytes: []const u8) !void {
        const pane = self.service.findPaneRuntime(handle) orelse return error.UnknownPane;
        try pane.processOutput(bytes);
    }

    pub fn onStop(_: *Sink, _: *EventLoop, _: PaneHandle, _: Stop, _: bool) !void {}

    pub fn onChildExit(self: *Sink, loop: *EventLoop, handle: PaneHandle, _: pty.ExitStatus) !void {
        if (self.service.removePaneRuntime(handle)) |pane| pane.deinit();
        try loop.removePane(handle);
    }
};

const FrameSink = struct {
    service: *Service,

    pub fn onFrame(self: *FrameSink, connection: *peer.Connection, frame: protocol.Frame) !void {
        const entry: *Peer = @fieldParentPtr("connection", connection);
        return self.service.onPeerFrame(entry, frame);
    }
};

const testing = std.testing;

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
extern "c" fn cfmakeraw(settings: *c.termios) void;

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
        return error.WriteFailed;
    }
}

fn readFrames(service: *Service, fd: c.fd_t, allocator: std.mem.Allocator, out: *std.ArrayList(protocol.Frame)) !void {
    var scratch: [4096]u8 = undefined;
    var decoder = protocol.Decoder.init(limits.control_json_max);
    defer decoder.deinit(allocator);
    const deadline = peer.monotonicMs() + 2_000;
    while (peer.monotonicMs() < deadline) {
        const count = c.read(fd, &scratch, scratch.len);
        if (count > 0) {
            var rest: []const u8 = scratch[0..@intCast(count)];
            while (try decoder.next(allocator, &rest)) |frame| try out.append(allocator, frame);
            if (out.items.len != 0) return;
            continue;
        }
        if (count < 0 and c.errno(count) != .AGAIN) return error.ReadFailed;
        try service.step(&wait);
    }
    return error.Timeout;
}

const wait: c.timespec = .{ .sec = 0, .nsec = 50 * std.time.ns_per_ms };

fn freeFrames(allocator: std.mem.Allocator, frames: *std.ArrayList(protocol.Frame)) void {
    for (frames.items) |frame| frame.deinit(allocator);
    frames.deinit(allocator);
}

test "service accepts a peer, completes the handshake and rejects a request" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-service.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try Service.init(testing.allocator, listener, .{ .daemon_id = @splat(9) });
    defer service.deinit();

    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try std.fmt.bufPrintSentinel(&socket_buffer, "{s}/Library/Application Support/daVinci/run/davincid.sock", .{home_path}, 0);
    const client = try connectPath(socket_path);
    var client_open = true;
    defer if (client_open) {
        _ = c.close(client);
    };

    try service.step(&wait);
    try testing.expectEqual(@as(usize, 1), service.peerCount());

    const hello = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = "cli",
        .engine_build_id = handshake.default_engine_build_id,
    }, .{});
    defer testing.allocator.free(hello);
    var buffer: [2048]u8 = undefined;
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .hello, .payload = hello }));

    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
        try testing.expectEqual(protocol.MessageType.welcome, frames.items[0].header.message_type);
    }

    try writeAll(client, try protocol.encode(&buffer, .{
        .message_type = .request,
        .payload = "{\"request_id\":0,\"method\":\"server.status\",\"params\":{}}",
    }));
    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
        const response = frames.items[0];
        try testing.expectEqual(protocol.MessageType.response, response.header.message_type);
        const parsed = try protocol.control.parseObject(testing.allocator, response.payload);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqualStrings("09090909090909090909090909090909", result.get("daemon_id").?.string);
        try testing.expectEqualStrings("0", result.get("revision").?.number_string);
    }

    _ = c.close(client);
    client_open = false;
    try service.step(&wait);
    try testing.expectEqual(@as(usize, 0), service.peerCount());
}

test "server.stop requires the right daemon and revision before accepting a clean stop" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-service.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try Service.init(testing.allocator, listener, .{ .daemon_id = @splat(7) });
    defer service.deinit();

    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try std.fmt.bufPrintSentinel(&socket_buffer, "{s}/Library/Application Support/daVinci/run/davincid.sock", .{home_path}, 0);
    const client = try connectPath(socket_path);
    defer _ = c.close(client);

    try service.step(&wait);
    const hello = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = "cli",
        .engine_build_id = handshake.default_engine_build_id,
    }, .{});
    defer testing.allocator.free(hello);
    var buffer: [4096]u8 = undefined;
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .hello, .payload = hello }));
    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
    }

    const wrong_id = "{\"request_id\":1,\"method\":\"server.stop\",\"params\":{\"daemon_id\":\"01010101010101010101010101010101\",\"expected_revision\":0}}";
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = wrong_id }));
    try expectResponseCode(&service, client, "not_found");
    try testing.expect(service.stopReason() == null);

    const stale = "{\"request_id\":2,\"method\":\"server.stop\",\"params\":{\"daemon_id\":\"07070707070707070707070707070707\",\"expected_revision\":9}}";
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = stale }));
    try expectResponseCode(&service, client, "revision_conflict");
    try testing.expect(service.stopReason() == null);

    const stop = "{\"request_id\":3,\"method\":\"server.stop\",\"params\":{\"daemon_id\":\"07070707070707070707070707070707\",\"expected_revision\":0}}";
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = stop }));
    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
        const parsed = try protocol.control.parseObject(testing.allocator, frames.items[0].payload);
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("result") != null);
    }
    try testing.expect(service.stopReason() != null);
    try testing.expectEqual(StopReason.request, service.stopReason().?);
}

fn expectResponseCode(service: *Service, client: c.fd_t, code: []const u8) !void {
    var frames: std.ArrayList(protocol.Frame) = .empty;
    defer freeFrames(testing.allocator, &frames);
    try service.step(&wait);
    try readFrames(service, client, testing.allocator, &frames);
    try testing.expectEqual(@as(usize, 1), frames.items.len);
    const parsed = try protocol.control.parseObject(testing.allocator, frames.items[0].payload);
    defer parsed.deinit();
    try testing.expectEqualStrings(code, parsed.value.object.get("error").?.object.get("code").?.string);
}

test "service routes PTY output through the pane authority and replies" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-pane-service.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try Service.init(testing.allocator, listener, .{});
    defer service.deinit();

    const size: pty.Size = .{ .cols = 80, .rows = 24 };
    var opened = try pty.Pty.openWithSlave(size, null);
    defer _ = c.close(opened.slave);
    var settings: c.termios = undefined;
    try testing.expectEqual(@as(c_int, 0), c.tcgetattr(opened.slave, &settings));
    cfmakeraw(&settings);
    try testing.expectEqual(@as(c_int, 0), c.tcsetattr(opened.slave, .NOW, &settings));
    const slave_flags = c.fcntl(opened.slave, c.F.GETFL);
    try testing.expect(slave_flags != -1);
    try testing.expectEqual(@as(c_int, 0), c.fcntl(
        opened.slave,
        c.F.SETFL,
        slave_flags | @as(c_int, @bitCast(c.O{ .NONBLOCK = true })),
    ));

    const handle = service.loop.addPane(opened.pty) catch |err| {
        opened.pty.close();
        return err;
    };
    const runtime = try panes.Pane.init(testing.allocator, &service.loop, handle, model.Id.fromInt(1), size);
    try service.adoptPaneRuntime(runtime);
    try testing.expectEqual(@as(usize, 1), service.paneCount());

    try testing.expectEqual(@as(isize, 4), c.write(opened.slave, "\x1b[6n", 4));
    var reply: [16]u8 = undefined;
    var reply_len: usize = 0;
    const deadline = peer.monotonicMs() + 2_000;
    while (reply_len < 6 and peer.monotonicMs() < deadline) {
        try service.step(&wait);
        const count = c.read(opened.slave, reply[reply_len..].ptr, reply.len - reply_len);
        if (count > 0) {
            reply_len += @intCast(count);
            continue;
        }
        if (count < 0 and c.errno(count) != .AGAIN) return error.ReadFailed;
    }
    try testing.expectEqualStrings("\x1b[1;1R", reply[0..reply_len]);
}
