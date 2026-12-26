//! Transport-neutral control payload validation. Connection state and method
//! execution belong to the endpoints.

const std = @import("std");
const json = @import("control-json.zig");
const schema = @import("control-schema.zig");
const framing = @import("frame.zig");
const Frame = @import("decoder.zig").Frame;

pub const v0: u32 = 0;
pub const Method = schema.Method;
pub const WaitKind = schema.WaitKind;
pub const Object = schema.Object;
pub const SubscriptionOptions = schema.SubscriptionOptions;
pub const readSubscriptionOptions = schema.readSubscriptionOptions;
pub const validEnvironmentName = schema.validEnvironmentName;

/// Shared object grammar for every JSON control payload. The handshake and
/// event producers select their own field schemas.
pub const parseObject = json.parseObject;

pub const ErrorCode = enum {
    invalid_request,
    unknown_method,
    invalid_params,
    not_found,
    revision_conflict,
    limit_exceeded,
    unsupported,
    internal,
};

pub const DecodeError = json.Error || error{
    UnsupportedVersion,
    InvalidHeader,
    InvalidEnvelope,
    InvalidResult,
    InvalidPendingRequest,
    UnexpectedRequestId,
};

pub const Request = struct {
    request_id: u64,
    outcome: union(enum) {
        call: struct { method: Method, params: Object },
        rejected: ErrorCode,
    },
    parsed: std.json.Parsed(std.json.Value),

    /// Copies the correlation data needed to validate replies to an accepted call.
    pub fn pendingResponse(self: Request) ?PendingRequest {
        if (self.outcome != .call) return null;
        const call = self.outcome.call;
        return .{
            .request_id = self.request_id,
            .method = call.method,
            .wait_kind = if (call.method == .@"pane.wait") schema.readWaitKind(call.params.get("kind").?) else null,
        };
    }

    pub fn deinit(self: Request) void {
        self.parsed.deinit();
    }
};

pub const PendingRequest = struct {
    request_id: u64,
    method: Method,
    /// Present for pane.wait calls so the reply can be checked against the condition.
    wait_kind: ?WaitKind = null,
};

pub const ErrorReply = struct {
    code: ?ErrorCode,
    wire_code: []const u8,
    message: []const u8,
    retryable: bool,
};

pub const Response = struct {
    request_id: u64,
    outcome: union(enum) {
        result: Object,
        failure: ErrorReply,
    },
    parsed: std.json.Parsed(std.json.Value),

    pub fn deinit(self: Response) void {
        self.parsed.deinit();
    }
};

/// Once the envelope is structurally valid, semantic rejections keep the ID
/// so the daemon can return a stable error without dispatching the method.
/// The returned request owns its data and must be deinitialized.
pub fn decodeRequest(allocator: std.mem.Allocator, version: u32, frame: Frame) DecodeError!Request {
    const parsed = try parseFrame(allocator, version, frame, .request);
    errdefer parsed.deinit();

    const object = parsed.value.object;
    const request_id = try readRequestId(object);
    const method = object.get("method") orelse return error.InvalidEnvelope;
    const params = object.get("params") orelse return error.InvalidEnvelope;
    if (method != .string or params != .object) return error.InvalidEnvelope;

    const outcome: @FieldType(Request, "outcome") = outcome: {
        if (method.string.len == 0) break :outcome .{ .rejected = .invalid_request };
        const known = std.meta.stringToEnum(Method, method.string) orelse
            break :outcome .{ .rejected = .unknown_method };
        if (!schema.validParams(known, params.object)) break :outcome .{ .rejected = .invalid_params };
        break :outcome .{ .call = .{ .method = known, .params = params.object } };
    };
    return .{ .request_id = request_id, .outcome = outcome, .parsed = parsed };
}

/// The client supplies the pending call from its connection state.
/// The returned response owns its data and must be deinitialized.
pub fn decodeResponse(allocator: std.mem.Allocator, version: u32, frame: Frame, pending: PendingRequest) DecodeError!Response {
    if ((pending.method == .@"pane.wait") != (pending.wait_kind != null)) return error.InvalidPendingRequest;
    const parsed = try parseFrame(allocator, version, frame, .response);
    errdefer parsed.deinit();

    const object = parsed.value.object;
    const request_id = try readRequestId(object);
    if (request_id != pending.request_id) return error.UnexpectedRequestId;

    const result = object.get("result");
    const failure = object.get("error");
    if ((result == null) == (failure == null)) return error.InvalidEnvelope;

    const outcome: @FieldType(Response, "outcome") = if (result) |value| outcome: {
        if (value != .object) return error.InvalidEnvelope;
        if (!schema.validResult(pending.method, value.object, pending.wait_kind)) return error.InvalidResult;
        break :outcome .{ .result = value.object };
    } else .{ .failure = try readError(failure.?) };
    return .{ .request_id = request_id, .outcome = outcome, .parsed = parsed };
}

fn parseFrame(
    allocator: std.mem.Allocator,
    version: u32,
    frame: Frame,
    message_type: framing.MessageType,
) DecodeError!std.json.Parsed(std.json.Value) {
    if (version != v0) return error.UnsupportedVersion;
    const header = frame.header;
    if (header.message_type != message_type or header.payload_len != frame.payload.len) return error.InvalidHeader;
    header.validateControlFields() catch return error.InvalidHeader;
    return parseObject(allocator, frame.payload);
}

fn readRequestId(object: Object) DecodeError!u64 {
    const value = object.get("request_id") orelse return error.InvalidEnvelope;
    return schema.readInt(u64, value) orelse return error.InvalidEnvelope;
}

fn readError(value: std.json.Value) DecodeError!ErrorReply {
    if (value != .object) return error.InvalidEnvelope;
    const object = value.object;
    const code = object.get("code") orelse return error.InvalidEnvelope;
    const message = object.get("message") orelse return error.InvalidEnvelope;
    if (code != .string or code.string.len == 0 or message != .string) return error.InvalidEnvelope;

    const retryable = if (object.get("retryable")) |field| flag: {
        if (field != .bool) return error.InvalidEnvelope;
        break :flag field.bool;
    } else false;

    return .{
        .code = std.meta.stringToEnum(ErrorCode, code.string),
        .wire_code = code.string,
        .message = message.string,
        .retryable = retryable,
    };
}
