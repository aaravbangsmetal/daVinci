//! Client-side `pane.attach` request construction.
//!
//! The daemon owns whether an attach is allowed. The client only serializes
//! the pane and view size the app asked for, preserving the protocol's JSON
//! grammar (IDs as 32 lowercase hex characters, view sizes as bounded
//! integers).

const std = @import("std");
const protocol = @import("protocol");
const id = @import("id.zig");

const limits = protocol.limits;
const terminal = @import("terminal");

pub const ViewSize = struct {
    cols: u16,
    rows: u16,
    cell_w: u16 = 0,
    cell_h: u16 = 0,

    pub fn validate(self: ViewSize) error{InvalidViewSize}!void {
        if (self.cols < limits.columns_min or self.cols > limits.columns_max or
            self.rows < limits.rows_min or self.rows > limits.rows_max)
            return error.InvalidViewSize;
    }

    pub fn terminalSize(self: ViewSize) terminal.Size {
        return .{
            .grid = .{ .columns = self.cols, .rows = self.rows },
            .cell_width_px = self.cell_w,
            .cell_height_px = self.cell_h,
        };
    }

    pub fn wire(self: ViewSize) protocol.binary.Size {
        return .{ .cols = self.cols, .rows = self.rows, .cell_w = self.cell_w, .cell_h = self.cell_h };
    }
};

pub const Request = struct {
    request_id: u64,
    pane_id: u128,
    view_size: ViewSize,

    /// JSON payload for a REQUEST frame. The caller owns the returned bytes.
    pub fn encode(self: Request, allocator: std.mem.Allocator) ![]u8 {
        try self.view_size.validate();
        var pane_text: [32]u8 = undefined;
        if (!id.writeHexId(self.pane_id, &pane_text)) return error.InvalidPaneId;

        const Params = struct {
            pane_id: []const u8,
            view_size: ViewSize,
        };
        const Message = struct {
            request_id: u64,
            method: []const u8,
            params: Params,
        };
        return std.json.Stringify.valueAlloc(allocator, Message{
            .request_id = self.request_id,
            .method = "pane.attach",
            .params = .{ .pane_id = &pane_text, .view_size = self.view_size },
        }, .{});
    }
};

pub const Attached = struct {
    stream_id: u64,
    epoch: u32,
};

/// Reads the result of a validated `pane.attach` response. `control` already
/// checked the envelope and method schema; this extracts the two fields the
/// stream needs.
pub fn readResponse(response: *const protocol.control.Response) error{
    NotAttached,
    InvalidResult,
}!Attached {
    if (response.outcome != .result) return error.NotAttached;
    const result = response.outcome.result;

    const stream_value = result.get("stream_id") orelse return error.InvalidResult;
    const stream_id = readInt(u64, stream_value) orelse return error.InvalidResult;
    if (stream_id == 0) return error.InvalidResult;

    const epoch_value = result.get("epoch") orelse return error.InvalidResult;
    const epoch = readInt(u32, epoch_value) orelse return error.InvalidResult;
    return .{ .stream_id = stream_id, .epoch = epoch };
}

fn readInt(comptime T: type, value: std.json.Value) ?T {
    return switch (value) {
        .number_string => |text| std.fmt.parseInt(T, text, 10) catch null,
        .integer => |integer| if (integer >= 0 and integer <= std.math.maxInt(T))
            @intCast(integer)
        else
            null,
        else => null,
    };
}

const testing = std.testing;

test "attach request carries the pane ID and view size in the control schema" {
    const payload = try (Request{
        .request_id = 7,
        .pane_id = 0x0123456789abcdef0123456789abcdef,
        .view_size = .{ .cols = 120, .rows = 40, .cell_w = 8, .cell_h = 16 },
    }).encode(testing.allocator);
    defer testing.allocator.free(payload);

    try testing.expectEqualStrings(
        "{\"request_id\":7,\"method\":\"pane.attach\",\"params\":{\"pane_id\":\"0123456789abcdef0123456789abcdef\",\"view_size\":{\"cols\":120,\"rows\":40,\"cell_w\":8,\"cell_h\":16}}}",
        payload,
    );

    const frame_payload = payloadFrame(payload);
    const request = try protocol.control.decodeRequest(testing.allocator, protocol.control.v0, frame_payload);
    defer request.deinit();
    try testing.expectEqual(protocol.control.Method.@"pane.attach", request.outcome.call.method);
}

test "attach requests reject zero pane IDs and invalid view sizes" {
    const allocator = testing.allocator;
    try testing.expectError(error.InvalidPaneId, (Request{
        .request_id = 0,
        .pane_id = 0,
        .view_size = .{ .cols = 80, .rows = 24 },
    }).encode(allocator));
    try testing.expectError(error.InvalidViewSize, (Request{
        .request_id = 0,
        .pane_id = 1,
        .view_size = .{ .cols = 1, .rows = 24 },
    }).encode(allocator));
    try testing.expectError(error.InvalidViewSize, (Request{
        .request_id = 0,
        .pane_id = 1,
        .view_size = .{ .cols = 80, .rows = 0 },
    }).encode(allocator));
}

fn payloadFrame(payload: []const u8) protocol.Frame {
    return .{
        .header = .{ .message_type = .request, .payload_len = @intCast(payload.len) },
        .payload = payload,
    };
}
