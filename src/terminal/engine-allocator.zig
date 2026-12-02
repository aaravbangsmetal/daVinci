const std = @import("std");
const c = @import("engine_c");

pub const EngineAllocator = struct {
    backing: std.mem.Allocator,
    interface: c.GhosttyAllocator,
    allocation_failed: bool = false,
    bytes_remaining: ?usize = null,
    limit_hit: bool = false,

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
        if (self.exceedsLimit(0, len)) {
            self.allocation_failed = true;
            self.limit_hit = true;
            return null;
        }
        const memory = self.backing.rawAlloc(len, alignFromC(alignment), ret_addr) orelse {
            self.allocation_failed = true;
            return null;
        };
        self.account(0, len);
        return memory;
    }

    fn resize(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, new_len: usize, ret_addr: usize) callconv(.c) bool {
        const bytes: [*]u8 = @ptrCast(memory);
        const self = fromContext(ctx);
        if (self.exceedsLimit(len, new_len)) return false;
        if (!self.backing.rawResize(bytes[0..len], alignFromC(alignment), new_len, ret_addr)) return false;
        self.account(len, new_len);
        return true;
    }

    fn remap(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, new_len: usize, ret_addr: usize) callconv(.c) ?*anyopaque {
        const bytes: [*]u8 = @ptrCast(memory);
        const self = fromContext(ctx);
        if (self.exceedsLimit(len, new_len)) return null;
        const remapped = self.backing.rawRemap(bytes[0..len], alignFromC(alignment), new_len, ret_addr) orelse return null;
        self.account(len, new_len);
        return remapped;
    }

    fn free(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, ret_addr: usize) callconv(.c) void {
        const bytes: [*]u8 = @ptrCast(memory);
        const self = fromContext(ctx);
        self.backing.rawFree(bytes[0..len], alignFromC(alignment), ret_addr);
        self.account(len, 0);
    }

    fn exceedsLimit(self: *const EngineAllocator, old_len: usize, new_len: usize) bool {
        const remaining = self.bytes_remaining orelse return false;
        return new_len -| old_len > remaining;
    }

    fn account(self: *EngineAllocator, old_len: usize, new_len: usize) void {
        if (self.bytes_remaining) |remaining| self.bytes_remaining = remaining + old_len - new_len;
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
