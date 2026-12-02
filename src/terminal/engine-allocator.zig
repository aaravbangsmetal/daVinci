const std = @import("std");
const c = @import("engine_c");

pub const EngineAllocator = struct {
    backing: std.mem.Allocator,
    interface: c.GhosttyAllocator,
    allocation_failed: bool = false,

    /// Initialize at the final address: the engine borrows the interface and context.
    pub fn init(self: *EngineAllocator, backing: std.mem.Allocator) void {
        self.* = .{
            .backing = backing,
            .interface = .{ .ctx = self, .vtable = &vtable },
        };
    }

    const vtable: c.GhosttyAllocatorVtable = .{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
        .reserved = @splat(null),
    };

    fn fromContext(ctx: ?*anyopaque) *EngineAllocator {
        return @ptrCast(@alignCast(ctx));
    }

    fn alignFromC(log2_alignment: u8) std.mem.Alignment {
        return @fromBackingInt(@intCast(@as(std.math.Log2Int(usize), @intCast(log2_alignment))));
    }

    fn alloc(ctx: ?*anyopaque, len: usize, alignment: u8, ret_addr: usize) callconv(.c) ?*anyopaque {
        const self = fromContext(ctx);
        return self.backing.rawAlloc(len, alignFromC(alignment), ret_addr) orelse {
            self.allocation_failed = true;
            return null;
        };
    }

    fn resize(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, new_len: usize, ret_addr: usize) callconv(.c) bool {
        const bytes: [*]u8 = @ptrCast(memory);
        return fromContext(ctx).backing.rawResize(bytes[0..len], alignFromC(alignment), new_len, ret_addr);
    }

    fn remap(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, new_len: usize, ret_addr: usize) callconv(.c) ?*anyopaque {
        const bytes: [*]u8 = @ptrCast(memory);
        return fromContext(ctx).backing.rawRemap(bytes[0..len], alignFromC(alignment), new_len, ret_addr);
    }

    fn free(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, ret_addr: usize) callconv(.c) void {
        const bytes: [*]u8 = @ptrCast(memory);
        fromContext(ctx).backing.rawFree(bytes[0..len], alignFromC(alignment), ret_addr);
    }
};

test "engine allocation uses the caller allocator and reports exhaustion" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 1 });
    var allocator: EngineAllocator = undefined;
    allocator.init(failing.allocator());

    const bytes = c.ghostty_alloc(&allocator.interface, 64);
    try std.testing.expect(bytes != null);
    defer c.ghostty_free(&allocator.interface, bytes, 64);
    try std.testing.expect(!allocator.allocation_failed);

    try std.testing.expect(c.ghostty_alloc(&allocator.interface, 64) == null);
    try std.testing.expect(allocator.allocation_failed);
}
