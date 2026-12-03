const std = @import("std");
const protocol = @import("protocol");
const options = @import("fuzz_options");

const seed: u64 = 0x444156494e434931;
const max_payload = 256;
const max_frames = 3;
const header_len = protocol.header_len;

const Outcome = struct {
    consumed: usize,
    frames: usize,
    pending: bool,
    failure: ?protocol.DecodeError,
};

fn decode(
    backing: std.mem.Allocator,
    random: std.Random,
    bytes: []const u8,
    limit: u32,
    split: bool,
    fail_index: usize,
) !Outcome {
    var counting: std.testing.FailingAllocator = .init(backing, .{ .fail_index = fail_index });
    const gpa = counting.allocator();
    var decoder: protocol.Decoder = .init(limit);
    var outcome: Outcome = undefined;
    {
        defer decoder.deinit(gpa);
        var consumed: usize = 0;
        var frame_start: usize = 0;
        var frames: usize = 0;
        var failure: ?protocol.DecodeError = null;
        stream: while (consumed < bytes.len) {
            const remaining = bytes.len - consumed;
            const chunk_len = if (split) random.intRangeAtMost(usize, 1, @min(remaining, 2 * header_len)) else remaining;
            var chunk = bytes[consumed..][0..chunk_len];
            while (true) {
                const previous_len = chunk.len;
                const allocated_before = counting.allocated_bytes;
                const decoded = decoder.next(gpa, &chunk);
                consumed += previous_len - chunk.len;
                if (decoded) |maybe_frame| {
                    defer if (maybe_frame) |frame| frame.deinit(gpa);

                    if (counting.allocated_bytes != allocated_before) {
                        // A complete, validated header must precede each allocation.
                        if (consumed - frame_start < header_len) return error.AllocatedBeforeHeader;
                        const length = std.mem.readInt(u32, bytes[frame_start..][0..4], .little);
                        if (length > limit or counting.allocated_bytes - allocated_before != length or
                            counting.allocated_bytes - counting.freed_bytes != length)
                            return error.OverAllocation;
                    }

                    const frame = maybe_frame orelse {
                        if (chunk.len != 0) return error.InputLeftUnconsumed;
                        break;
                    };
                    if (consumed - frame_start != header_len + frame.payload.len) return error.WrongFrameLength;
                    try std.testing.expectEqual(frame.payload.len, frame.header.payload_len);
                    try std.testing.expectEqual(bytes[frame_start + 4], @backingInt(frame.header.message_type));
                    try std.testing.expectEqual(std.mem.readInt(u64, bytes[frame_start + 8 ..][0..8], .little), frame.header.stream_id);
                    try std.testing.expectEqual(std.mem.readInt(u64, bytes[frame_start + 16 ..][0..8], .little), frame.header.sequence);
                    try std.testing.expectEqualSlices(u8, bytes[frame_start + header_len .. consumed], frame.payload);
                    frame_start = consumed;
                    frames += 1;
                } else |err| {
                    if (counting.allocated_bytes != allocated_before) return error.AllocatedOnRejection;
                    if (err == error.OutOfMemory) {
                        if (!counting.has_induced_failure or consumed - frame_start != header_len) return err;
                        counting.fail_index = std.math.maxInt(usize);
                        continue;
                    }
                    failure = err;
                    break :stream;
                }
            }
        }
        outcome = .{ .consumed = consumed, .frames = frames, .pending = decoder.inFrame(), .failure = failure };
    }
    if (counting.allocated_bytes != counting.freed_bytes or counting.allocations != counting.deallocations)
        return error.LeakedPayload;
    return outcome;
}

fn exercise(gpa: std.mem.Allocator, random: std.Random, iteration: u64) !void {
    var buffer: [max_frames * (header_len + max_payload)]u8 = undefined;
    const limit = random.intRangeAtMost(u32, 0, max_payload);
    const scenario = random.enumValue(enum { raw, valid, truncated, bad_type, flags, reserved, oversized });
    var length: usize = 0;
    const frame_count = random.intRangeAtMost(usize, 1, max_frames);
    var expected: ?Outcome = null;
    if (scenario == .raw) {
        length = random.intRangeAtMost(usize, 0, buffer.len);
        random.bytes(buffer[0..length]);
    } else {
        var last_start: usize = 0;
        for (0..frame_count) |_| {
            last_start = length;
            var payload: [max_payload]u8 = undefined;
            const payload_len = random.intRangeAtMost(u32, 0, limit);
            random.bytes(payload[0..payload_len]);
            const message_type = random.enumValue(protocol.MessageType);
            const request_response = message_type == .request or message_type == .response;
            const zero_sequence = request_response or message_type == .output_ack;
            length += (try protocol.encode(buffer[length..], .{
                .message_type = message_type,
                .stream_id = if (request_response)
                    0
                else if (message_type == .output_ack)
                    random.int(u64) | 1
                else
                    random.int(u64),
                .sequence = if (zero_sequence) 0 else random.int(u64),
                .payload = payload[0..payload_len],
            })).len;
        }

        const failure: ?protocol.DecodeError = switch (scenario) {
            .raw => unreachable,
            .valid => null,
            .truncated => blk: {
                length = random.intRangeLessThan(usize, last_start + 1, length);
                break :blk null;
            },
            .bad_type => blk: {
                buffer[last_start + 4] = random.intRangeAtMost(u8, 39, 255);
                break :blk error.UnknownType;
            },
            .flags => blk: {
                // SNAPSHOT_BEGIN owns bit 0; every higher bit is unsupported.
                buffer[last_start + 5] = if (buffer[last_start + 4] == @backingInt(protocol.MessageType.snapshot_begin))
                    random.intRangeAtMost(u8, 2, 255)
                else
                    random.intRangeAtMost(u8, 1, 255);
                break :blk error.NonzeroFlags;
            },
            .reserved => blk: {
                std.mem.writeInt(u16, buffer[last_start + 6 ..][0..2], random.intRangeAtMost(u16, 1, 65535), .little);
                break :blk error.NonzeroReserved;
            },
            .oversized => blk: {
                std.mem.writeInt(u32, buffer[last_start..][0..4], random.intRangeAtMost(u32, limit + 1, std.math.maxInt(u32)), .little);
                break :blk error.PayloadTooLarge;
            },
        };
        expected = .{
            .consumed = if (failure != null) last_start + header_len else length,
            .frames = if (scenario == .valid) frame_count else frame_count - 1,
            .pending = scenario != .valid,
            .failure = failure,
        };
    }

    const bytes = buffer[0..length];
    const no_failure = std.math.maxInt(usize);
    const fail_index = if (iteration % 64 == 0) random.uintLessThan(usize, max_frames) else no_failure;
    const contiguous = try decode(gpa, random, bytes, limit, false, no_failure);
    const split = try decode(gpa, random, bytes, limit, true, fail_index);
    if (expected) |outcome| try std.testing.expectEqual(outcome, contiguous);
    try std.testing.expectEqual(contiguous, split);
}

fn runCase(gpa: std.mem.Allocator, random: std.Random, iteration: u64) !void {
    exercise(gpa, random, iteration) catch |err| {
        std.debug.print("protocol fuzz failed at iteration {d}, seed 0x{x}: {s}\n", .{ iteration, seed, @errorName(err) });
        return err;
    };
}

test "seeded protocol fuzz with arbitrary bytes, splits and allocation failures" {
    var prng = std.Random.DefaultPrng.init(seed);
    for (0..10_000) |iteration| try runCase(std.testing.allocator, prng.random(), iteration);
}

pub fn main(init: std.process.Init) !void {
    var allocator: std.heap.DebugAllocator(.{}) = .init;
    defer if (allocator.deinit() == .leak) @panic("protocol fuzz leaked");

    var prng = std.Random.DefaultPrng.init(seed);
    const start = std.Io.Clock.awake.now(init.io);
    const duration_ns = @as(i96, options.seconds) * std.time.ns_per_s;
    var completed: u64 = 0;
    var next_report_s: i96 = 60;
    while (true) {
        for (0..1024) |_| {
            try runCase(allocator.allocator(), prng.random(), completed);
            completed += 1;
        }
        const elapsed = start.durationTo(std.Io.Clock.awake.now(init.io)).nanoseconds;
        const elapsed_s = @divTrunc(elapsed, std.time.ns_per_s);
        if (elapsed >= duration_ns) {
            std.debug.print("protocol fuzz passed: {d} iterations in {d} s, seed 0x{x}\n", .{ completed, elapsed_s, seed });
            return;
        }
        if (elapsed_s >= next_report_s) {
            std.debug.print("protocol fuzz: {d} iterations in {d} s\n", .{ completed, elapsed_s });
            next_report_s = elapsed_s + 60;
        }
    }
}
