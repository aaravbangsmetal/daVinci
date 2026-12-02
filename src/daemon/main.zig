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
    daemon.socket.ignoreSigpipe() catch {
        std.debug.print("davincid: could not ignore SIGPIPE\n", .{});
        return 1;
    };

    const listener = daemon.socket.Listener.openAccount(128) catch |err| {
        std.debug.print("davincid: could not open the local socket ({s})\n", .{@errorName(err)});
        return 1;
    };
    var service = daemon.service.Service.init(std.heap.c_allocator, listener, .{}) catch |err| {
        std.debug.print("davincid: could not start the peer service ({s})\n", .{@errorName(err)});
        listener.close();
        return 1;
    };
    defer service.deinit();

    service.run() catch |err| {
        std.debug.print("davincid: service stopped ({s})\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

test {
    _ = daemon;
}
