//! SSH transport for a remote machine.
//!
//! `open` spawns `/usr/bin/ssh` with an explicit argument vector. Each
//! transport is one machine connection and owns its own child process. SSH's
//! stdout carries the daemon protocol and nothing else. stderr is drained into
//! a separate bounded line buffer for diagnostics and never reaches the
//! protocol decoder, so a hostile remote cannot inject frames through it.
//!
//! The system `ssh` supplies keys, the agent, host checks, jump hosts and
//! `~/.ssh/config`. This module only chooses the destination, identity files,
//! jump host and askpass helper, and it passes every value as one argv entry.
//! It never builds a shell command.
//!
//! The child process lives in `ssh-process.zig`. Where an app cannot start
//! one (iOS), `open` still validates and then returns `error.Unsupported`.

const std = @import("std");
const connection_mod = @import("connection.zig");
const platform = @import("platform.zig");
const transport_mod = @import("transport.zig");

const Allocator = std.mem.Allocator;
const transport = transport_mod.Transport;

pub const default_executable = "/usr/bin/ssh";
pub const max_host_bytes = 255;
pub const max_jump_bytes = 1024;
pub const max_diagnostic_line = 4096;

/// What the UI should do with one line of SSH's stderr.
pub const DiagnosticKind = enum {
    stderr,
    host_key_changed,
    host_key_unknown,
    authentication_failed,
};

pub const Diagnostic = struct {
    kind: DiagnosticKind,
    /// Borrowed for the duration of the callback. Copy it to keep it.
    text: []const u8,
};

pub const DiagnosticSink = struct {
    context: *anyopaque,
    /// Called on the client I/O thread. It must not block or re-enter the
    /// connection.
    onDiagnostic: *const fn (context: *anyopaque, diagnostic: Diagnostic) void,
};

pub const Options = struct {
    /// Test seam. Production uses `/usr/bin/ssh`.
    executable: []const u8 = default_executable,
    /// `user@host`, `host`, or a bracketed IPv6 destination.
    destination: []const u8,
    port: ?u16 = null,
    identity_files: []const []const u8 = &.{},
    jump_host: ?[]const u8 = null,
    /// Absolute path to an askpass helper. When set, OpenSSH is forced to use
    /// it for password and host-key confirmation prompts.
    askpass: ?[]const u8 = null,
    /// Overrides `SSH_AUTH_SOCK` in the child. The app supplies the user's
    /// agent socket because launchd's inherited one is not enough (P0.8).
    agent_socket: ?[]const u8 = null,
    /// Command the remote shell runs. P17.2 replaces the path after install.
    remote_command: []const []const u8 = &.{ "davincid", "bridge" },
    diagnostics: ?DiagnosticSink = null,
    /// Test seam. How long `close` waits for ssh to exit before killing it.
    /// Anything ssh would still have written to stderr by then is lost.
    terminate_wait_ms: u64 = 200,
};

pub const ValidateError = error{
    InvalidExecutable,
    InvalidDestination,
    InvalidPort,
    InvalidIdentityFile,
    InvalidJumpHost,
    InvalidAskpass,
    InvalidAgentSocket,
    InvalidRemoteCommand,
};

pub const OpenError = ValidateError || error{
    Unsupported,
    Pipe,
    SetFlags,
    SpawnActions,
    SpawnAttributes,
    Spawn,
} || Allocator.Error;

pub fn validate(options: Options) ValidateError!void {
    if (options.executable.len == 0 or std.mem.indexOfScalar(u8, options.executable, 0) != null)
        return error.InvalidExecutable;
    try validateDestination(options.destination, error.InvalidDestination);
    if (options.port) |port| if (port == 0) return error.InvalidPort;
    for (options.identity_files) |path| {
        if (path.len == 0) return error.InvalidIdentityFile;
    }
    if (options.jump_host) |jump| try validateJumpHost(jump);
    if (options.askpass) |path| {
        if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null)
            return error.InvalidAskpass;
    }
    if (options.agent_socket) |path| {
        if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null)
            return error.InvalidAgentSocket;
    }
    for (options.remote_command) |part| {
        if (std.mem.indexOfScalar(u8, part, 0) != null) return error.InvalidRemoteCommand;
    }
}

/// Opens one SSH process and returns its stdout/stdin as a transport.
///
/// Reconnecting means calling this again: an overrun or broken connection is
/// never repaired in place. Callers create one `Connector` per machine.
pub fn open(allocator: Allocator, options: Options) OpenError!transport {
    try validate(options);
    if (!platform.has_ssh_process) return error.Unsupported;
    return @import("ssh-process.zig").open(allocator, options);
}

/// A factory for the client core's reconnect loop.
///
/// The `Options` slices are borrowed. Keep the `Connector` (and whatever it
/// borrows) alive for as long as connections are recreated.
pub const Connector = struct {
    options: Options,

    pub fn init(options: Options) Connector {
        return .{ .options = options };
    }

    pub fn connection(self: *Connector) connection_mod.Connector {
        return .{ .context = self, .connect = connectThunk };
    }

    fn connectThunk(context: *anyopaque, allocator: Allocator) transport_mod.ConnectError!transport {
        const self: *Connector = @ptrCast(@alignCast(context));
        return open(allocator, self.options) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Connect,
        };
    }
};

pub fn classify(text: []const u8) DiagnosticKind {
    if (containsIgnoreCase(text, "REMOTE HOST IDENTIFICATION HAS CHANGED") or
        containsIgnoreCase(text, "POSSIBLE DNS SPOOFING DETECTED"))
        return .host_key_changed;
    if (containsIgnoreCase(text, "AUTHENTICITY OF HOST") or
        containsIgnoreCase(text, "ARE YOU SURE YOU WANT TO CONTINUE"))
        return .host_key_unknown;
    if (containsIgnoreCase(text, "PERMISSION DENIED") or
        containsIgnoreCase(text, "TOO MANY AUTHENTICATION FAILURES"))
        return .authentication_failed;
    return .stderr;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (haystack.len < needle.len) return false;
    var index: usize = 0;
    while (index + needle.len <= haystack.len) : (index += 1) {
        var offset: usize = 0;
        while (offset < needle.len) : (offset += 1) {
            if (std.ascii.toLower(haystack[index + offset]) != std.ascii.toLower(needle[offset]))
                break;
        }
        if (offset == needle.len) return true;
    }
    return false;
}

fn validateDestination(value: []const u8, comptime invalid: ValidateError) ValidateError!void {
    if (value.len == 0 or value.len > max_host_bytes) return invalid;
    if (value[0] == '-') return invalid;
    for (value) |byte| {
        if (!isAllowedHostByte(byte)) return invalid;
    }
}

fn isAllowedHostByte(byte: u8) bool {
    if (std.ascii.isAlphanumeric(byte)) return true;
    return switch (byte) {
        '.', '-', '_', '@', ':', '[', ']', '%', '+' => true,
        else => false,
    };
}

fn validateJumpHost(value: []const u8) ValidateError!void {
    if (value.len == 0 or value.len > max_jump_bytes) return error.InvalidJumpHost;
    var parts = std.mem.splitScalar(u8, value, ',');
    var any = false;
    while (parts.next()) |part| {
        any = true;
        validateDestination(part, error.InvalidJumpHost) catch return error.InvalidJumpHost;
    }
    if (!any) return error.InvalidJumpHost;
}

const testing = std.testing;

test {
    if (platform.has_ssh_process) _ = @import("ssh-test.zig");
}

test "open is unsupported without an ssh process" {
    if (platform.has_ssh_process) return error.SkipZigTest;
    try testing.expectError(error.InvalidDestination, open(testing.allocator, .{ .destination = "-oProxyCommand=id" }));
    try testing.expectError(error.Unsupported, open(testing.allocator, .{ .destination = "guest@example.test" }));
}

test "hostile destination bytes are rejected before a process starts" {
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = "" }));
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = "-oProxyCommand=id" }));
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = "host\nname" }));
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = "host name" }));
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = "host;rm -rf /" }));
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = "host/path" }));
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = "h\x00st" }));
    var long: [max_host_bytes + 1]u8 = @splat('a');
    try testing.expectError(error.InvalidDestination, validate(.{ .destination = &long }));
}

test "jump hosts are validated as a comma-separated destination list" {
    try testing.expectError(error.InvalidJumpHost, validate(.{ .destination = "ok.example", .jump_host = "" }));
    try testing.expectError(error.InvalidJumpHost, validate(.{ .destination = "ok.example", .jump_host = "-oProxyCommand=id" }));
    try testing.expectError(error.InvalidJumpHost, validate(.{ .destination = "ok.example", .jump_host = "good.example,,bad.example" }));
    try validate(.{ .destination = "ok.example", .jump_host = "user@a.example,user@b.example:2222" });
}
