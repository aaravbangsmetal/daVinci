const std = @import("std");
const cli = @import("cli");

pub fn main(init: std.process.Init) u8 {
    const allocator = init.gpa;

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    for (init.minimal.args.vector) |arg| {
        argv.append(allocator, std.mem.span(arg)) catch {
            std.debug.print("davinci: out of memory\n", .{});
            return 1;
        };
    }

    const socket_path = cli.unix.socketPath(allocator) catch {
        std.debug.print("davinci: cannot find the account home directory\n", .{});
        return 1;
    };
    defer allocator.free(socket_path);

    var daemon_image: ?[:0]u8 = null;
    defer if (daemon_image) |image| allocator.free(image);
    if (std.c.getenv("DAVINCI_DAEMON")) |value| {
        daemon_image = allocator.dupeSentinel(u8, std.mem.span(value), 0) catch null;
    } else if (argv.items.len != 0) {
        daemon_image = cli.unix.daemonPath(allocator, argv.items[0]) catch null;
    }

    var daemon: cli.unix.Daemon = .{ .options = .{
        .socket_path = socket_path,
        .daemon_path = daemon_image,
    } };

    const open_pane: ?[]const u8 = if (std.c.getenv("DAVINCI_PANE")) |value|
        std.mem.span(value)
    else
        null;

    var out_buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    defer out.interface.flush() catch {};

    var err_buffer: [4096]u8 = undefined;
    var err = std.Io.File.stderr().writerStreaming(init.io, &err_buffer);
    defer err.interface.flush() catch {};

    return cli.run(allocator, argv.items, .{
        .connector = cli.unix.connector(&daemon),
        .io = init.io,
        .open_pane = open_pane,
    }, &out.interface, &err.interface);
}

test {
    _ = cli;
}
