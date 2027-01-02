//! `davinci attach`: drive one pane mirror on the outer terminal.
//!
//! The daemon owns the PTY and the authoritative terminal. This command feeds
//! the client mirror from the ordered stream, then renders only the mirror's
//! render state. Program bytes never reach the outer terminal, so a program
//! query cannot be answered twice.
//!
//! Detach with Ctrl-\ then `d`. Every exit path restores the outer terminal.

const std = @import("std");
const client = @import("client");
const terminal = @import("terminal");
const screen = @import("screen.zig");
const chord = @import("chord.zig");
const term = @import("term.zig");

pub const exit_ok: u8 = 0;
pub const exit_error: u8 = 1;
pub const exit_not_found: u8 = 3;
pub const exit_timeout: u8 = 4;

pub const Reason = enum {
    detached,
    exited,
    daemon_lost,
    stopped,
};

pub const Outcome = struct {
    reason: Reason,
    code: u8,
};

pub const Options = struct {
    pane_id: u128,
    socket_path: []const u8,
    input_fd: std.posix.fd_t = 0,
    output_fd: std.posix.fd_t = 1,
};

pub fn run(allocator: std.mem.Allocator, options: Options) Outcome {
    const transport = client.transport.connectUnix(allocator, options.socket_path) catch {
        return .{ .reason = .daemon_lost, .code = exit_error };
    };
    var guard = term.Terminal.init(options.input_fd, options.output_fd);
    guard.enter() catch {
        transport.close();
        return .{ .reason = .daemon_lost, .code = exit_error };
    };
    defer guard.leave();

    var signal_guard = Signals.install() catch {
        transport.close();
        return .{ .reason = .daemon_lost, .code = exit_error };
    };
    defer signal_guard.restore();
    stop_requested.store(0, .release);
    resize_requested.store(false, .release);

    return runInner(allocator, transport, .{
        .pane_id = options.pane_id,
        .view_size = clampSize(guard.size()),
        .input_fd = options.input_fd,
        .output_fd = options.output_fd,
    });
}

const InnerOptions = struct {
    pane_id: u128,
    view_size: client.attach.ViewSize,
    input_fd: std.posix.fd_t,
    output_fd: std.posix.fd_t,
};

/// Run over an already connected transport. Tests use a socket pair and
/// non-tty descriptors.
pub fn runInner(allocator: std.mem.Allocator, transport: client.transport.Transport, options: InnerOptions) Outcome {
    var connection = client.Connection.init(allocator, .{
        .machine = 1,
        .client_kind = .cli,
        .attach = .{ .pane_id = options.pane_id, .view_size = options.view_size },
    }, transport, null) catch {
        transport.close();
        return .{ .reason = .daemon_lost, .code = exit_error };
    };
    defer connection.deinit();

    var render_state = terminal.RenderState.init(allocator) catch {
        return .{ .reason = .daemon_lost, .code = exit_error };
    };
    defer render_state.deinit();
    var renderer = screen.Renderer.init(allocator);
    defer renderer.deinit();
    // Rendering writes ANSI sequences for the outer terminal; input is sent
    // to the daemon's PTY. The two byte streams must never share a buffer.
    var screen_bytes = std.ArrayList(u8).empty;
    defer screen_bytes.deinit(allocator);
    var input_bytes = std.ArrayList(u8).empty;
    defer input_bytes.deinit(allocator);

    var input_pending = false;
    var dirty = true;

    while (true) {
        if (stop_requested.load(.acquire) != 0) return .{ .reason = .stopped, .code = exit_ok };
        const now = client.connection.monotonicMs();

        if (resize_requested.swap(false, .acquire)) {
            const size = clampSize(currentSize(options.input_fd));
            connection.setAttach(.{ .pane_id = options.pane_id, .view_size = size }, now) catch {};
            dirty = true;
        }

        connection.step(now);

        while (connection.takeEvent()) |event| switch (event) {
            .attach_failed => return .{ .reason = .daemon_lost, .code = exit_not_found },
            .disconnected, .closed => {
                if (connection.mirror() != null) {
                    draw(allocator, &connection, render_state, &renderer, &screen_bytes, options.output_fd) catch {};
                }
                return .{ .reason = .daemon_lost, .code = exit_error };
            },
            .exited => {
                draw(allocator, &connection, render_state, &renderer, &screen_bytes, options.output_fd) catch {};
                return .{ .reason = .exited, .code = exit_ok };
            },
            .attached, .mirror_ready, .gap => dirty = true,
            else => {},
        };

        if (dirty and connection.mirror() != null) {
            draw(allocator, &connection, render_state, &renderer, &screen_bytes, options.output_fd) catch
                return .{ .reason = .daemon_lost, .code = exit_error };
            dirty = false;
        }

        var polls: [3]std.posix.pollfd = undefined;
        var owners: [3]Owner = undefined;
        var count: usize = 0;
        polls[count] = .{ .fd = options.input_fd, .events = std.posix.POLL.IN, .revents = 0 };
        owners[count] = .input;
        count += 1;
        if (connection.pollFd()) |fd| {
            polls[count] = .{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 };
            owners[count] = .read;
            count += 1;
        }
        if (connection.writeFd()) |fd| {
            polls[count] = .{ .fd = fd, .events = std.posix.POLL.OUT, .revents = 0 };
            owners[count] = .write;
            count += 1;
        }

        const wait: i32 = if (connection.nextWake(now)) |wake| blk: {
            const delta = if (wake > now) wake - now else 0;
            break :blk @intCast(@min(delta, 100));
        } else 100;

        _ = std.posix.poll(polls[0..count], wait) catch continue;

        for (polls[0..count], owners[0..count]) |poll, owner| {
            if (poll.revents == 0) continue;
            switch (owner) {
                .input => {
                    var buffer: [4096]u8 = undefined;
                    const length = std.posix.read(options.input_fd, &buffer) catch 0;
                    if (length == 0) return .{ .reason = .detached, .code = exit_ok };
                    input_bytes.clearRetainingCapacity();
                    const translated = chord.feed(&input_pending, buffer[0..length], &input_bytes, allocator) catch
                        return .{ .reason = .daemon_lost, .code = exit_error };
                    if (translated.detach) return .{ .reason = .detached, .code = exit_ok };
                    if (input_bytes.items.len != 0) {
                        connection.sendInput(input_bytes.items) catch {};
                    }
                },
                .read => {
                    connection.onReadable(now);
                    dirty = true;
                },
                .write => connection.onWritable(now),
            }
        }
    }
}

const Owner = enum { input, read, write };

fn draw(
    allocator: std.mem.Allocator,
    connection: *client.Connection,
    render_state: *terminal.RenderState,
    renderer: *screen.Renderer,
    encoded: *std.ArrayList(u8),
    output_fd: std.posix.fd_t,
) !void {
    const mirror = connection.mirror() orelse return;
    try render_state.begin(mirror);
    try render_state.end();
    var frame = try render_state.copy(allocator);
    defer frame.deinit();
    try render_state.clean();

    const view = screenFrame(frame);
    encoded.clearRetainingCapacity();
    try renderer.draw(view, encoded);
    try term.writeAll(output_fd, encoded.items);
}

comptime {
    // The renderer reads client cells through its own extern layout.
    std.debug.assert(@sizeOf(terminal.RenderCell) == @sizeOf(screen.Cell));
    std.debug.assert(@offsetOf(terminal.RenderCell, "text") == @offsetOf(screen.Cell, "text"));
    std.debug.assert(@offsetOf(terminal.RenderCell, "flags") == @offsetOf(screen.Cell, "flags"));
    std.debug.assert(@sizeOf(terminal.RenderGrapheme) == @sizeOf(screen.Grapheme));
}

fn screenFrame(frame: terminal.RenderFrame) screen.Frame {
    const cells: []const screen.Cell = if (frame.cells.len == 0)
        &.{}
    else
        @as([*]const screen.Cell, @ptrCast(frame.cells.ptr))[0..frame.cells.len];
    const graphemes: []const screen.Grapheme = if (frame.graphemes.len == 0)
        &.{}
    else
        @as([*]const screen.Grapheme, @ptrCast(frame.graphemes.ptr))[0..frame.graphemes.len];
    return .{
        .cols = frame.cols,
        .rows = frame.rows,
        .cursor = .{
            .column = frame.cursor.column,
            .row = frame.cursor.row,
            .style = frame.cursor.style,
            .visible = frame.cursor.visible,
            .blinking = frame.cursor.blinking,
        },
        .default_fg = frame.default_fg,
        .default_bg = frame.default_bg,
        .cells = cells,
        .graphemes = graphemes,
        .codepoints = frame.codepoints,
    };
}

pub fn clampSize(size: term.Size) client.attach.ViewSize {
    return .{
        .cols = std.math.clamp(size.cols, 2, 2000),
        .rows = std.math.clamp(size.rows, 1, 1000),
    };
}

fn currentSize(fd: std.posix.fd_t) term.Size {
    return term.Terminal.init(fd, fd).size();
}

var stop_requested = std.atomic.Value(i32).init(0);
var resize_requested = std.atomic.Value(bool).init(false);

fn handleSignal(signal: std.c.SIG) callconv(.c) void {
    switch (signal) {
        .WINCH => resize_requested.store(true, .release),
        .INT, .TERM, .HUP, .QUIT => stop_requested.store(@intCast(@backingInt(signal)), .release),
        else => {},
    }
}

const signals = [_]std.c.SIG{ .WINCH, .INT, .TERM, .HUP, .QUIT };

const Signals = struct {
    saved: [signals.len]std.c.Sigaction = undefined,
    count: usize = 0,

    fn install() !Signals {
        var self: Signals = .{};
        errdefer self.restore();
        var action: std.c.Sigaction = .{ .handler = .{ .handler = handleSignal }, .mask = 0, .flags = 0 };
        for (signals) |signal| {
            if (std.c.sigaction(signal, &action, &self.saved[self.count]) != 0) return error.Signal;
            self.count += 1;
        }
        return self;
    }

    fn restore(self: *Signals) void {
        for (signals[0..self.count], self.saved[0..self.count]) |signal, action| {
            _ = std.c.sigaction(signal, &action, null);
        }
        self.count = 0;
    }
};

const testing = std.testing;

test "view size is clamped to the protocol bounds" {
    try testing.expectEqual(@as(u16, 2), clampSize(.{ .cols = 0, .rows = 0 }).cols);
    try testing.expectEqual(@as(u16, 1), clampSize(.{ .cols = 0, .rows = 0 }).rows);
    try testing.expectEqual(@as(u16, 2000), clampSize(.{ .cols = 5000, .rows = 5000 }).cols);
    try testing.expectEqual(@as(u16, 1000), clampSize(.{ .cols = 5000, .rows = 5000 }).rows);
}

test {
    _ = @import("attach-test.zig");
}
