const std = @import("std");
const cli = @import("cli");

pub fn main() u8 {
    std.debug.print("davinci {s}: not implemented yet\n", .{cli.client.version});
    return 1;
}

test {
    _ = cli;
}
