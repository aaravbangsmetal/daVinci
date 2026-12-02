const std = @import("std");
const daemon = @import("daemon");

pub fn main(init: std.process.Init.Minimal) u8 {
    const args = init.args.vector;
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), daemon.pty.launcher_argument))
        daemon.pty.runLauncher(args);

    _ = daemon.pty.raiseFdLimit() catch {
        std.debug.print("davincid: could not raise the descriptor limit\n", .{});
        return 1;
    };
    std.debug.print("davincid: not implemented yet\n", .{});
    return 1;
}

test {
    _ = daemon;
}
