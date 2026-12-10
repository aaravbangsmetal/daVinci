//! Endurance soak for the daemon's pane pipeline.
//!
//! Runs real PTYs through the event loop and the per-pane terminal pipeline:
//! 100 panes by default, a subset flooding output, periodic attach/detach of a
//! mirror, repeated display-size changes and a simulated process suspension.
//! It samples physical footprint and open descriptors, then requires steady
//! footprint growth to stay bounded and every descriptor to return to the
//! baseline after the panes close.
//!
//! This is a measurement harness, not part of the daemon. It never prints
//! terminal contents, input, environment values or tokens.
//!
//! Run through `tests/endurance/run`, which builds it with the pinned engine.

const std = @import("std");
const c = std.c;
const pty = @import("pty");
const terminal = @import("terminal");
const daemon = @import("daemon");

const EventLoop = daemon.event_loop.EventLoop;
const PaneHandle = daemon.event_loop.PaneHandle;
const Pane = daemon.panes.Pane;

const allocator = std.heap.c_allocator;

const default_panes = 100;
const default_floods = 8;
const default_seconds = 60;
const default_sample_ms = 5_000;
const default_resize_ms = 10_000;
const default_attach_ms = 15_000;
const default_sleep_seconds = 2;
const default_growth_bytes = 32 * 1024 * 1024;
const max_snapshot_bytes = 16 * 1024 * 1024;
const close_timeout_ms = 10_000;
const table_scan_limit = 8_192;

const initial_size = pty.Size{ .cols = 120, .rows = 40 };
const resize_sizes = [_]pty.Size{
    .{ .cols = 100, .rows = 30 },
    .{ .cols = 160, .rows = 50 },
    .{ .cols = 120, .rows = 40 },
};

const flood_argv = [_][:0]const u8{"/usr/bin/yes"};
const idle_argv = [_][:0]const u8{"/bin/cat"};
const child_env = [_][:0]const u8{ "LANG=C", "TERM=xterm-256color" };

const Config = struct {
    panes: usize = default_panes,
    floods: usize = default_floods,
    duration_s: u64 = default_seconds,
    sample_ms: u64 = default_sample_ms,
    resize_ms: u64 = default_resize_ms,
    attach_ms: u64 = default_attach_ms,
    sleep_at_s: ?u64 = null,
    sleep_s: u64 = default_sleep_seconds,
    growth_limit_bytes: u64 = default_growth_bytes,
    self_test: bool = false,
    no_fail: bool = false,
    verbose: bool = false,
};

const Metrics = struct {
    footprint_bytes: u64 = 0,
    descriptors: usize = 0,
};

const Sample = struct {
    at_ms: u64,
    metrics: Metrics,
    bytes: u64,
    attachments: usize,
    resizes: usize,
};

const Slot = struct {
    handle: ?PaneHandle = null,
    pane: ?*Pane = null,
    flood: bool = false,
    exited: bool = false,
};

const View = struct {
    pane: ?*Pane = null,
    subscription: u64 = 0,
    mirror: ?*terminal.Mirror = null,
    failed: bool = false,

    fn send(context: *anyopaque, _: u64, event: daemon.panes.Event) bool {
        const self: *View = @ptrCast(@alignCast(context));
        const mirror = self.mirror orelse return false;
        switch (event) {
            .output => |bytes| mirror.write(bytes) catch {
                self.failed = true;
                return false;
            },
        }
        return true;
    }
};

const Soak = struct {
    slots: []Slot,
    view: View = .{},
    pane_errors: usize = 0,
    bytes: u64 = 0,
    turns: u64 = 0,
    exits: usize = 0,
    attachments: usize = 0,
    resizes: usize = 0,
    sleeps: usize = 0,

    fn slotFor(self: *Soak, handle: PaneHandle) ?*Slot {
        for (self.slots) |*slot| {
            if (slot.handle) |owned| if (owned == handle) return slot;
        }
        return null;
    }

    pub fn onControl(_: *Soak, _: *EventLoop, _: daemon.event_loop.ControlHandle, _: daemon.event_loop.ControlReady) !void {}

    pub fn onOutput(self: *Soak, _: *EventLoop, handle: PaneHandle, bytes: []const u8) !void {
        const slot = self.slotFor(handle) orelse return;
        const pane = slot.pane orelse return;
        self.bytes += bytes.len;
        self.turns += 1;
        pane.processOutput(bytes) catch {
            self.pane_errors += 1;
        };
    }

    pub fn onStop(_: *Soak, _: *EventLoop, _: PaneHandle, _: daemon.event_loop.Stop, _: bool) !void {}

    pub fn onChildExit(self: *Soak, _: *EventLoop, handle: PaneHandle, _: pty.ExitStatus) !void {
        const slot = self.slotFor(handle) orelse return;
        slot.exited = true;
        self.exits += 1;
    }
};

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

fn sampleFootprint() !u64 {
    var info: RusageInfoV6 = std.mem.zeroes(RusageInfoV6);
    if (proc_pid_rusage(c.getpid(), rusage_info_v6, @ptrCast(&info)) != 0)
        return error.Footprint;
    return info.ri_phys_footprint;
}

fn descriptorCount() usize {
    var limit: c.rlimit = undefined;
    var max: usize = table_scan_limit;
    if (c.getrlimit(.NOFILE, &limit) == 0) {
        const current: usize = @intCast(@min(limit.cur, table_scan_limit));
        if (current > max) max = current;
    }
    var count: usize = 0;
    var fd: c_int = 0;
    while (fd < @as(c_int, @intCast(max))) : (fd += 1) {
        if (c.fcntl(fd, c.F.GETFD, @as(c_int, 0)) != -1) count += 1;
    }
    return count;
}

fn sampleMetrics() !Metrics {
    return .{
        .footprint_bytes = try sampleFootprint(),
        .descriptors = descriptorCount(),
    };
}

fn nowMs() u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * std.time.ms_per_s +
        @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn ignoreSigpipe() void {
    const action: c.Sigaction = .{
        .handler = .{ .handler = c.SIG.IGN },
        .mask = 0,
        .flags = 0,
    };
    _ = c.sigaction(c.SIG.PIPE, &action, null);
}

fn usage() void {
    std.debug.print(
        \\usage: endurance [options]
        \\  --panes <n>          terminal panes to create (default 100)
        \\  --floods <n>         panes running /usr/bin/yes (default 8)
        \\  --duration <secs>    soak length in seconds (default 60)
        \\  --hours <n>          set the soak length in whole hours
        \\  --sample <secs>      metric sampling interval (default 5)
        \\  --resize <secs>      display-size change interval (default 10)
        \\  --attach <secs>      attach/detach interval (default 15)
        \\  --sleep-at <secs>    suspend the process once at this offset
        \\  --sleep <secs>       suspension length (default 2)
        \\  --growth-limit <mb>  allowed steady-state footprint growth (default 32)
        \\  --no-fail            report failures but exit zero
        \\  --verbose            print every sample
        \\  --self-test          run deterministic checks and a two-pane soak
        \\  -h, --help           show this help
        \\
    , .{});
}

fn parseU64(text: []const u8) !u64 {
    return std.fmt.parseInt(u64, text, 10);
}

fn parseArgs(args: []const [*:0]const u8) !Config {
    var config: Config = .{};
    var index: usize = 1;
    while (index < args.len) : (index += 1) {
        const arg = std.mem.span(args[index]);
        if (std.mem.eql(u8, arg, "--self-test")) {
            config.self_test = true;
        } else if (std.mem.eql(u8, arg, "--no-fail")) {
            config.no_fail = true;
        } else if (std.mem.eql(u8, arg, "--verbose")) {
            config.verbose = true;
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            return error.Help;
        } else if (std.mem.startsWith(u8, arg, "--")) {
            if (index + 1 >= args.len) return error.MissingValue;
            const value = std.mem.span(args[index + 1]);
            index += 1;
            if (std.mem.eql(u8, arg, "--panes")) {
                config.panes = @intCast(try parseU64(value));
            } else if (std.mem.eql(u8, arg, "--floods")) {
                config.floods = @intCast(try parseU64(value));
            } else if (std.mem.eql(u8, arg, "--duration")) {
                config.duration_s = try parseU64(value);
            } else if (std.mem.eql(u8, arg, "--hours")) {
                config.duration_s = try parseU64(value) * 3600;
            } else if (std.mem.eql(u8, arg, "--sample")) {
                config.sample_ms = try parseU64(value) * std.time.ms_per_s;
            } else if (std.mem.eql(u8, arg, "--resize")) {
                config.resize_ms = try parseU64(value) * std.time.ms_per_s;
            } else if (std.mem.eql(u8, arg, "--attach")) {
                config.attach_ms = try parseU64(value) * std.time.ms_per_s;
            } else if (std.mem.eql(u8, arg, "--sleep-at")) {
                config.sleep_at_s = try parseU64(value);
            } else if (std.mem.eql(u8, arg, "--sleep")) {
                config.sleep_s = try parseU64(value);
            } else if (std.mem.eql(u8, arg, "--growth-limit")) {
                config.growth_limit_bytes = try parseU64(value) * 1024 * 1024;
            } else {
                return error.UnknownOption;
            }
        } else {
            return error.UnknownOption;
        }
    }

    if (config.panes == 0 or config.panes > daemon.protocol.limits.panes_max)
        return error.InvalidPanes;
    if (config.floods > config.panes) return error.InvalidFloods;
    if (config.duration_s == 0) return error.InvalidDuration;
    if (config.sample_ms == 0) return error.InvalidSample;
    if (config.attach_ms != 0 and config.attach_ms < std.time.ms_per_s)
        return error.InvalidAttach;
    if (config.resize_ms != 0 and config.resize_ms < std.time.ms_per_s)
        return error.InvalidResize;
    if (config.sleep_at_s) |at| if (at >= config.duration_s) return error.InvalidSleep;
    return config;
}

fn growthOf(samples: []const Sample, from_ms: u64) u64 {
    var first: ?u64 = null;
    var last: u64 = 0;
    for (samples) |sample| {
        if (sample.at_ms < from_ms) continue;
        if (first == null) first = sample.metrics.footprint_bytes;
        last = sample.metrics.footprint_bytes;
    }
    const start = first orelse return 0;
    return last -| start;
}

fn footprintRange(samples: []const Sample, from_ms: u64) struct { min: u64, max: u64 } {
    var min: u64 = std.math.maxInt(u64);
    var max: u64 = 0;
    for (samples) |sample| {
        if (sample.at_ms < from_ms) continue;
        min = @min(min, sample.metrics.footprint_bytes);
        max = @max(max, sample.metrics.footprint_bytes);
    }
    if (min == std.math.maxInt(u64)) return .{ .min = 0, .max = 0 };
    return .{ .min = min, .max = max };
}

fn spawnPane(loop: *EventLoop, index: usize, flood: bool) !Slot {
    const options: pty.SpawnOptions = .{
        .path = if (flood) "/usr/bin/yes" else "/bin/cat",
        .argv = if (flood) &flood_argv else &idle_argv,
        .env = &child_env,
        .size = initial_size,
    };
    var diagnostic: pty.Diagnostic = undefined;
    const child = pty.spawn(allocator, options, &diagnostic) catch |err| {
        std.debug.print("endurance: spawn pane {d} failed at {s} ({s})\n", .{
            index, @tagName(diagnostic.step), @errorName(err),
        });
        return err;
    };
    var owned = child;
    var handed_off = false;
    errdefer if (!handed_off) owned.abort();
    const handle = try loop.addChild(owned);
    handed_off = true;
    const pane = try Pane.init(allocator, loop, handle, daemon.model.Id.fromInt(@intCast(index + 1)), initial_size, null);
    return .{ .handle = handle, .pane = pane, .flood = flood };
}

fn detachView(soak: *Soak) void {
    const pane = soak.view.pane orelse {
        soak.view = .{};
        return;
    };
    if (soak.view.subscription != 0) pane.unsubscribe(soak.view.subscription);
    if (soak.view.mirror) |mirror| mirror.deinit();
    soak.view = .{};
}

fn attachView(soak: *Soak, slot: *Slot) !void {
    detachView(soak);
    const pane = slot.pane orelse return;
    var encoded = try pane.authority.encodeSnapshot(allocator, max_snapshot_bytes);
    defer encoded.deinit();
    const bytes = try encoded.flatten(allocator);
    defer allocator.free(bytes);
    const mirror = try terminal.Mirror.restore(allocator, bytes, .{
        .grid = pane.size.grid,
        .limits = daemon.panes.terminal_limits,
        .max_encoded_bytes = bytes.len,
        .max_working_bytes = 64 * 1024 * 1024,
    });
    errdefer mirror.deinit();
    while (true) switch (try mirror.restoreNext()) {
        .finished => break,
        else => {},
    };
    soak.view = .{ .pane = pane, .mirror = mirror };
    soak.view.subscription = pane.subscribe(&soak.view, View.send) catch |err| {
        soak.view = .{};
        return err;
    };
    soak.attachments += 1;
}

fn resizePanes(loop: *EventLoop, soak: *Soak, size: pty.Size) !void {
    for (soak.slots) |*slot| {
        const handle = slot.handle orelse continue;
        const pane = slot.pane orelse continue;
        if (slot.exited) continue;
        loop.resize(handle, size, null) catch continue;
        const next = terminal.Size{
            .grid = .{ .columns = size.cols, .rows = size.rows },
        };
        pane.authority.resize(next) catch continue;
        pane.size = next;
    }
    soak.resizes += 1;
}

fn suspendSelf(seconds: u64) !void {
    const script = try std.fmt.allocPrintSentinel(allocator, "sleep {d}; kill -CONT {d}", .{ seconds, c.getpid() }, 0);
    defer allocator.free(script);

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.SuspendHelper;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    var attributes: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attributes) != 0) return error.SuspendHelper;
    defer _ = c.posix_spawnattr_destroy(&attributes);

    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", script.ptr, null };
    var pid: c.pid_t = undefined;
    if (c.posix_spawn(&pid, "/bin/sh", &actions, &attributes, &argv, @ptrCast(c.environ)) != 0)
        return error.SuspendHelper;

    _ = c.kill(c.getpid(), .STOP);
    var status: c_int = 0;
    while (c.waitpid(pid, &status, 0) < 0 and c.errno(@as(c_int, -1)) == .INTR) {}
}

fn closePanes(loop: *EventLoop, soak: *Soak) void {
    detachView(soak);
    for (soak.slots) |*slot| {
        if (slot.exited) continue;
        const handle = slot.handle orelse continue;
        if (loop.childPid(handle)) |pid| _ = c.kill(pid, .TERM);
    }

    const deadline = nowMs() + close_timeout_ms;
    while (nowMs() < deadline) {
        if (soak.exits >= soak.slots.len) break;
        var timeout: c.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
        loop.runOnce(&timeout, soak) catch break;
    }
    for (soak.slots) |*slot| {
        if (slot.exited) continue;
        const handle = slot.handle orelse continue;
        if (loop.childPid(handle)) |pid| _ = c.kill(pid, .KILL);
    }
    while (nowMs() < deadline + 2_000) {
        if (soak.exits >= soak.slots.len) break;
        var timeout: c.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
        loop.runOnce(&timeout, soak) catch break;
    }

    for (soak.slots) |*slot| {
        const handle = slot.handle orelse continue;
        const pane = slot.pane orelse continue;
        loop.removePane(handle) catch {};
        pane.deinit();
        slot.pane = null;
        slot.handle = null;
    }
}

fn runSoak(config: Config) !u8 {
    if (pty.raiseFdLimit()) |_| {} else |_| {}
    ignoreSigpipe();

    const baseline = try sampleMetrics();

    var loop = try EventLoop.init(allocator);
    var loop_owned = true;
    defer if (loop_owned) loop.deinit();

    const slots = try allocator.alloc(Slot, config.panes);
    defer allocator.free(slots);
    for (slots) |*slot| slot.* = .{};

    const soak = try allocator.create(Soak);
    defer allocator.destroy(soak);
    soak.* = .{ .slots = slots };

    var created: usize = 0;
    errdefer {
        for (slots[0..created]) |*slot| {
            if (slot.pane) |pane| pane.deinit();
            const handle = slot.handle orelse continue;
            if (loop.childPid(handle)) |pid| _ = c.kill(pid, .KILL);
        }
    }
    for (slots, 0..) |*slot, index| {
        slot.* = try spawnPane(&loop, index, index < config.floods);
        created += 1;
    }

    var samples: std.ArrayList(Sample) = .empty;
    defer samples.deinit(allocator);
    try samples.append(allocator, .{
        .at_ms = 0,
        .metrics = try sampleMetrics(),
        .bytes = 0,
        .attachments = 0,
        .resizes = 0,
    });

    const started = nowMs();
    const deadline = started + config.duration_s * std.time.ms_per_s;
    const sleep_at = config.sleep_at_s orelse (if (config.duration_s >= 12) config.duration_s / 3 else null);
    var slept = false;
    var next_sample = started + config.sample_ms;
    var next_resize = if (config.resize_ms == 0) std.math.maxInt(u64) else started + config.resize_ms;
    var next_attach = if (config.attach_ms == 0) std.math.maxInt(u64) else started + config.attach_ms;
    var resize_index: usize = 0;

    while (nowMs() < deadline) {
        var timeout: c.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
        loop.runOnce(&timeout, soak) catch |err| {
            std.debug.print("endurance: event loop failed: {s}\n", .{@errorName(err)});
            return 1;
        };
        const now = nowMs();

        if (!slept) {
            if (sleep_at) |at| {
                if (now >= started + at * std.time.ms_per_s) {
                    slept = true;
                    soak.sleeps += 1;
                    suspendSelf(config.sleep_s) catch {
                        std.debug.print("endurance: could not simulate sleep\n", .{});
                        return 1;
                    };
                }
            }
        }

        if (now >= next_resize) {
            const size = resize_sizes[resize_index % resize_sizes.len];
            resize_index += 1;
            try resizePanes(&loop, soak, size);
            next_resize = now + config.resize_ms;
        }

        if (now >= next_attach) {
            attachView(soak, &slots[soak.attachments % slots.len]) catch |err| {
                std.debug.print("endurance: attach failed: {s}\n", .{@errorName(err)});
                return 1;
            };
            next_attach = now + config.attach_ms;
        }

        if (now >= next_sample) {
            const sample = Sample{
                .at_ms = now - started,
                .metrics = try sampleMetrics(),
                .bytes = soak.bytes,
                .attachments = soak.attachments,
                .resizes = soak.resizes,
            };
            try samples.append(allocator, sample);
            if (config.verbose) std.debug.print("endurance: sample {d} ms: footprint {d}, descriptors {d}\n", .{
                sample.at_ms, sample.metrics.footprint_bytes, sample.metrics.descriptors,
            });
            next_sample = now + config.sample_ms;
        }
    }

    const exits_during_soak = soak.exits;
    closePanes(&loop, soak);
    const after_close = try sampleMetrics();
    loop.deinit();
    loop_owned = false;
    const final = try sampleMetrics();

    const warm_ms = @min(config.duration_s * std.time.ms_per_s / 4, 30 * std.time.ms_per_s);
    const growth = growthOf(samples.items, warm_ms);
    const range = footprintRange(samples.items, warm_ms);
    const descriptors_ok = final.descriptors == baseline.descriptors;
    const growth_ok = growth <= config.growth_limit_bytes;
    const errors_ok = soak.pane_errors == 0 and exits_during_soak == 0;
    const offers_ok = (config.attach_ms == 0 or soak.attachments > 0) and
        (config.resize_ms == 0 or soak.resizes > 0) and
        (sleep_at == null or soak.sleeps > 0);
    const stable_ok = samples.items.len >= 2;
    const pass = descriptors_ok and growth_ok and errors_ok and offers_ok and stable_ok;

    std.debug.print(
        \\endurance: {d} panes, {d} floods, {d}s, {d} samples
        \\endurance: baseline descriptors {d}, final {d}
        \\endurance: steady footprint min {d} max {d} growth {d} bytes (limit {d})
        \\endurance: {d} attachments, {d} resizes, {d} sleeps, {d} turns, {d} bytes, {d} early exits
        \\endurance: after close descriptors {d}, footprint {d}
        \\
    , .{
        config.panes,            config.floods,               config.duration_s, samples.items.len,
        baseline.descriptors,    final.descriptors,           range.min,         range.max,
        growth,                  config.growth_limit_bytes,   soak.attachments,  soak.resizes,
        soak.sleeps,             soak.turns,                  soak.bytes,        exits_during_soak,
        after_close.descriptors, after_close.footprint_bytes,
    });

    if (!pass) {
        std.debug.print("endurance: FAIL (descriptors {s}, growth {s}, pane errors {d}, early exits {d}, offers {s}, samples {d})\n", .{
            if (descriptors_ok) "ok" else "leaked",
            if (growth_ok) "flat" else "grew",
            soak.pane_errors,
            exits_during_soak,
            if (offers_ok) "covered" else "missing",
            samples.items.len,
        });
        if (!config.no_fail) return 1;
    } else {
        std.debug.print("endurance: PASS\n", .{});
    }
    return 0;
}

fn runSelfTest() u8 {
    var failures: usize = 0;
    const check = struct {
        fn expect(condition: bool, name: []const u8, count: *usize) void {
            if (!condition) {
                std.debug.print("self-test failed: {s}\n", .{name});
                count.* += 1;
            }
        }
    }.expect;

    if (parseArgs(&.{ "endurance", "--panes", "4", "--floods", "2", "--duration", "3", "--sleep-at", "1", "--sleep", "1" })) |_| {} else |_| {
        failures += 1;
        std.debug.print("self-test failed: parse a valid set\n", .{});
    }
    const rejected = [_][]const [*:0]const u8{
        &.{ "endurance", "--panes", "0" },
        &.{ "endurance", "--floods", "5", "--panes", "4" },
        &.{ "endurance", "--duration", "0" },
        &.{ "endurance", "--sleep-at", "9", "--duration", "2" },
        &.{ "endurance", "--unknown" },
        &.{ "endurance", "--panes" },
    };
    for (rejected) |args| {
        if (parseArgs(args)) |_| {
            failures += 1;
            std.debug.print("self-test failed: accepted invalid arguments\n", .{});
        } else |_| {}
    }

    const samples = [_]Sample{
        .{ .at_ms = 0, .metrics = .{ .footprint_bytes = 100, .descriptors = 3 }, .bytes = 0, .attachments = 0, .resizes = 0 },
        .{ .at_ms = 10, .metrics = .{ .footprint_bytes = 200, .descriptors = 3 }, .bytes = 0, .attachments = 0, .resizes = 0 },
        .{ .at_ms = 20, .metrics = .{ .footprint_bytes = 250, .descriptors = 3 }, .bytes = 0, .attachments = 0, .resizes = 0 },
    };
    check(growthOf(&samples, 0) == 150, "growth spans the window", &failures);
    check(growthOf(&samples, 5) == 50, "growth ignores the warmup", &failures);
    const range = footprintRange(&samples, 5);
    check(range.min == 200 and range.max == 250, "range ignores the warmup", &failures);
    check(growthOf(&samples, 1_000) == 0, "empty window has no growth", &failures);

    const before = descriptorCount();
    var fds: [2]c_int = undefined;
    if (c.pipe(&fds) == 0) {
        const during = descriptorCount();
        _ = c.close(fds[0]);
        _ = c.close(fds[1]);
        const after = descriptorCount();
        check(during == before + 2, "descriptor count sees a pipe", &failures);
        check(after == before, "descriptor count returns to baseline", &failures);
    } else {
        failures += 1;
        std.debug.print("self-test failed: pipe\n", .{});
    }

    const metrics = sampleMetrics() catch {
        failures += 1;
        std.debug.print("self-test failed: footprint sample\n", .{});
        return 1;
    };
    check(metrics.footprint_bytes > 0, "self sample has a footprint", &failures);
    check(metrics.descriptors >= 3, "self sample has standard descriptors", &failures);

    const tiny = Config{
        .panes = 2,
        .floods = 1,
        .duration_s = 2,
        .sample_ms = 500,
        .resize_ms = 1_000,
        .attach_ms = 1_000,
        .sleep_at_s = 1,
        .sleep_s = 1,
        .growth_limit_bytes = 64 * 1024 * 1024,
        .no_fail = true,
    };
    const code = runSoak(tiny) catch 1;
    check(code == 0, "two-pane soak passes", &failures);

    if (failures == 0) {
        std.debug.print("self-test: all checks passed\n", .{});
        return 0;
    }
    std.debug.print("self-test: {d} check(s) failed\n", .{failures});
    return 1;
}

pub fn main(init: std.process.Init.Minimal) u8 {
    const args = init.args.vector;
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), pty.launcher_argument))
        pty.runLauncher(args);

    const config = parseArgs(args) catch |err| switch (err) {
        error.Help => {
            usage();
            return 0;
        },
        else => {
            std.debug.print("endurance: {s}\n", .{@errorName(err)});
            usage();
            return 2;
        },
    };
    if (config.self_test) return runSelfTest();
    return runSoak(config) catch |err| {
        std.debug.print("endurance: failed: {s}\n", .{@errorName(err)});
        return 1;
    };
}

test "growth arithmetic" {
    const samples = [_]Sample{
        .{ .at_ms = 0, .metrics = .{ .footprint_bytes = 10, .descriptors = 1 }, .bytes = 0, .attachments = 0, .resizes = 0 },
        .{ .at_ms = 5, .metrics = .{ .footprint_bytes = 20, .descriptors = 1 }, .bytes = 0, .attachments = 0, .resizes = 0 },
        .{ .at_ms = 10, .metrics = .{ .footprint_bytes = 25, .descriptors = 1 }, .bytes = 0, .attachments = 0, .resizes = 0 },
    };
    try std.testing.expectEqual(@as(u64, 15), growthOf(&samples, 0));
    try std.testing.expectEqual(@as(u64, 5), growthOf(&samples, 6));
    try std.testing.expectEqual(@as(u64, 0), growthOf(&samples, 100));
}
