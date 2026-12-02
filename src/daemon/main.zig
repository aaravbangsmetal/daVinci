const std = @import("std");
const daemon = @import("daemon");

pub fn main() u8 {
    std.debug.print("davincid: not implemented yet\n", .{});
    return 1;
}

test {
    _ = daemon;
}
