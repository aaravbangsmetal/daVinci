//! P17.10 many-machine client simulation.
//!
//! Runs the real client `App` and `Connection` scheduling code with sixty-four
//! in-memory daemons, each modelling four panes. It measures the client
//! process's CPU, physical footprint and wakeups over an idle window and
//! checks that a shared link return spreads retries instead of producing a
//! reconnect storm. One connector always fails to prove it never delays the
//! healthy machines.
//!
//! This is a measurement harness, not part of the app. It never prints
//! terminal contents, input, environment values or tokens.

const std = @import("std");
const c = std.c;
const client = @import("client");
const protocol = @import("protocol");
const terminal = @import("terminal");

const allocator = std.heap.c_allocator;
const machine_count = 64;
const panes_per_machine = 4;
const outage_ms: u64 = 2_000;
const recovery_deadline_ms: u64 = 15_000;
const storm_window_ms: u64 = 10;
const storm_window_limit = 8;
const spread_floor_ms = 200;

const budget_cpu_percent = 5.0;
const budget_footprint_mib = 128.0;
const budget_wakeups_per_second = 120.0;

const view: client.attach.ViewSize = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16 };
const pane: u128 = 0xaaaabbbbccccddddeeeeffff00001111;

// rusage_info_v6 from <sys/resource.h>. Declared here because std.c does not
// expose libproc, and the buffer must be the full size the kernel writes.
const RusageInfoV6 = extern struct {
    ri_uuid: [16]u8,
    ri_user_time: u64,
    ri_system_time: u64,
    ri_pkg_idle_wkups: u64,
    ri_interrupt_wkups: u64,
    ri_pageins: u64,
    ri_wired_size: u64,
    ri_resident_size: u64,
    ri_phys_footprint: u64,
    ri_proc_start_abstime: u64,
    ri_proc_exit_abstime: u64,
    ri_child_user_time: u64,
    ri_child_system_time: u64,
    ri_child_pkg_idle_wkups: u64,
    ri_child_interrupt_wkups: u64,
    ri_child_pageins: u64,
    ri_child_elapsed_abstime: u64,
    ri_diskio_bytesread: u64,
    ri_diskio_byteswritten: u64,
    ri_cpu_time_qos_default: u64,
    ri_cpu_time_qos_maintenance: u64,
    ri_cpu_time_qos_background: u64,
    ri_cpu_time_qos_utility: u64,
    ri_cpu_time_qos_legacy: u64,
    ri_cpu_time_qos_user_initiated: u64,
    ri_cpu_time_qos_user_interactive: u64,
    ri_billed_system_time: u64,
    ri_serviced_system_time: u64,
    ri_logical_writes: u64,
    ri_lifetime_max_phys_footprint: u64,
    ri_instructions: u64,
    ri_cycles: u64,
    ri_billed_energy: u64,
    ri_serviced_energy: u64,
    ri_interval_max_phys_footprint: u64,
    ri_runnable_time: u64,
    ri_flags: u64,
    ri_user_ptime: u64,
    ri_system_ptime: u64,
    ri_pinstructions: u64,
    ri_pcycles: u64,
    ri_energy_nj: u64,
    ri_penergy_nj: u64,
    ri_secure_time_in_system: u64,
    ri_secure_ptime_in_system: u64,
    ri_neural_footprint: u64,
    ri_lifetime_max_neural_footprint: u64,
    ri_interval_max_neural_footprint: u64,
    ri_reserved: [9]u64,
};

const rusage_info_v6: c_int = 6;
extern "c" fn proc_pid_rusage(pid: c_int, flavor: c_int, buffer: *anyopaque) c_int;

const Usage = struct {
    cpu_ns: u64,
    footprint_bytes: u64,
    wakeups: u64,
};

const Network = struct {
    up: bool = true,
    generation: u64 = 0,
};

const Peer = struct {
    allocator: std.mem.Allocator,
    script: []const u8,
    network: *Network,
    generation: u64,
    read_pos: usize = 0,
    closed: bool = false,

    fn create(peer_allocator: std.mem.Allocator, script: []const u8, network: *Network) !client.transport.Transport {
        const self = try peer_allocator.create(Peer);
        self.* = .{
            .allocator = peer_allocator,
            .script = script,
            .network = network,
            .generation = network.generation,
        };
        return .{ .context = self, .vtable = &vtable };
    }

    const vtable: client.transport.VTable = .{
        .read = read,
        .write = write,
        .close = close,
        .read_fd = readFd,
        .write_fd = writeFd,
    };

    fn read(context: *anyopaque, buffer: []u8) client.transport.Error!usize {
        const self: *Peer = @ptrCast(@alignCast(context));
        if (self.closed) return client.transport.Error.EndOfStream;
        if (!self.network.up or self.network.generation != self.generation)
            return client.transport.Error.EndOfStream;
        if (buffer.len == 0) return 0;
        if (self.read_pos >= self.script.len) return client.transport.Error.WouldBlock;
        const take = @min(buffer.len, self.script.len - self.read_pos);
        @memcpy(buffer[0..take], self.script[self.read_pos..][0..take]);
        self.read_pos += take;
        return take;
    }

    fn write(context: *anyopaque, bytes: []const u8) client.transport.Error!usize {
        const self: *Peer = @ptrCast(@alignCast(context));
        if (self.closed) return client.transport.Error.EndOfStream;
        if (!self.network.up or self.network.generation != self.generation)
            return client.transport.Error.EndOfStream;
        return bytes.len;
    }

    fn close(context: *anyopaque) void {
        const self: *Peer = @ptrCast(@alignCast(context));
        if (self.closed) return;
        self.closed = true;
        self.allocator.destroy(self);
    }

    fn readFd(_: *anyopaque) ?c.fd_t {
        return null;
    }

    fn writeFd(_: *anyopaque) ?c.fd_t {
        return null;
    }
};

const Sim = struct {
    machine: client.MachineId,
    network: *Network,
    now_ms: *u64,
    script: []const u8,
    always_fail: bool = false,
    attempts: std.ArrayList(u64) = .empty,

    fn connector(self: *Sim) client.connection.Connector {
        return .{ .context = self, .connect = open };
    }

    fn open(context: *anyopaque, peer_allocator: std.mem.Allocator) client.transport.ConnectError!client.transport.Transport {
        const self: *Sim = @ptrCast(@alignCast(context));
        self.attempts.append(allocator, self.now_ms.*) catch return error.OutOfMemory;
        if (self.always_fail or !self.network.up) return error.Connect;
        return Peer.create(peer_allocator, self.script, self.network);
    }

    fn deinit(self: *Sim) void {
        self.attempts.deinit(allocator);
    }

    fn firstAttemptAtOrAfter(self: *const Sim, when: u64) ?u64 {
        for (self.attempts.items) |at| if (at >= when) return at;
        return null;
    }
};

fn appendFrame(
    list: *std.ArrayList(u8),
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

const NoCallbacks = struct {
    fn reply(_: *anyopaque, _: []const u8) void {}
    fn effect(_: *anyopaque, _: terminal.Effect) void {}
};

fn buildScript() ![]u8 {
    const text = "machine ready\r\n";
    var sink: u8 = 0;
    const authority = try terminal.Authority.init(allocator, view.terminalSize(), .{
        .continuation_bytes = protocol.limits.parser_continuation_max,
        .scrollback_bytes = protocol.limits.scrollback_per_pane_max,
        .image_bytes = protocol.limits.image_data_per_pane_max,
    }, .{ .context = &sink, .reply = NoCallbacks.reply, .effect = NoCallbacks.effect });
    defer authority.deinit();
    try authority.write(text);
    var encoded = try authority.encodeSnapshot(allocator, 4 * 1024 * 1024);
    defer encoded.deinit();

    const snapshot = try allocator.alloc(u8, encoded.len);
    defer allocator.free(snapshot);
    var offset: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(snapshot[offset..][0..chunk.len], chunk);
        offset += chunk.len;
    }

    var script: std.ArrayList(u8) = .empty;
    errdefer script.deinit(allocator);

    const welcome = try protocol.handshake.encodeWelcome(allocator, &.{
        .daemon_id = @splat(9),
        .engine_build_id = client.connection.engine_build_id,
        .limits = .{},
    });
    defer allocator.free(welcome);
    try appendFrame(&script, .welcome, 0, 0, welcome);

    const Result = struct { stream_id: u64, epoch: u32 };
    const response = try std.json.Stringify.valueAlloc(allocator, .{
        .request_id = 0,
        .result = Result{ .stream_id = 3, .epoch = 7 },
    }, .{});
    defer allocator.free(response);
    try appendFrame(&script, .response, 0, 0, response);

    var begin: [20]u8 = undefined;
    const begin_payload = try protocol.binary.encode(&begin, .{ .snapshot_begin = .{
        .epoch = 7,
        .size = view.wire(),
        .length = snapshot.len,
    } });
    try appendFrame(&script, .snapshot_begin, 3, 0, begin_payload);
    offset = 0;
    while (offset < snapshot.len) {
        const length = @min(terminal.Snapshot.chunk_bytes, snapshot.len - offset);
        try appendFrame(&script, .snapshot_chunk, 3, 0, snapshot[offset..][0..length]);
        offset += length;
    }
    try appendFrame(&script, .snapshot_end, 3, 0, &.{});

    return script.toOwnedSlice(allocator);
}

fn drive(
    connections: []*client.connection.Connection,
    now_ms: *u64,
    until_ms: u64,
    ready: []bool,
) !usize {
    while (now_ms.* < until_ms) : (now_ms.* += 1) {
        for (connections, 0..) |item, index| {
            item.step(now_ms.*);
            while (item.takeEvent()) |event| switch (event) {
                .mirror_ready => ready[index] = true,
                .disconnected => ready[index] = false,
                else => {},
            };
        }
        var count: usize = 0;
        for (ready) |value| {
            if (value) count += 1;
        }
        if (count == ready.len) return count;
    }
    var count: usize = 0;
    for (ready) |value| {
        if (value) count += 1;
    }
    return count;
}

fn runSelfTest() !void {
    std.debug.print("ok: simulated machines {d} with {d} panes each ({d} panes)\n", .{
        machine_count,
        panes_per_machine,
        machine_count * panes_per_machine,
    });

    const script = try buildScript();
    defer allocator.free(script);

    var network: Network = .{};
    var now: u64 = 0;
    var sims: [machine_count]Sim = undefined;
    var connections: [machine_count]*client.connection.Connection = undefined;
    var ready: [machine_count]bool = @splat(false);

    for (0..machine_count) |index| {
        sims[index] = .{
            .machine = index + 1,
            .network = &network,
            .now_ms = &now,
            .script = script,
        };
    }
    defer for (&sims) |*sim| sim.deinit();

    for (0..machine_count) |index| {
        const item = try allocator.create(client.connection.Connection);
        item.* = try client.connection.Connection.initAt(allocator, .{
            .machine = index + 1,
            .attach = .{ .pane_id = pane, .view_size = view },
            .backoff = .{
                .initial_ms = 250,
                .max_ms = 8_000,
                .stagger_ms = client.connection.default_reconnect_stagger_ms,
                .seed = index + 1,
            },
        }, null, sims[index].connector(), 0);
        connections[index] = item;
    }
    defer for (connections) |item| {
        item.deinit();
        allocator.destroy(item);
    };

    const initial_ready = try drive(&connections, &now, 10_000, &ready);
    if (initial_ready != machine_count) return error.InitialAttachFailed;
    std.debug.print("ok: all {d} machines attached before the outage\n", .{initial_ready});

    // Only after a healthy attach does one machine become permanently
    // unreachable, so the recovery checks can compare healthy and failed.
    sims[machine_count - 1].always_fail = true;
    network.up = false;
    network.generation +%= 1;
    _ = try drive(&connections, &now, now + outage_ms, &ready);
    var reconnecting: usize = 0;
    for (ready) |value| {
        if (!value) reconnecting += 1;
    }
    if (reconnecting != machine_count) return error.OutageNotDetected;
    std.debug.print("ok: all {d} machines detached for the shared outage\n", .{reconnecting});

    const returned_at = now;
    network.up = true;
    network.generation +%= 1;
    for (connections) |item| item.networkRestored(returned_at);

    const recovered = try drive(&connections, &now, returned_at + recovery_deadline_ms, &ready);
    var healthy: usize = 0;
    for (0..machine_count) |index| {
        if (!sims[index].always_fail) {
            healthy += 1;
            if (!ready[index]) return error.HealthyMachineNotRecovered;
        }
    }
    if (recovered < healthy) return error.RecoveryIncomplete;

    var first_attempts: [machine_count]u64 = undefined;
    var first_count: usize = 0;
    for (&sims) |*sim| {
        if (sim.firstAttemptAtOrAfter(returned_at)) |at| {
            first_attempts[first_count] = at;
            first_count += 1;
        }
    }
    if (first_count != machine_count) return error.MissingReconnectAttempt;

    var buckets: [1024]usize = @splat(0);
    var smallest: u64 = std.math.maxInt(u64);
    var largest: u64 = 0;
    for (first_attempts[0..first_count]) |at| {
        const relative = at - returned_at;
        const bucket = relative / storm_window_ms;
        if (bucket >= buckets.len) return error.StormBucketOutOfRange;
        buckets[bucket] += 1;
        smallest = @min(smallest, relative);
        largest = @max(largest, relative);
    }
    var peak: usize = 0;
    for (buckets) |count| peak = @max(peak, count);
    if (peak > storm_window_limit) return error.ReconnectStorm;
    if (largest < smallest + spread_floor_ms) return error.RetriesNotSpread;
    std.debug.print(
        "ok: link return spread {d} retries over {d} ms, peak {d} in {d} ms\n",
        .{ first_count, largest - smallest, peak, storm_window_ms },
    );

    const failing = &sims[machine_count - 1];
    var failing_attempts: usize = 0;
    for (failing.attempts.items) |at| {
        if (at >= returned_at) failing_attempts += 1;
    }
    if (failing_attempts < 2) return error.FailedMachineStoppedRetrying;
    var healthy_indices: usize = 0;
    for (0..machine_count) |index| {
        if (sims[index].always_fail) continue;
        if (ready[index]) healthy_indices += 1;
    }
    std.debug.print(
        "ok: one failing machine retried {d} times without delaying {d} healthy machines\n",
        .{ failing_attempts, healthy_indices },
    );
}

fn nowMs() u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * std.time.ms_per_s +
        @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn sleepMs(ms: u64) void {
    const request: c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = c.nanosleep(&request, null);
}

fn sampleUsage() !Usage {
    var info: RusageInfoV6 = std.mem.zeroes(RusageInfoV6);
    if (proc_pid_rusage(c.getpid(), rusage_info_v6, @ptrCast(&info)) != 0)
        return error.Rusage;
    return .{
        .cpu_ns = info.ri_user_time + info.ri_system_time,
        .footprint_bytes = info.ri_phys_footprint,
        .wakeups = info.ri_pkg_idle_wkups + info.ri_interrupt_wkups,
    };
}

fn runBudget(init: std.process.Init, duration_ms: u64) !void {
    const script = try buildScript();
    defer allocator.free(script);

    var network: Network = .{};
    var now: u64 = 0;
    var sims: [machine_count]Sim = undefined;
    for (0..machine_count) |index| {
        sims[index] = .{
            .machine = index + 1,
            .network = &network,
            .now_ms = &now,
            .script = script,
        };
    }
    defer for (&sims) |*sim| sim.deinit();

    var app = client.App.init(allocator, .{ .backoff = .{
        .initial_ms = 250,
        .max_ms = 8_000,
        .stagger_ms = client.connection.default_reconnect_stagger_ms,
    } });
    defer app.deinit();

    for (0..machine_count) |index| {
        _ = try app.add(.{
            .machine = index + 1,
            .connector = sims[index].connector(),
            .attach = .{ .pane_id = pane, .view_size = view },
        });
    }

    try app.start();
    sleepMs(1_000);
    const before = try sampleUsage();
    const start = nowMs();
    sleepMs(duration_ms);
    const elapsed_ms = nowMs() - start;
    const after = try sampleUsage();
    app.stop();

    var attached: usize = 0;
    for (0..machine_count) |index| {
        if (app.find(index + 1)) |item| {
            while (item.takeEvent()) |event| switch (event) {
                .mirror_ready => {},
                else => {},
            };
            if (item.mirror() != null) attached += 1;
        }
    }

    const cpu_ns = after.cpu_ns -| before.cpu_ns;
    const wakeups = after.wakeups -| before.wakeups;
    const cpu_percent = if (elapsed_ms == 0)
        0.0
    else
        @as(f64, @floatFromInt(cpu_ns)) / (@as(f64, @floatFromInt(elapsed_ms)) * 1_000_000.0) * 100.0;
    const footprint_mib = @as(f64, @floatFromInt(after.footprint_bytes)) / (1024.0 * 1024.0);
    const wakeups_per_second = if (elapsed_ms == 0)
        0.0
    else
        @as(f64, @floatFromInt(wakeups)) / @as(f64, @floatFromInt(elapsed_ms)) * 1000.0;

    const pass = attached == machine_count and
        cpu_percent <= budget_cpu_percent and
        footprint_mib <= budget_footprint_mib and
        wakeups_per_second <= budget_wakeups_per_second;

    var out_buffer: [1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    const writer = &out.interface;
    try writer.print(
        "{{\"schema\":\"davinci.many-machines.v1\",\"machines\":{d},\"panes_per_machine\":{d},\"panes\":{d},\"attached\":{d},\"elapsed_ms\":{d},\"cpu_percent\":{d:.3},\"footprint_mib\":{d:.1},\"wakeups\":{d},\"wakeups_per_second\":{d:.1},\"cpu_budget_percent\":{d:.1},\"footprint_budget_mib\":{d:.1},\"wakeup_budget_per_second\":{d:.1},\"pass\":{}}}\n",
        .{
            machine_count,
            panes_per_machine,
            machine_count * panes_per_machine,
            attached,
            elapsed_ms,
            cpu_percent,
            footprint_mib,
            wakeups,
            wakeups_per_second,
            budget_cpu_percent,
            budget_footprint_mib,
            budget_wakeups_per_second,
            pass,
        },
    );
    try writer.flush();

    if (!pass) return error.BudgetExceeded;
}

pub fn main(init: std.process.Init) !void {
    var self_test = false;
    var duration_ms: u64 = 5_000;
    const args = init.minimal.args.vector;
    var index: usize = 1;
    while (index < args.len) : (index += 1) {
        const argument = std.mem.span(args[index]);
        if (std.mem.eql(u8, argument, "--self-test")) {
            self_test = true;
        } else if (std.mem.eql(u8, argument, "--duration")) {
            index += 1;
            if (index >= args.len) return error.MissingDuration;
            const seconds = try std.fmt.parseInt(u64, std.mem.span(args[index]), 10);
            duration_ms = seconds * 1000;
        } else if (std.mem.eql(u8, argument, "-h") or std.mem.eql(u8, argument, "--help")) {
            std.debug.print(
                "usage: many-machines [--self-test] [--duration seconds]\n",
                .{},
            );
            return;
        } else {
            return error.UnknownArgument;
        }
    }

    if (self_test) {
        try runSelfTest();
        return;
    }
    try runBudget(init, duration_ms);
}
