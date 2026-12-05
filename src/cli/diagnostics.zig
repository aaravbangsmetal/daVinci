//! A local diagnostic archive that a person reviews before sharing.
//!
//! Everything here is produced on this Mac and written only to the path the
//! caller names. There is no upload. The archive holds the release identity,
//! the OS, a redacted `config.toml`, the daemon's bounded status file and the
//! last lines of its structured log. The log redaction keeps only the typed
//! fields the daemon writes, so terminal contents, input, environment values
//! and tokens cannot reach the archive even if a file was edited by hand.
//!
//! Every read and every member has a byte budget. The whole archive is bounded
//! by `Limits.archive`, and a `.sha256` sidecar records its checksum.

const std = @import("std");
const version_options = @import("version_options");

pub const Limits = struct {
    /// Hard cap on the finished tar, including headers and padding.
    archive: usize = 512 * 1024,
    config: usize = 64 * 1024,
    status: usize = 16 * 1024,
    log: usize = 64 * 1024,
    logs_total: usize = 256 * 1024,
    entries: usize = 16,
};

pub const LogSource = struct {
    name: []const u8,
    bytes: []const u8,
};

pub const Sources = struct {
    version: []const u8 = version_options.version,
    build: []const u8 = version_options.build,
    os: []const u8,
    daemon_status_present: bool = false,
    config: ?[]const u8 = null,
    status: ?[]const u8 = null,
    logs: []const LogSource = &.{},
};

pub const WriteOptions = struct {
    path: []const u8,
    /// Tests set this; the CLI reads `$DAVINCI_STATE_DIR` or `$HOME`.
    state_dir: ?[]const u8 = null,
    limits: Limits = .{},
};

pub const Result = struct {
    bytes: usize,
    checksum: [64]u8,
};

const known_config_keys = [_][]const u8{
    "appearance",
    "window.restoreFrames",
    "terminal.font.family",
    "terminal.font.size",
    "history.save",
};

const max_log_line = 1024;

/// Builds the archive in memory. `Sources` borrows every slice; the returned
/// bytes are owned by the caller.
pub fn build(allocator: std.mem.Allocator, sources: Sources, limits: Limits) ![]u8 {
    var archive = try std.Io.Writer.Allocating.initCapacity(allocator, 4096);
    defer archive.deinit();

    var tar: std.tar.Writer = .{ .underlying_writer = &archive.writer };
    var entries: usize = 0;

    var summary_buffer: [512]u8 = undefined;
    const summary = try std.fmt.bufPrint(&summary_buffer,
        \\daVinci diagnostics
        \\version: {s}
        \\build: {s}
        \\os: {s}
        \\daemon status: {s}
        \\
        \\This archive stays on this Mac until you choose to share it.
        \\Review every member before attaching it to a report.
        \\
    , .{
        sources.version,
        sources.build,
        sources.os,
        if (sources.daemon_status_present) "present" else "absent",
    });
    try addMember(&tar, &archive, "diagnostics.txt", summary, &entries, limits);

    if (sources.config) |config| {
        const redacted = try redactConfig(allocator, config, limits.config);
        defer allocator.free(redacted);
        try addMember(&tar, &archive, "config.toml", redacted, &entries, limits);
    }

    if (sources.status) |status| {
        const sanitized = try sanitizeStatus(allocator, status, limits.status);
        defer allocator.free(sanitized);
        try addMember(&tar, &archive, "daemon-status.json", sanitized, &entries, limits);
    } else {
        try addMember(&tar, &archive, "daemon-status.json", "{\"present\":false}\n", &entries, limits);
    }

    var log_budget = limits.logs_total;
    for (sources.logs) |log| {
        if (log_budget == 0) break;
        const per_file = @min(limits.log, log_budget);
        const sanitized = try sanitizeLog(allocator, log.bytes, per_file);
        defer allocator.free(sanitized);
        if (sanitized.len == 0) continue;
        log_budget -= @min(log_budget, sanitized.len);

        const name = try std.fmt.allocPrint(allocator, "logs/{s}", .{log.name});
        defer allocator.free(name);
        try addMember(&tar, &archive, name, sanitized, &entries, limits);
    }

    // The allocating writer can only fail on OOM, but it reports that as
    // WriteFailed through the writer interface. Map it back so the allocation
    // test sees the real failure and callers can tell it apart from an I/O
    // error while writing the finished archive.
    tar.finishPedantically() catch return error.OutOfMemory;

    const bytes = try archive.toOwnedSlice();
    if (bytes.len > limits.archive) {
        allocator.free(bytes);
        return error.ArchiveTooLarge;
    }
    return bytes;
}

fn addMember(
    tar: *std.tar.Writer,
    archive: *std.Io.Writer.Allocating,
    name: []const u8,
    contents: []const u8,
    entries: *usize,
    limits: Limits,
) !void {
    if (entries.* >= limits.entries) return;
    // Leave room for this member's header and padding plus the two finishing
    // zero blocks. The pre-check keeps every member under the archive cap
    // without needing to rewrite a partially written tar.
    const used = archive.written().len;
    const over = 1024 + (512 - (contents.len % 512)) % 512 + 1024;
    if (used + contents.len + over > limits.archive) return;
    tar.writeFileBytes(name, contents, .{ .mode = 0o600, .mtime = 0 }) catch |failure| switch (failure) {
        error.WriteFailed => return error.OutOfMemory,
        else => return failure,
    };
    entries.* += 1;
}

/// Removes comments and unknown settings. Known keys keep their value with an
/// inline comment stripped. A comment or an unknown key could carry anything a
/// person pasted, so neither reaches the archive.
pub fn redactConfig(allocator: std.mem.Allocator, input: []const u8, max_bytes: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    const header = "# config.toml redacted for diagnostics: comments and unknown keys removed\n";
    if (max_bytes >= header.len) try out.appendSlice(allocator, header);

    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |raw| {
        if (out.items.len >= max_bytes) break;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..equals], " \t");
        if (key.len == 0) continue;

        if (!isKnownConfigKey(key)) {
            const redacted = "# redacted: unknown setting\n";
            if (out.items.len + redacted.len <= max_bytes) try out.appendSlice(allocator, redacted);
            continue;
        }

        const value = stripInlineComment(std.mem.trim(u8, line[equals + 1 ..], " \t"));
        if (out.items.len + key.len + value.len + 4 > max_bytes) break;
        try out.appendSlice(allocator, key);
        try out.appendSlice(allocator, " = ");
        try out.appendSlice(allocator, value);
        try out.append(allocator, '\n');
    }

    return out.toOwnedSlice(allocator);
}

fn isKnownConfigKey(key: []const u8) bool {
    for (known_config_keys) |known| {
        if (std.mem.eql(u8, key, known)) return true;
    }
    return false;
}

fn stripInlineComment(value: []const u8) []const u8 {
    var in_quote = false;
    var escaped = false;
    for (value, 0..) |byte, index| {
        if (escaped) {
            escaped = false;
            continue;
        }
        switch (byte) {
            '\\' => if (in_quote) {
                escaped = true;
            },
            '"' => in_quote = !in_quote,
            '#' => if (!in_quote) return std.mem.trim(u8, value[0..index], " \t"),
            else => {},
        }
    }
    return value;
}

/// Writes only the fields the daemon logger can produce. Numbers and booleans
/// survive; strings survive only for `level`, `event` and `phase`, and the
/// name and value must match a small alphabet. Any other string is dropped.
pub fn sanitizeLog(allocator: std.mem.Allocator, input: []const u8, max_bytes: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| {
        if (out.items.len >= max_bytes) break;
        if (line.len == 0 or line.len > max_log_line * 4) continue;

        const parsed = std.json.parseFromSlice(std.json.Value, arena.allocator(), line, .{
            .parse_numbers = false,
        }) catch |failure| switch (failure) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        };
        const object = switch (parsed.value) {
            .object => |object| object,
            else => continue,
        };

        var member: std.ArrayList(u8) = .empty;
        defer member.deinit(allocator);
        try member.append(allocator, '{');
        var first = true;
        var iterator = object.iterator();
        while (iterator.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!safeName(key)) continue;
            const value = entry.value_ptr.*;
            switch (value) {
                .number_string => |token| try appendMember(allocator, &member, &first, key, token, false),
                .integer => |number| {
                    var buffer: [32]u8 = undefined;
                    const token = std.fmt.bufPrint(&buffer, "{d}", .{number}) catch continue;
                    try appendMember(allocator, &member, &first, key, token, false);
                },
                .float => |number| {
                    var buffer: [64]u8 = undefined;
                    const token = std.fmt.bufPrint(&buffer, "{d}", .{number}) catch continue;
                    try appendMember(allocator, &member, &first, key, token, false);
                },
                .bool => |flag| try appendMember(
                    allocator,
                    &member,
                    &first,
                    key,
                    if (flag) "true" else "false",
                    false,
                ),
                .string => |text| {
                    if (std.mem.eql(u8, key, "level")) {
                        if (!isLogLevel(text)) continue;
                    } else if (std.mem.eql(u8, key, "event") or std.mem.eql(u8, key, "phase")) {
                        if (!safeName(text)) continue;
                    } else continue;
                    try appendMember(allocator, &member, &first, key, text, true);
                },
                else => continue,
            }
        }
        try member.append(allocator, '}');
        try member.append(allocator, '\n');

        if (out.items.len + member.items.len > max_bytes) break;
        try out.appendSlice(allocator, member.items);
        _ = arena.reset(.retain_capacity);
    }

    return out.toOwnedSlice(allocator);
}

fn appendMember(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    first: *bool,
    key: []const u8,
    value: []const u8,
    quoted: bool,
) !void {
    if (!first.*) try out.append(allocator, ',');
    first.* = false;
    try out.append(allocator, '"');
    try out.appendSlice(allocator, key);
    try out.appendSlice(allocator, "\":");
    if (quoted) try out.append(allocator, '"');
    try out.appendSlice(allocator, value);
    if (quoted) try out.append(allocator, '"');
}

fn isLogLevel(text: []const u8) bool {
    return std.mem.eql(u8, text, "debug") or std.mem.eql(u8, text, "info") or
        std.mem.eql(u8, text, "warn") or std.mem.eql(u8, text, "error");
}

fn isHex32(text: []const u8) bool {
    if (text.len != 32) return false;
    for (text) |byte| {
        if (!std.ascii.isHex(byte)) return false;
    }
    return true;
}

fn safeName(text: []const u8) bool {
    if (text.len == 0 or text.len > 64) return false;
    for (text) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-' and byte != '.') return false;
    }
    return true;
}

/// Keeps the daemon's documented status fields and drops anything else.
pub fn sanitizeStatus(allocator: std.mem.Allocator, input: []const u8, max_bytes: usize) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const parsed = std.json.parseFromSlice(std.json.Value, arena.allocator(), input, .{
        .parse_numbers = false,
    }) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return allocator.dupe(u8, "{\"readable\":false}\n"),
    };
    const object = switch (parsed.value) {
        .object => |object| object,
        else => return allocator.dupe(u8, "{\"readable\":false}\n"),
    };

    const field_names = [_][]const u8{
        "daemon_id",
        "pid",
        "started_wall_ms",
        "started_mono_ms",
        "crash_recovered",
        "phase",
        "clients",
        "panes",
        "log_failures",
    };

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '{');
    var first = true;
    for (field_names) |name| {
        const value = object.get(name) orelse continue;
        var buffer: [96]u8 = undefined;
        const text: []const u8 = switch (value) {
            .number_string => |token| token,
            .integer => |number| std.fmt.bufPrint(&buffer, "{d}", .{number}) catch continue,
            .bool => |flag| if (flag) "true" else "false",
            .string => |text| blk: {
                if (std.mem.eql(u8, name, "daemon_id")) {
                    if (!isHex32(text)) continue;
                } else if (std.mem.eql(u8, name, "phase")) {
                    if (!safeName(text)) continue;
                } else continue;
                break :blk text;
            },
            else => continue,
        };
        const quoted = std.meta.activeTag(value) == .string;
        if (out.items.len + name.len + text.len + 8 > max_bytes) break;
        if (!first) try out.append(allocator, ',');
        first = false;
        try out.append(allocator, '"');
        try out.appendSlice(allocator, name);
        try out.appendSlice(allocator, "\":");
        if (quoted) try out.append(allocator, '"');
        try out.appendSlice(allocator, text);
        if (quoted) try out.append(allocator, '"');
    }
    try out.append(allocator, '}');
    try out.append(allocator, '\n');
    if (out.items.len > max_bytes) {
        out.deinit(allocator);
        return allocator.dupe(u8, "{\"readable\":false}\n");
    }
    return out.toOwnedSlice(allocator);
}

pub fn write(
    allocator: std.mem.Allocator,
    io: std.Io,
    options: WriteOptions,
) !Result {
    const own_state = if (options.state_dir) |dir|
        try allocator.dupe(u8, dir)
    else
        try stateDir(allocator);
    defer allocator.free(own_state);

    const config_path = try std.fs.path.join(allocator, &.{ own_state, "config.toml" });
    defer allocator.free(config_path);
    const status_path = try std.fs.path.join(allocator, &.{ own_state, "davincid.status.json" });
    defer allocator.free(status_path);

    const config = try readTail(allocator, io, config_path, options.limits.config);
    defer if (config) |bytes| allocator.free(bytes);
    const status = try readTail(allocator, io, status_path, options.limits.status);
    defer if (status) |bytes| allocator.free(bytes);

    var logs: std.ArrayList(LogSource) = .empty;
    defer {
        for (logs.items) |log| allocator.free(log.bytes);
        logs.deinit(allocator);
    }
    const log_names = [_][]const u8{
        "davincid.log",
        "davincid.log.1",
        "davincid.log.2",
        "davincid.log.3",
        "davincid.log.4",
    };
    for (log_names) |name| {
        if (logs.items.len + 1 >= options.limits.entries) break;
        const path = try std.fs.path.join(allocator, &.{ own_state, name });
        defer allocator.free(path);
        const bytes = try readTail(allocator, io, path, options.limits.log) orelse continue;
        try logs.append(allocator, .{ .name = name, .bytes = bytes });
    }

    var os_buffer: [256]u8 = undefined;
    const os = osDescription(&os_buffer);

    const archive = try build(allocator, .{
        .os = os,
        .daemon_status_present = status != null,
        .config = config,
        .status = status,
        .logs = logs.items,
    }, options.limits);
    defer allocator.free(archive);

    try writeFile(io, options.path, archive);

    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(archive, &digest, .{});
    const checksum = std.fmt.bytesToHex(digest, .lower);

    const checksum_path = try std.fmt.allocPrint(allocator, "{s}.sha256", .{options.path});
    defer allocator.free(checksum_path);
    const line = try std.fmt.allocPrint(allocator, "{s}  {s}\n", .{
        &checksum,
        std.fs.path.basename(options.path),
    });
    defer allocator.free(line);
    try writeFile(io, checksum_path, line);

    return .{ .bytes = archive.len, .checksum = checksum };
}

pub const Options = struct {
    path: ?[]const u8 = null,
    json: bool = false,
    state_dir: ?[]const u8 = null,
};

pub fn run(
    allocator: std.mem.Allocator,
    io: std.Io,
    options: Options,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) u8 {
    const path = if (options.path) |given|
        allocator.dupe(u8, given) catch {
            err.print("davinci: out of memory\n", .{}) catch {};
            return 1;
        }
    else
        defaultPath(allocator, io) catch {
            err.print("davinci: out of memory\n", .{}) catch {};
            return 1;
        };
    defer allocator.free(path);

    const result = write(allocator, io, .{
        .path = path,
        .state_dir = options.state_dir,
    }) catch |failure| {
        err.print("davinci: cannot write the diagnostic bundle: {s}\n", .{@errorName(failure)}) catch {};
        return 1;
    };

    if (options.json) {
        out.print("{{\"path\":\"{s}\",\"sha256\":\"{s}\",\"bytes\":{d}}}\n", .{
            path,
            &result.checksum,
            result.bytes,
        }) catch {};
    } else {
        out.print("diagnostic bundle: {s}\n", .{path}) catch {};
        out.print("sha256: {s}\n", .{&result.checksum}) catch {};
    }
    return 0;
}

fn defaultPath(allocator: std.mem.Allocator, io: std.Io) ![]u8 {
    const seconds = std.Io.Clock.real.now(io).toSeconds();
    return std.fmt.allocPrint(allocator, "davinci-diagnostics-{d}.tar", .{seconds});
}

fn stateDir(allocator: std.mem.Allocator) ![]u8 {
    if (std.c.getenv("DAVINCI_STATE_DIR")) |value| {
        const text = std.mem.span(value);
        if (text.len != 0) return allocator.dupe(u8, text);
    }
    const home = std.c.getenv("HOME") orelse return error.NoHome;
    return std.fs.path.join(allocator, &.{ std.mem.span(home), "Library", "Application Support", "daVinci" });
}

/// Reads at most `max_bytes` from the end of a file. A missing file is `null`;
/// the caller decides whether that is worth reporting.
fn readTail(allocator: std.mem.Allocator, io: std.Io, path: []const u8, max_bytes: usize) !?[]u8 {
    const file = openPath(io, path, .{}) catch |failure| switch (failure) {
        error.FileNotFound, error.NotDir => return null,
        else => return failure,
    };
    defer file.close(io);

    const stat = try file.stat(io);
    if (stat.kind != .file) return null;
    const length: usize = @intCast(@min(stat.size, max_bytes));
    if (length == 0) return try allocator.dupe(u8, "");
    const buffer = try allocator.alloc(u8, length);
    errdefer allocator.free(buffer);
    const offset: u64 = @intCast(stat.size - length);
    const read = try file.readPositionalAll(io, buffer, offset);
    if (read == 0) {
        allocator.free(buffer);
        return null;
    }
    if (read == buffer.len) return buffer;
    return try allocator.realloc(buffer, read);
}

fn openPath(io: std.Io, path: []const u8, options: std.Io.Dir.OpenFileOptions) std.Io.File.OpenError!std.Io.File {
    if (std.fs.path.isAbsolute(path)) return std.Io.Dir.openFileAbsolute(io, path, options);
    return std.Io.Dir.cwd().openFile(io, path, options);
}

fn writeFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    const file = if (std.fs.path.isAbsolute(path))
        try std.Io.Dir.createFileAbsolute(io, path, .{
            .truncate = true,
            .permissions = std.Io.File.Permissions.fromMode(0o600),
        })
    else
        try std.Io.Dir.cwd().createFile(io, path, .{
            .truncate = true,
            .permissions = std.Io.File.Permissions.fromMode(0o600),
        });
    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var writer = file.writerStreaming(io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

fn osDescription(buffer: *[256]u8) []const u8 {
    const uts = std.posix.uname();
    return std.fmt.bufPrint(buffer, "{s} {s} ({s})", .{
        std.mem.sliceTo(&uts.sysname, 0),
        std.mem.sliceTo(&uts.release, 0),
        std.mem.sliceTo(&uts.machine, 0),
    }) catch "unknown";
}

const testing = std.testing;

test "config redaction drops comments and unknown keys" {
    const config =
        \\# api_token = hunter2
        \\appearance = "dark" # my private note
        \\api_token = "sk-live-secret"
        \\terminal.font.size = 15
    ;
    const redacted = try redactConfig(testing.allocator, config, 1024);
    defer testing.allocator.free(redacted);

    try testing.expect(std.mem.indexOf(u8, redacted, "hunter2") == null);
    try testing.expect(std.mem.indexOf(u8, redacted, "sk-live-secret") == null);
    try testing.expect(std.mem.indexOf(u8, redacted, "private note") == null);
    try testing.expect(std.mem.indexOf(u8, redacted, "appearance = \"dark\"") != null);
    try testing.expect(std.mem.indexOf(u8, redacted, "terminal.font.size = 15") != null);
}

test "config redaction respects its byte budget" {
    const config = "appearance = \"dark\"\nterminal.font.family = \"Example Mono\"\n";
    const redacted = try redactConfig(testing.allocator, config, 40);
    defer testing.allocator.free(redacted);
    try testing.expect(redacted.len <= 40);
}

test "log redaction keeps typed fields and drops content" {
    const log =
        \\{"ts":1,"mono":2,"level":"info","event":"attach.start","pid":3,"panes":4,"note":"secret output"}
        \\not json at all secret
        \\{"ts":9,"mono":9,"level":"debug","event":"pane.resize","cols":80,"rows":24}
    ;
    const sanitized = try sanitizeLog(testing.allocator, log, 4096);
    defer testing.allocator.free(sanitized);

    try testing.expect(std.mem.indexOf(u8, sanitized, "attach.start") != null);
    try testing.expect(std.mem.indexOf(u8, sanitized, "\"panes\":4") != null);
    try testing.expect(std.mem.indexOf(u8, sanitized, "pane.resize") != null);
    try testing.expect(std.mem.indexOf(u8, sanitized, "secret") == null);
    try testing.expect(std.mem.indexOf(u8, sanitized, "not json") == null);
}

test "log redaction respects its byte budget" {
    const log =
        \\{"ts":1,"level":"info","event":"attach.start","pid":1}
        \\{"ts":2,"level":"info","event":"attach.start","pid":2}
    ;
    const sanitized = try sanitizeLog(testing.allocator, log, 40);
    defer testing.allocator.free(sanitized);
    try testing.expect(sanitized.len <= 40);
}

test "status redaction keeps only the documented fields" {
    const status =
        \\{"daemon_id":"0123456789abcdeffedcba9876543210","pid":42,"phase":"running","panes":3,"token":"secret"}
    ;
    const sanitized = try sanitizeStatus(testing.allocator, status, 4096);
    defer testing.allocator.free(sanitized);
    try testing.expect(std.mem.indexOf(u8, sanitized, "0123456789abcdeffedcba9876543210") != null);
    try testing.expect(std.mem.indexOf(u8, sanitized, "\"panes\":3") != null);
    try testing.expect(std.mem.indexOf(u8, sanitized, "secret") == null);
}

test "archive stays bounded and keeps the release identity" {
    const logs = [_]LogSource{
        .{ .name = "davincid.log", .bytes = "{\"ts\":1,\"level\":\"info\",\"event\":\"a\",\"pid\":1}\n" },
        .{ .name = "davincid.log.1", .bytes = "{\"ts\":2,\"level\":\"info\",\"event\":\"b\",\"pid\":2}\n" },
        .{ .name = "davincid.log.2", .bytes = "{\"ts\":3,\"level\":\"info\",\"event\":\"c\",\"pid\":3}\n" },
        .{ .name = "davincid.log.3", .bytes = "{\"ts\":4,\"level\":\"info\",\"event\":\"d\",\"pid\":4}\n" },
    };
    const bytes = try build(testing.allocator, .{
        .version = "9.9.9",
        .build = "77",
        .os = "Darwin test",
        .daemon_status_present = true,
        .config = "appearance = \"dark\"\n",
        .status = "{\"pid\":1}",
        .logs = &logs,
    }, .{ .archive = 4096, .entries = 3 });
    defer testing.allocator.free(bytes);

    try testing.expect(bytes.len <= 4096);
    try testing.expect(std.mem.indexOf(u8, bytes, "9.9.9") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, "logs/davincid.log.2") == null);
}

test "write is bounded and its sidecar matches the archive" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.toml",
        .data = "# secret hunter2\nappearance = \"dark\"\n",
    });
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "davincid.status.json",
        .data = "{\"pid\":7,\"phase\":\"running\"}",
    });
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "davincid.log",
        .data = "{\"ts\":1,\"level\":\"info\",\"event\":\"attach.start\",\"pid\":7}\n",
    });

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &path_buffer);
    const dir = path_buffer[0..length];
    const archive_path = try std.fs.path.join(testing.allocator, &.{ dir, "bundle.tar" });
    defer testing.allocator.free(archive_path);

    const result = try write(testing.allocator, testing.io, .{
        .path = archive_path,
        .state_dir = dir,
        .limits = .{ .archive = 64 * 1024 },
    });

    const archive = try tmp.dir.readFileAlloc(testing.io, "bundle.tar", testing.allocator, .limited(64 * 1024));
    defer testing.allocator.free(archive);
    try testing.expectEqual(archive.len, result.bytes);
    try testing.expect(std.mem.indexOf(u8, archive, "hunter2") == null);

    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(archive, &digest, .{});
    const expected = std.fmt.bytesToHex(digest, .lower);
    var sidecar: [128]u8 = undefined;
    const sidecar_bytes = try tmp.dir.readFile(testing.io, "bundle.tar.sha256", &sidecar);
    try testing.expect(std.mem.startsWith(u8, sidecar_bytes, &expected));
}

fn buildProbe(allocator: std.mem.Allocator) !void {
    const logs = [_]LogSource{
        .{ .name = "davincid.log", .bytes = "{\"ts\":1,\"level\":\"info\",\"event\":\"attach.start\",\"pid\":1}\n" },
    };
    const bytes = try build(allocator, .{
        .version = "1.0.0",
        .build = "1",
        .os = "Darwin test",
        .daemon_status_present = true,
        .config = "appearance = \"dark\"\napi_token = \"secret\"\n",
        .status = "{\"pid\":1,\"phase\":\"running\"}",
        .logs = &logs,
    }, .{});
    allocator.free(bytes);
}

test "diagnostic archive frees memory at every allocation" {
    try testing.checkAllAllocationFailures(testing.allocator, buildProbe, .{});
}
