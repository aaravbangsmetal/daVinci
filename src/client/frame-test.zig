const std = @import("std");
const core = @import("client.zig");
const abi = @import("abi.zig");

const testing = std.testing;

fn size(cols: u16, rows: u16) abi.ViewSize {
    return .{
        .size = @sizeOf(abi.ViewSize),
        .cols = cols,
        .rows = rows,
        .cell_width = 8,
        .cell_height = 16,
    };
}

fn pane(id: u8) [16]u8 {
    var value: [16]u8 = @splat(0);
    value[15] = id;
    return value;
}

fn releaseFrame(frame: *core.Frame, allocator: std.mem.Allocator) void {
    frame.deinit();
    allocator.destroy(frame);
}

test "a frame is an immutable copy of the attached mirror" {
    const client = try core.Client.init(testing.allocator, null);
    defer client.deinit();
    const session = try client.attach(pane(1), size(20, 4));
    try session.write("hello \x1b[1;32mworld\x1b[0m");
    const frame = try session.acquireFrame(testing.allocator);
    defer releaseFrame(frame, testing.allocator);

    try testing.expectEqual(@as(usize, @sizeOf(abi.Frame)), frame.abi.size);
    try testing.expectEqual(@as(u32, 20), frame.abi.cols);
    try testing.expectEqual(@as(u32, 4), frame.abi.rows);
    try testing.expectEqual(@as(u32, 'h'), frame.abi.cells[0].text);
    try testing.expectEqual(@as(u32, 'w'), frame.abi.cells[6].text);
    try testing.expect(frame.abi.cells[6].fg != frame.abi.default_fg);
    try testing.expectEqual(@as(u32, 11), frame.abi.cursor_col);

    try session.write("!");
    const next = try session.acquireFrame(testing.allocator);
    defer releaseFrame(next, testing.allocator);
    // The earlier frame is untouched by later output.
    try testing.expectEqual(@as(u32, 'h'), frame.abi.cells[0].text);
    try testing.expectEqual(@as(u32, '!'), next.abi.cells[11].text);
    try testing.expect(next.abi.sequence > frame.abi.sequence);
}

test "detach removes the stream but leaves other sessions alone" {
    const client = try core.Client.init(testing.allocator, null);
    defer client.deinit();
    const first = try client.attach(pane(1), size(10, 2));
    _ = try client.attach(pane(2), size(12, 3));
    try testing.expectEqual(@as(usize, 2), client.frameCount());
    try testing.expect(client.detach(first.stream_id));
    try testing.expectEqual(@as(usize, 1), client.frameCount());
    try testing.expect(client.find(first.stream_id) == null);
    try testing.expect(!client.detach(first.stream_id));
}

test "selection text and search read the mirror" {
    const client = try core.Client.init(testing.allocator, null);
    defer client.deinit();
    const session = try client.attach(pane(1), size(20, 4));
    try session.write("alpha beta\r\ngamma beta");
    try session.setSelection(.{
        .size = @sizeOf(abi.Selection),
        .start_col = 0,
        .start_row = 0,
        .end_col = 9,
        .end_row = 0,
        .kind = 1,
    });
    const selected = try session.selectionText(testing.allocator);
    defer testing.allocator.free(selected);
    try testing.expectEqualStrings("alpha beta", selected);

    const result = try session.search(testing.allocator, "beta", 0);
    try testing.expectEqual(@as(u32, 2), result.matches);
    try testing.expectEqual(@as(u32, 6), result.first_offset);
}

test "scroll moves the viewport without changing the terminal" {
    const client = try core.Client.init(testing.allocator, null);
    defer client.deinit();
    const session = try client.attach(pane(1), size(20, 2));
    for (0..40) |index| {
        var line: [8]u8 = undefined;
        const text = try std.fmt.bufPrint(&line, "row{d}\r\n", .{index});
        try session.write(text);
    }
    try session.scroll(2, 0);
    const before = try session.acquireFrame(testing.allocator);
    defer releaseFrame(before, testing.allocator);
    try session.scroll(0, -2);
    const after = try session.acquireFrame(testing.allocator);
    defer releaseFrame(after, testing.allocator);
    try testing.expect(after.abi.sequence > before.abi.sequence);
}

const Stress = struct {
    session: *core.Session,
    reads: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    writes: usize,
    done: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    failed: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    allocator: std.mem.Allocator,

    fn writer(self: *Stress, offset: usize) void {
        const text = "line \x1b[1;31mred\x1b[0m Ａ e\xcc\x81\r\n";
        for (0..self.writes) |index| {
            var buffer: [96]u8 = undefined;
            const count = @min(text.len, buffer.len - 8);
            @memcpy(buffer[0..count], text[0..count]);
            const suffix = std.fmt.bufPrint(buffer[count..], "{d}\r\n", .{offset + index}) catch "";
            self.session.write(buffer[0 .. count + suffix.len]) catch {
                self.failed.store(1, .release);
                break;
            };
        }
        _ = self.done.fetchAdd(1, .release);
    }

    fn reader(self: *Stress) void {
        while (true) {
            const frame = self.session.acquireFrame(self.allocator) catch {
                self.failed.store(1, .release);
                return;
            };
            defer releaseFrame(frame, self.allocator);
            if (frame.abi.size != @sizeOf(abi.Frame) or
                frame.abi.rows != 24 or frame.abi.cols != 80 or
                frame.abi.row_count != 24 or frame.abi.cells == null)
            {
                self.failed.store(1, .release);
                return;
            }
            _ = self.reads.fetchAdd(1, .release);
            if (self.done.load(.acquire) >= 2) return;
        }
    }
};

test "thread sanitizer stress: output and frame copies share a session" {
    const client = try core.Client.init(std.heap.c_allocator, null);
    defer client.deinit();
    const session = try client.attach(pane(7), size(80, 24));

    var stress = Stress{
        .session = session,
        .writes = 200,
        .allocator = std.heap.c_allocator,
    };
    var threads: [5]std.Thread = undefined;
    threads[0] = try std.Thread.spawn(.{}, Stress.writer, .{ &stress, 0 });
    threads[1] = try std.Thread.spawn(.{}, Stress.writer, .{ &stress, 1000 });
    for (threads[2..]) |*thread| {
        thread.* = try std.Thread.spawn(.{}, Stress.reader, .{&stress});
    }
    for (&threads) |thread| thread.join();

    try testing.expectEqual(@as(u32, 0), stress.failed.load(.acquire));
    try testing.expect(stress.reads.load(.acquire) > 0);
}
