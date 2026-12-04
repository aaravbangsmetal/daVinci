//! P17.4 slow-link simulation: 80 ms RTT, 5 Mbit/s, one flooding pane.
//!
//! This is a deterministic model of the daemon's windowed accounting and a
//! shared FIFO link. It exercises the real `subscriptions.Stream` window and
//! acknowledgment code, not a stand-in. It does not run SSH, PTYs or a
//! renderer; `tests/remote/README.md` records that limit. The measured value
//! is daemon-output to client-delivery latency for a Ctrl-C-sized event on the
//! flooded pane and for an echo on a second pane.

const std = @import("std");
const protocol = @import("protocol");
const subscriptions = @import("subscriptions");

const rtt_ms: u64 = 80;
const one_way_ms: u64 = rtt_ms / 2;
const link_bytes_per_ms: usize = 625; // 5 Mbit/s
const duration_ms: u64 = 20_000;
const echo_interval_ms: u64 = 50;
const ctrl_interval_ms: u64 = 100;
const flood_event_bytes: usize = 512;
const flood_events_per_ms: usize = 8;
const echo_event_bytes: usize = 32;
const ctrl_event_bytes: usize = 48;
const flood_backlog_cap: usize = 32 * 1024;

const Event = struct {
    sequence: u64,
    bytes: []u8,
    injected_at: u64,
    interactive: bool,
    pane: Pane,
};

const Pane = enum { flooded, echo };

const Packet = struct {
    stream_id: u64,
    sequence: u64,
    bytes: []u8,
    deliver_at: u64,
    injected_at: u64,
    interactive: bool,
    pane: Pane,
};

const Ack = struct {
    at_ms: u64,
    stream_id: u64,
    sequence: u64,
    total_bytes: u64,
};

const Stream = struct {
    pane: Pane,
    id: u64,
    credit: subscriptions.Stream,
    pending: std.ArrayList(Event) = .empty,
    pending_bytes: usize = 0,
    next_sequence: u64 = 1,
    delivered_bytes: u64 = 0,
    delivered_sequence: u64 = 0,
    dropped: usize = 0,

    fn init(pane: Pane, id: u64) !Stream {
        return .{
            .pane = pane,
            .id = id,
            .credit = try subscriptions.Stream.init(id, true, subscriptions.max_window, 0),
        };
    }

    fn deinit(self: *Stream, allocator: std.mem.Allocator) void {
        for (self.pending.items) |event| allocator.free(event.bytes);
        self.pending.deinit(allocator);
        self.credit.deinit(allocator);
    }

    fn enqueue(
        self: *Stream,
        allocator: std.mem.Allocator,
        bytes: []const u8,
        now_ms: u64,
        interactive: bool,
    ) !void {
        const copy = try allocator.dupe(u8, bytes);
        errdefer allocator.free(copy);
        try self.pending.append(allocator, .{
            .sequence = self.next_sequence,
            .bytes = copy,
            .injected_at = now_ms,
            .interactive = interactive,
            .pane = self.pane,
        });
        self.next_sequence += 1;
        self.pending_bytes += bytes.len;

        if (self.pane == .flooded) {
            while (self.pending_bytes > flood_backlog_cap) {
                const index = for (self.pending.items, 0..) |event, position| {
                    if (!event.interactive) break position;
                } else break;
                const dropped = self.pending.orderedRemove(index);
                self.pending_bytes -= dropped.bytes.len;
                allocator.free(dropped.bytes);
                self.dropped += 1;
            }
        }
    }
};

const Simulation = struct {
    allocator: std.mem.Allocator,
    streams: [2]Stream,
    link: std.ArrayList(Packet) = .empty,
    acks: std.ArrayList(Ack) = .empty,
    ctrl_latency: std.ArrayList(u64) = .empty,
    echo_latency: std.ArrayList(u64) = .empty,
    now_ms: u64 = 0,

    fn init(allocator: std.mem.Allocator) !Simulation {
        return .{
            .allocator = allocator,
            .streams = .{
                try Stream.init(.flooded, 1),
                try Stream.init(.echo, 3),
            },
        };
    }

    fn deinit(self: *Simulation) void {
        for (&self.streams) |*stream| stream.deinit(self.allocator);
        for (self.link.items) |packet| self.allocator.free(packet.bytes);
        self.link.deinit(self.allocator);
        self.acks.deinit(self.allocator);
        self.ctrl_latency.deinit(self.allocator);
        self.echo_latency.deinit(self.allocator);
    }

    fn run(self: *Simulation) !void {
        var next_echo: u64 = 0;
        var next_ctrl: u64 = ctrl_interval_ms;
        while (self.now_ms < duration_ms) : (self.now_ms += 1) {
            try self.deliverDue();
            try self.applyAcks();

            var flood: [flood_event_bytes]u8 = undefined;
            @memset(&flood, 'f');
            for (0..flood_events_per_ms) |_| {
                try self.streams[0].enqueue(self.allocator, &flood, self.now_ms, false);
            }

            if (self.now_ms >= next_echo) {
                next_echo += echo_interval_ms;
                var echo: [echo_event_bytes]u8 = undefined;
                @memset(&echo, 'e');
                try self.streams[1].enqueue(self.allocator, &echo, self.now_ms, true);
            }
            if (self.now_ms >= next_ctrl) {
                next_ctrl += ctrl_interval_ms;
                var ctrl: [ctrl_event_bytes]u8 = undefined;
                @memset(&ctrl, '^');
                try self.streams[0].enqueue(self.allocator, &ctrl, self.now_ms, true);
            }

            try self.fillLink();
        }
    }

    fn fillLink(self: *Simulation) !void {
        var budget = link_bytes_per_ms;
        // Serve the second pane first so a flood cannot monopolize the tail
        // of a millisecond. Within one pane, output keeps its order.
        for ([_]usize{ 1, 0 }) |index| {
            const stream = &self.streams[index];
            while (budget != 0 and stream.pending.items.len != 0) {
                const event = &stream.pending.items[0];
                if (event.bytes.len > budget) break;
                stream.credit.recordSendAt(
                    self.allocator,
                    event.sequence,
                    event.bytes.len,
                    self.now_ms,
                ) catch |err| switch (err) {
                    error.WindowExceeded => break,
                    else => return err,
                };
                const sent = stream.pending.orderedRemove(0);
                stream.pending_bytes -= sent.bytes.len;
                budget -= sent.bytes.len;
                try self.link.append(self.allocator, .{
                    .stream_id = stream.id,
                    .sequence = sent.sequence,
                    .bytes = sent.bytes,
                    .deliver_at = self.now_ms + one_way_ms,
                    .injected_at = sent.injected_at,
                    .interactive = sent.interactive,
                    .pane = sent.pane,
                });
            }
        }
    }

    fn deliverDue(self: *Simulation) !void {
        var index: usize = 0;
        while (index < self.link.items.len) {
            if (self.link.items[index].deliver_at > self.now_ms) {
                index += 1;
                continue;
            }
            const packet = self.link.orderedRemove(index);
            defer self.allocator.free(packet.bytes);

            const stream = self.streamFor(packet.stream_id);
            stream.delivered_bytes += packet.bytes.len;
            stream.delivered_sequence = packet.sequence;
            try self.acks.append(self.allocator, .{
                .at_ms = self.now_ms + one_way_ms,
                .stream_id = packet.stream_id,
                .sequence = packet.sequence,
                .total_bytes = stream.delivered_bytes,
            });

            if (packet.interactive) {
                const latency = self.now_ms - packet.injected_at;
                switch (packet.pane) {
                    .flooded => try self.ctrl_latency.append(self.allocator, latency),
                    .echo => try self.echo_latency.append(self.allocator, latency),
                }
            }
        }
    }

    fn applyAcks(self: *Simulation) !void {
        var index: usize = 0;
        while (index < self.acks.items.len) {
            if (self.acks.items[index].at_ms > self.now_ms) {
                index += 1;
                continue;
            }
            const ack = self.acks.orderedRemove(index);
            const stream = self.streamFor(ack.stream_id);
            const result = try stream.credit.ackAt(self.now_ms, ack.sequence, ack.total_bytes);
            if (result == .duplicate or result == .ignored) continue;
        }
    }

    fn streamFor(self: *Simulation, id: u64) *Stream {
        for (&self.streams) |*stream| {
            if (stream.id == id) return stream;
        }
        unreachable;
    }
};

fn percentile(samples: []u64, percent: usize) u64 {
    if (samples.len == 0) return 0;
    std.mem.sortUnstable(u64, samples, {}, std.sort.asc(u64));
    const index = @min(samples.len - 1, (samples.len * percent) / 100);
    return samples[index];
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    var simulation = try Simulation.init(allocator);
    defer simulation.deinit();
    try simulation.run();

    const ctrl_p99 = percentile(simulation.ctrl_latency.items, 99);
    const echo_p99 = percentile(simulation.echo_latency.items, 99);
    const window = simulation.streams[0].credit.adaptive.effective();

    var out_buffer: [512]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    const writer = &out.interface;
    try writer.print(
        "{{\"schema\":\"davinci.slow-link.v1\",\"rtt_ms\":{d},\"link_mbps\":5,\"ctrl_c_samples\":{d},\"ctrl_c_p99_ms\":{d},\"echo_samples\":{d},\"echo_p99_ms\":{d},\"flood_dropped\":{d},\"window_bytes\":{d}}}\n",
        .{
            rtt_ms,
            simulation.ctrl_latency.items.len,
            ctrl_p99,
            simulation.echo_latency.items.len,
            echo_p99,
            simulation.streams[0].dropped,
            window,
        },
    );
    try writer.flush();

    const target = rtt_ms + 100;
    if (ctrl_p99 > target or echo_p99 > target) {
        std.debug.print("slow-link: p99 exceeded {d} ms\n", .{target});
        std.process.exit(1);
    }
}
