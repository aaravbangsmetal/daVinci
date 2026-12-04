//! Usage parsing, one control connection and exit-code mapping.

const std = @import("std");
const args = @import("args.zig");
const commands = @import("commands.zig");
const connection = @import("connection.zig");
const doctor = @import("doctor.zig");
const help = @import("help.zig");

pub const Options = struct {
    connector: connection.Connector,
    io: std.Io,
    timeout_ms: u64 = connection.default_timeout_ms,
    attach_runner: ?commands.AttachRunner = null,
    /// The pane this command runs inside, from the P1.5 `DAVINCI_PANE`
    /// environment. `open` places its browser pane beside it when set.
    open_pane: ?[]const u8 = null,
};

pub fn run(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    options: Options,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) u8 {
    const parsed = args.parse(argv) catch |failure| {
        err.print("davinci: {s}\n", .{args.message(failure)}) catch {};
        err.print("Try 'davinci help'.\n", .{}) catch {};
        return commands.exit_usage;
    };

    if (std.meta.activeTag(parsed.command) == .help) {
        help.write(out) catch {};
        return commands.exit_ok;
    }

    // Doctor inspects the installed bundle and never starts or connects to the
    // daemon, so it also works before the first session exists.
    if (std.meta.activeTag(parsed.command) == .doctor) {
        return doctor.run(allocator, options.io, .{
            .bundle = parsed.command.doctor.bundle,
            .json = parsed.json,
        }, out, err);
    }

    // A wait request keeps the connection open until its own deadline, so the
    // client read timeout must outlive the requested wait plus network slack.
    const timeout_ms = switch (parsed.command) {
        .wait => |value| @max(options.timeout_ms, @as(u64, value.timeout_ms) + 5 * std.time.ms_per_s),
        else => options.timeout_ms,
    };

    const stream = options.connector.connect(allocator, timeout_ms) catch |failure| {
        err.print("davinci: {s}\n", .{commands.transportMessage(failure)}) catch {};
        return commands.transportExit(failure);
    };

    var control = connection.Client.init(allocator, stream, timeout_ms);
    defer control.deinit();
    control.handshake() catch |failure| {
        err.print("davinci: {s}\n", .{commands.transportMessage(failure)}) catch {};
        return commands.transportExit(failure);
    };

    var runner: commands.Runner = .{
        .allocator = allocator,
        .client = &control,
        .out = out,
        .err = err,
        .json = parsed.json,
        .attach_runner = options.attach_runner,
        .open_pane = options.open_pane,
    };
    return runner.execute(parsed.command);
}
