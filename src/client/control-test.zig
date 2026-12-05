const std = @import("std");
const protocol = @import("protocol");
const control = @import("control.zig");
const test_support = @import("test-support.zig");

const testing = std.testing;

test "a control request travels over a transport pair like an SSH bridge" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();

    const request_id: u64 = 5;
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(allocator);
    try test_support.appendWelcome(&script, allocator);
    try test_support.appendFrame(
        &script,
        allocator,
        .response,
        0,
        0,
        "{\"request_id\":5,\"result\":{\"revision\":0,\"windows\":[]}}",
    );
    try memory.push(script.items);
    memory.setEof(false);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try control.requestTransport(
        allocator,
        memory.transport(),
        request_id,
        "window.list",
        "",
        &out,
    );

    try testing.expectEqualStrings(
        "{\"request_id\":5,\"result\":{\"revision\":0,\"windows\":[]}}",
        out.items,
    );
    const sent = memory.written();
    try testing.expect(std.mem.indexOf(u8, sent, "\"method\":\"window.list\"") != null);
    try testing.expect(std.mem.indexOf(u8, sent, "\"request_id\":5") != null);
}

test "an unknown control method is refused before it opens a transport" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    memory.setEof(false);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try testing.expectError(
        error.UnknownMethod,
        control.requestTransport(allocator, memory.transport(), 1, "not.a.method", "", &out),
    );
}
