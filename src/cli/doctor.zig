//! `davinci doctor`: check the installed app's privacy identity.
//!
//! macOS attributes a privacy prompt to the signed app bundle, so the bundle
//! identifier, display name, usage descriptions and signature are what a
//! person sees. The command is read-only and never connects to the daemon.

const std = @import("std");
const diagnostics = @import("diagnostics.zig");

pub const exit_ok: u8 = 0;
pub const exit_error: u8 = 1;

pub const Options = struct {
    app: ?[]const u8 = null,
    diagnostic_bundle: bool = false,
    bundle_path: ?[]const u8 = null,
    json: bool = false,
};

pub const Status = enum { ok, warning, failure, skipped };

pub const Check = struct {
    name: []const u8,
    status: Status,
    detail: []u8,
};

pub const Report = struct {
    allocator: std.mem.Allocator,
    bundle: ?[]u8 = null,
    checks: std.ArrayList(Check) = .empty,

    pub fn deinit(self: *Report) void {
        if (self.bundle) |bundle| self.allocator.free(bundle);
        for (self.checks.items) |check| self.allocator.free(check.detail);
        self.checks.deinit(self.allocator);
    }

    pub fn passed(self: *const Report) bool {
        for (self.checks.items) |check| {
            if (check.status == .failure) return false;
        }
        return true;
    }

    fn add(self: *Report, comptime name: []const u8, status: Status, comptime format: []const u8, values: anytype) !void {
        const detail = try std.fmt.allocPrint(self.allocator, format, values);
        errdefer self.allocator.free(detail);
        try self.checks.append(self.allocator, .{ .name = name, .status = status, .detail = detail });
    }
};

pub const release_bundle_id = "com.davinci.app";

/// Every capability the app can show a macOS privacy prompt for. Location is
/// absent on purpose: WebKit has no public per-site geolocation callback, so a
/// location grant would imply a permission the app cannot honour.
pub const usage_keys = [_][]const u8{
    "NSCameraUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSDesktopFolderUsageDescription",
    "NSDocumentsFolderUsageDescription",
    "NSDownloadsFolderUsageDescription",
    "NSRemovableVolumesUsageDescription",
    "NSNetworkVolumesUsageDescription",
    "NSLocalNetworkUsageDescription",
};

pub const location_keys = [_][]const u8{
    "NSLocationUsageDescription",
    "NSLocationWhenInUseUsageDescription",
    "NSLocationAlwaysAndWhenInUseUsageDescription",
    "NSLocationAlwaysUsageDescription",
};

pub const Signature = struct {
    verified: bool = false,
    identifier: []const u8 = "",
    has_developer_id: bool = false,
    team: []const u8 = "",
    ad_hoc: bool = false,
    error_detail: []const u8 = "",
};

pub const LaunchAgent = struct {
    label: []const u8 = "",
    bundle_program: []const u8 = "",
    process_type: []const u8 = "",
    associated_bundle_ids: []const []const u8 = &.{},
    has_keep_alive: bool = false,
};

pub const Facts = struct {
    bundle: []const u8,
    info: std.json.ObjectMap,
    signature: Signature,
    /// `null` means the bundle has no LaunchAgents directory or no plist in it.
    launch_agent: ?LaunchAgent = null,
    launch_agent_error: ?[]const u8 = null,
};

pub fn evaluate(allocator: std.mem.Allocator, facts: *const Facts) !Report {
    var report: Report = .{ .allocator = allocator };
    errdefer report.deinit();
    report.bundle = try allocator.dupe(u8, facts.bundle);

    const bundle_id = stringField(facts.info, "CFBundleIdentifier") orelse "";
    const is_dev = std.mem.endsWith(u8, bundle_id, ".dev");

    try addIdentity(&report, facts.info, bundle_id, is_dev);
    try addUsage(&report, facts.info);
    try addSignature(&report, facts.signature, bundle_id, is_dev);
    try addLaunchAgent(&report, facts, is_dev);
    try addLocation(&report, facts.info);

    return report;
}

fn addIdentity(report: *Report, info: std.json.ObjectMap, bundle_id: []const u8, is_dev: bool) !void {
    if (bundle_id.len == 0) {
        return report.add("identity", .failure, "CFBundleIdentifier is missing", .{});
    }
    if (!std.mem.eql(u8, bundle_id, release_bundle_id) and
        !std.mem.startsWith(u8, bundle_id, release_bundle_id ++ "."))
    {
        return report.add("identity", .failure, "bundle identifier {s} is not under {s}", .{ bundle_id, release_bundle_id });
    }

    const display_name = stringField(info, "CFBundleDisplayName") orelse "";
    const expected_name = if (is_dev) "daVinci Dev" else "daVinci";
    if (!std.mem.eql(u8, display_name, expected_name)) {
        return report.add(
            "identity",
            .failure,
            "prompt name is \"{s}\", expected \"{s}\"",
            .{ display_name, expected_name },
        );
    }

    const executable = stringField(info, "CFBundleExecutable") orelse "";
    if (executable.len == 0) {
        return report.add("identity", .failure, "CFBundleExecutable is missing", .{});
    }
    const version = stringField(info, "CFBundleShortVersionString") orelse "";
    if (version.len == 0) {
        return report.add("identity", .failure, "CFBundleShortVersionString is missing", .{});
    }

    try report.add("identity", .ok, "{s} ({s}) {s}", .{ bundle_id, display_name, version });
}

fn addUsage(report: *Report, info: std.json.ObjectMap) !void {
    var missing: std.ArrayList(u8) = .empty;
    defer missing.deinit(report.allocator);
    var missing_count: usize = 0;

    for (usage_keys) |key| {
        const value = stringField(info, key) orelse {
            if (missing_count != 0) try missing.appendSlice(report.allocator, ", ");
            try missing.appendSlice(report.allocator, key);
            missing_count += 1;
            continue;
        };
        if (std.mem.trim(u8, value, " \t\r\n").len == 0) {
            if (missing_count != 0) try missing.appendSlice(report.allocator, ", ");
            try missing.appendSlice(report.allocator, key);
            missing_count += 1;
        }
    }

    if (missing_count != 0) {
        return report.add("usage", .failure, "missing or empty: {s}", .{missing.items});
    }
    try report.add("usage", .ok, "camera, microphone, folders and local network descriptions are present", .{});
}

fn addSignature(report: *Report, signature: Signature, bundle_id: []const u8, is_dev: bool) !void {
    if (!signature.verified) {
        const detail = if (signature.error_detail.len != 0) signature.error_detail else "codesign could not verify the bundle";
        return report.add("signature", .failure, "{s}", .{detail});
    }
    if (signature.identifier.len != 0 and !std.mem.eql(u8, signature.identifier, bundle_id)) {
        return report.add(
            "signature",
            .failure,
            "signature identifier {s} does not match {s}",
            .{ signature.identifier, bundle_id },
        );
    }

    if (is_dev) {
        if (signature.ad_hoc) {
            return report.add(
                "signature",
                .warning,
                "ad-hoc signature; a development rebuild changes the prompt identity",
                .{},
            );
        }
        if (!signature.has_developer_id) {
            return report.add("signature", .warning, "not signed with a Developer ID certificate", .{});
        }
        return report.add("signature", .ok, "Developer ID signature ({s})", .{signature.team});
    }

    if (!signature.has_developer_id) {
        return report.add("signature", .failure, "a release bundle needs a Developer ID Application signature", .{});
    }
    if (signature.team.len == 0 or std.mem.eql(u8, signature.team, "not set")) {
        return report.add("signature", .failure, "Developer ID signature has no team identifier", .{});
    }
    try report.add("signature", .ok, "Developer ID signature ({s})", .{signature.team});
}

fn addLaunchAgent(report: *Report, facts: *const Facts, is_dev: bool) !void {
    if (facts.launch_agent_error) |detail| {
        return report.add("launch-agent", .failure, "{s}", .{detail});
    }
    const agent = facts.launch_agent orelse {
        if (is_dev) {
            return report.add(
                "launch-agent",
                .warning,
                "no bundled LaunchAgent; the development app starts the daemon directly",
                .{},
            );
        }
        return report.add("launch-agent", .failure, "the release bundle has no LaunchAgent plist", .{});
    };

    if (agent.label.len == 0) {
        return report.add("launch-agent", .failure, "LaunchAgent Label is missing", .{});
    }
    if (agent.bundle_program.len == 0) {
        return report.add("launch-agent", .failure, "LaunchAgent BundleProgram is missing", .{});
    }
    if (!std.mem.eql(u8, agent.process_type, "Interactive")) {
        return report.add(
            "launch-agent",
            .warning,
            "ProcessType is \"{s}\", expected Interactive",
            .{agent.process_type},
        );
    }
    if (agent.associated_bundle_ids.len == 0) {
        return report.add(
            "launch-agent",
            .warning,
            "AssociatedBundleIdentifiers is missing; the daemon may warn under its own name",
            .{},
        );
    }
    if (!agent.has_keep_alive) {
        return report.add(
            "launch-agent",
            .warning,
            "KeepAlive is missing; a crashed daemon would not restart",
            .{},
        );
    }
    try report.add("launch-agent", .ok, "{s} -> {s}", .{ agent.label, agent.bundle_program });
}

fn addLocation(report: *Report, info: std.json.ObjectMap) !void {
    for (location_keys) |key| {
        if (info.get(key) != null) {
            return report.add(
                "location",
                .warning,
                "{s} is declared but browser panes never grant location",
                .{key},
            );
        }
    }
    try report.add("location", .ok, "location stays unavailable and is not declared", .{});
}

pub fn run(
    allocator: std.mem.Allocator,
    io: std.Io,
    options: Options,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) u8 {
    if (options.diagnostic_bundle) {
        return diagnostics.run(allocator, io, .{
            .path = options.bundle_path,
            .json = options.json,
        }, out, err);
    }

    var report = collect(allocator, io, options.app) catch |failure| {
        err.print("davinci: doctor: {s}\n", .{@errorName(failure)}) catch {};
        return exit_error;
    };
    defer report.deinit();

    if (options.json) {
        writeJson(&report, out) catch {
            err.print("davinci: out of memory\n", .{}) catch {};
            return exit_error;
        };
    } else {
        writeHuman(&report, out);
    }
    return if (report.passed()) exit_ok else exit_error;
}

fn collect(allocator: std.mem.Allocator, io: std.Io, explicit: ?[]const u8) !Report {
    const bundle = try discoverBundle(allocator, io, explicit);
    defer allocator.free(bundle);

    // A bundle whose Info.plist cannot be read still produces one failure
    // report rather than an opaque command error, so the person sees the path.
    var report: Report = .{ .allocator = allocator };
    var report_owned = true;
    errdefer if (report_owned) report.deinit();
    report.bundle = try allocator.dupe(u8, bundle);

    const info_path = try std.fs.path.join(allocator, &.{ bundle, "Contents", "Info.plist" });
    defer allocator.free(info_path);

    const plist = readPlist(allocator, io, info_path) catch |failure| {
        try report.add("bundle", .failure, "cannot read {s}: {s}", .{ info_path, @errorName(failure) });
        return report;
    };
    defer plist.deinit();

    const info = switch (plist.value) {
        .object => |object| object,
        else => {
            try report.add("bundle", .failure, "{s} is not a property-list dictionary", .{info_path});
            return report;
        },
    };

    const signature = try readSignature(allocator, io, bundle);
    defer signature.deinit(allocator);

    var facts: Facts = .{
        .bundle = bundle,
        .info = info,
        .signature = signature.value,
    };
    try addLaunchAgentFacts(allocator, io, bundle, &facts);
    defer freeLaunchAgent(allocator, &facts);

    // The early-failure report is only a placeholder once a full report can be
    // built, so release it and hand ownership to `evaluate`.
    report_owned = false;
    report.deinit();
    return evaluate(allocator, &facts);
}

const SignatureResult = struct {
    value: Signature,
    text: []u8,
    /// Owns `value.error_detail` when codesign verification failed.
    error_text: ?[]u8 = null,

    fn deinit(self: SignatureResult, allocator: std.mem.Allocator) void {
        allocator.free(self.text);
        if (self.error_text) |text| allocator.free(text);
    }
};

fn readSignature(allocator: std.mem.Allocator, io: std.Io, bundle: []const u8) !SignatureResult {
    const verify = std.process.run(allocator, io, .{
        .argv = &.{ "/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", bundle },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    }) catch |failure| return .{
        .value = .{ .error_detail = @errorName(failure) },
        .text = try allocator.dupe(u8, ""),
    };
    defer allocator.free(verify.stdout);
    defer allocator.free(verify.stderr);

    const show = std.process.run(allocator, io, .{
        .argv = &.{ "/usr/bin/codesign", "-dv", "--verbose=4", bundle },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    }) catch |failure| return .{
        .value = .{ .error_detail = @errorName(failure) },
        .text = try allocator.dupe(u8, ""),
    };
    defer allocator.free(show.stdout);
    defer allocator.free(show.stderr);

    const combined = try std.mem.concat(allocator, u8, &.{ show.stdout, show.stderr });
    errdefer allocator.free(combined);

    var signature = parseSignature(combined);
    signature.verified = verify.term.success();
    var error_text: ?[]u8 = null;
    if (!signature.verified) {
        const detail = std.mem.trim(u8, verify.stderr, " \t\r\n");
        if (detail.len != 0) {
            // The verify output is freed when this function returns, so the
            // detail the report shows must own its own copy.
            const copy = try allocator.dupe(u8, detail);
            signature.error_detail = copy;
            error_text = copy;
        } else {
            signature.error_detail = "codesign verification failed";
        }
    }
    return .{ .value = signature, .text = combined, .error_text = error_text };
}

fn parseSignature(text: []const u8) Signature {
    var signature: Signature = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Identifier=")) {
            signature.identifier = std.mem.trim(u8, line["Identifier=".len..], " \t\r");
        } else if (std.mem.startsWith(u8, line, "Authority=")) {
            const authority = std.mem.trim(u8, line["Authority=".len..], " \t\r");
            if (std.mem.startsWith(u8, authority, "Developer ID Application:")) {
                signature.has_developer_id = true;
            }
        } else if (std.mem.startsWith(u8, line, "TeamIdentifier=")) {
            signature.team = std.mem.trim(u8, line["TeamIdentifier=".len..], " \t\r");
        } else if (std.mem.startsWith(u8, line, "Signature=")) {
            const kind = std.mem.trim(u8, line["Signature=".len..], " \t\r");
            signature.ad_hoc = std.mem.eql(u8, kind, "adhoc");
        }
    }
    return signature;
}

fn addLaunchAgentFacts(
    allocator: std.mem.Allocator,
    io: std.Io,
    bundle: []const u8,
    facts: *Facts,
) !void {
    const relative = "Contents/Library/LaunchAgents";
    const directory = std.fs.path.join(allocator, &.{ bundle, relative }) catch return;
    defer allocator.free(directory);

    var dir = std.Io.Dir.openDirAbsolute(io, directory, .{ .iterate = true }) catch |failure| switch (failure) {
        error.FileNotFound, error.NotDir => return,
        else => {
            facts.launch_agent_error = @errorName(failure);
            return;
        },
    };
    defer dir.close(io);

    var iterator = dir.iterate();
    while (iterator.next(io) catch |failure| {
        facts.launch_agent_error = @errorName(failure);
        return;
    }) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".plist")) continue;
        const path = std.fs.path.join(allocator, &.{ directory, entry.name }) catch return;
        defer allocator.free(path);

        const plist = readPlist(allocator, io, path) catch |failure| {
            facts.launch_agent_error = @errorName(failure);
            return;
        };
        defer plist.deinit();

        const object = switch (plist.value) {
            .object => |object| object,
            else => {
                facts.launch_agent_error = "LaunchAgent plist is not a dictionary";
                return;
            },
        };

        var associated: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (associated.items) |item| allocator.free(item);
            associated.deinit(allocator);
        }
        try readStringList(allocator, object, "AssociatedBundleIdentifiers", &associated);

        // The parsed plist is freed when this loop body ends, so the fields
        // the facts keep must be copies, not slices into it.
        const label = try allocator.dupe(u8, stringField(object, "Label") orelse "");
        errdefer allocator.free(label);
        const bundle_program = try allocator.dupe(u8, stringField(object, "BundleProgram") orelse "");
        errdefer allocator.free(bundle_program);
        const process_type = try allocator.dupe(u8, stringField(object, "ProcessType") orelse "");
        errdefer allocator.free(process_type);

        facts.launch_agent = .{
            .label = label,
            .bundle_program = bundle_program,
            .process_type = process_type,
            // Shrink to the exact length so the later free matches the allocation.
            .associated_bundle_ids = try associated.toOwnedSlice(allocator),
            .has_keep_alive = object.get("KeepAlive") != null,
        };
        facts.launch_agent_error = null;
        return;
    }
}

fn freeLaunchAgent(allocator: std.mem.Allocator, facts: *Facts) void {
    if (facts.launch_agent) |agent| {
        for (agent.associated_bundle_ids) |item| allocator.free(item);
        allocator.free(agent.associated_bundle_ids);
        allocator.free(agent.label);
        allocator.free(agent.bundle_program);
        allocator.free(agent.process_type);
    }
}

fn readStringList(
    allocator: std.mem.Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
    out: *std.ArrayList([]const u8),
) !void {
    const value = object.get(key) orelse return;
    switch (value) {
        .string => |text| {
            const copy = try allocator.dupe(u8, text);
            errdefer allocator.free(copy);
            try out.append(allocator, copy);
        },
        .array => |array| for (array.items) |item| {
            if (item == .string) {
                const copy = try allocator.dupe(u8, item.string);
                errdefer allocator.free(copy);
                try out.append(allocator, copy);
            }
        },
        else => {},
    }
}

fn readPlist(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !std.json.Parsed(std.json.Value) {
    const result = try std.process.run(allocator, io, .{
        .argv = &.{ "/usr/bin/plutil", "-convert", "json", "-o", "-", "--", path },
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    if (!result.term.success()) return error.InvalidPlist;
    // The process output is freed before this function returns, so the parser
    // must own every string rather than borrowing the input slice.
    return std.json.parseFromSlice(std.json.Value, allocator, result.stdout, .{
        .parse_numbers = false,
        .allocate = .alloc_always,
    });
}

fn discoverBundle(allocator: std.mem.Allocator, io: std.Io, explicit: ?[]const u8) ![]u8 {
    if (explicit) |path| {
        return absoluteDirectory(io, allocator, path) orelse error.BundleNotFound;
    }
    if (std.c.getenv("DAVINCI_APP_BUNDLE")) |value| {
        if (absoluteDirectory(io, allocator, std.mem.span(value))) |bundle| return bundle;
    }

    if (std.process.executablePathAlloc(io, allocator)) |executable| {
        defer allocator.free(executable);
        if (bundleFromExecutable(allocator, executable)) |bundle| return bundle;
        if (std.fs.path.dirname(executable)) |dir| {
            const candidate = try std.fs.path.join(allocator, &.{ dir, "..", "dev", "daVinci Dev.app" });
            defer allocator.free(candidate);
            if (absoluteDirectory(io, allocator, candidate)) |bundle| return bundle;
        }
    } else |_| {}

    var owned: std.ArrayList([]u8) = .empty;
    defer {
        for (owned.items) |path| allocator.free(path);
        owned.deinit(allocator);
    }
    if (std.c.getenv("HOME")) |value| {
        const home = std.mem.span(value);
        for ([_][]const u8{ "daVinci.app", "daVinci Dev.app" }) |name| {
            const path = try std.fs.path.join(allocator, &.{ home, "Applications", name });
            errdefer allocator.free(path);
            try owned.append(allocator, path);
        }
    }
    const candidates = [_][]const u8{
        "/Applications/daVinci.app",
        "zig-out/dev/daVinci Dev.app",
        "zig-out/dev/daVinci.app",
    };

    for (owned.items) |path| {
        if (absoluteDirectory(io, allocator, path)) |bundle| return bundle;
    }
    for (candidates) |path| {
        if (absoluteDirectory(io, allocator, path)) |bundle| return bundle;
    }
    return error.BundleNotFound;
}

/// Resolves a directory path against the working directory and follows it.
/// `null` means the path does not name a directory.
fn absoluteDirectory(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ?[]u8 {
    const resolved = std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator) catch return null;
    defer allocator.free(resolved);
    const stat = std.Io.Dir.cwd().statFile(io, resolved, .{}) catch return null;
    if (stat.kind != .directory) return null;
    // Return a plain slice so the caller frees exactly what was allocated.
    return allocator.dupe(u8, resolved) catch null;
}

fn bundleFromExecutable(allocator: std.mem.Allocator, executable: []const u8) ?[]u8 {
    const marker = ".app/Contents/";
    const index = std.mem.indexOf(u8, executable, marker) orelse return null;
    const end = index + ".app".len;
    return allocator.dupe(u8, executable[0..end]) catch null;
}

fn stringField(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    if (value != .string) return null;
    return value.string;
}

fn statusName(status: Status) []const u8 {
    return switch (status) {
        .ok => "ok",
        .warning => "warning",
        .failure => "failure",
        .skipped => "skipped",
    };
}

fn writeHuman(report: *const Report, out: *std.Io.Writer) void {
    if (report.bundle) |bundle| out.print("app: {s}\n", .{bundle}) catch {};
    for (report.checks.items) |check| {
        const marker = switch (check.status) {
            .ok => "ok",
            .warning => "warn",
            .failure => "FAIL",
            .skipped => "skip",
        };
        out.print("[{s}] {s}: {s}\n", .{ marker, check.name, check.detail }) catch {};
    }
    var failures: usize = 0;
    var warnings: usize = 0;
    for (report.checks.items) |check| switch (check.status) {
        .failure => failures += 1,
        .warning => warnings += 1,
        else => {},
    };
    out.print("doctor: {d} failure(s), {d} warning(s)\n", .{ failures, warnings }) catch {};
}

fn writeJson(report: *const Report, out: *std.Io.Writer) !void {
    const JsonCheck = struct { name: []const u8, status: []const u8, detail: []const u8 };
    const checks = try report.allocator.alloc(JsonCheck, report.checks.items.len);
    defer report.allocator.free(checks);
    for (report.checks.items, 0..) |check, index| {
        checks[index] = .{
            .name = check.name,
            .status = statusName(check.status),
            .detail = check.detail,
        };
    }
    const JsonReport = struct {
        ok: bool,
        bundle: []const u8,
        checks: []const JsonCheck,
    };
    const text = try std.json.Stringify.valueAlloc(report.allocator, JsonReport{
        .ok = report.passed(),
        .bundle = report.bundle orelse "",
        .checks = checks,
    }, .{});
    defer report.allocator.free(text);
    try out.writeAll(text);
    try out.writeAll("\n");
}

const testing = std.testing;

fn infoFrom(allocator: std.mem.Allocator, json: []const u8) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, allocator, json, .{ .parse_numbers = false });
}

fn validInfoJson(comptime extra: []const u8) []const u8 {
    return "{\"CFBundleIdentifier\":\"com.davinci.app\"," ++
        "\"CFBundleDisplayName\":\"daVinci\"," ++
        "\"CFBundleExecutable\":\"DaVinci\"," ++
        "\"CFBundleShortVersionString\":\"1.2.3\"," ++
        "\"NSCameraUsageDescription\":\"camera\"," ++
        "\"NSMicrophoneUsageDescription\":\"microphone\"," ++
        "\"NSDesktopFolderUsageDescription\":\"desktop\"," ++
        "\"NSDocumentsFolderUsageDescription\":\"documents\"," ++
        "\"NSDownloadsFolderUsageDescription\":\"downloads\"," ++
        "\"NSRemovableVolumesUsageDescription\":\"removable\"," ++
        "\"NSNetworkVolumesUsageDescription\":\"network\"," ++
        "\"NSLocalNetworkUsageDescription\":\"local network\"" ++ extra ++ "}";
}

fn evaluateJson(allocator: std.mem.Allocator, info_json: []const u8, signature: Signature, agent: ?LaunchAgent) !Report {
    const parsed = try infoFrom(allocator, info_json);
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |object| object,
        else => unreachable,
    };
    return evaluate(allocator, &.{
        .bundle = "/Applications/daVinci.app",
        .info = root,
        .signature = signature,
        .launch_agent = agent,
    });
}

fn findCheck(report: *const Report, name: []const u8) *const Check {
    for (report.checks.items) |*check| {
        if (std.mem.eql(u8, check.name, name)) return check;
    }
    unreachable;
}

test "doctor accepts a complete release identity" {
    var report = try evaluateJson(testing.allocator, validInfoJson(""), .{
        .verified = true,
        .identifier = "com.davinci.app",
        .has_developer_id = true,
        .team = "TEAM123456",
    }, .{
        .label = "com.davinci.app.agent",
        .bundle_program = "Contents/MacOS/davincid",
        .process_type = "Interactive",
        .associated_bundle_ids = &.{"com.davinci.app"},
        .has_keep_alive = true,
    });
    defer report.deinit();
    try testing.expect(report.passed());
    try testing.expectEqual(Status.ok, findCheck(&report, "identity").status);
    try testing.expectEqual(Status.ok, findCheck(&report, "usage").status);
    try testing.expectEqual(Status.ok, findCheck(&report, "signature").status);
    try testing.expectEqual(Status.ok, findCheck(&report, "launch-agent").status);
    try testing.expectEqual(Status.ok, findCheck(&report, "location").status);
}

test "doctor rejects a missing usage description" {
    const info = "{\"CFBundleIdentifier\":\"com.davinci.app\"," ++
        "\"CFBundleDisplayName\":\"daVinci\"," ++
        "\"CFBundleExecutable\":\"DaVinci\"," ++
        "\"CFBundleShortVersionString\":\"1.2.3\"}";
    var report = try evaluateJson(testing.allocator, info, .{
        .verified = true,
        .identifier = "com.davinci.app",
        .has_developer_id = true,
        .team = "TEAM123456",
    }, .{
        .label = "com.davinci.app.agent",
        .bundle_program = "Contents/MacOS/davincid",
        .process_type = "Interactive",
        .associated_bundle_ids = &.{"com.davinci.app"},
        .has_keep_alive = true,
    });
    defer report.deinit();
    try testing.expect(!report.passed());
    const usage = findCheck(&report, "usage");
    try testing.expectEqual(Status.failure, usage.status);
    try testing.expect(std.mem.indexOf(u8, usage.detail, "NSCameraUsageDescription") != null);
}

test "doctor rejects a foreign prompt name" {
    const info = "{\"CFBundleIdentifier\":\"com.davinci.app\"," ++
        "\"CFBundleDisplayName\":\"daVinci Helper\"," ++
        "\"CFBundleExecutable\":\"DaVinci\"," ++
        "\"CFBundleShortVersionString\":\"1.2.3\"}";
    var report = try evaluateJson(testing.allocator, info, .{
        .verified = true,
        .identifier = "com.davinci.app",
        .has_developer_id = true,
        .team = "TEAM123456",
    }, null);
    defer report.deinit();
    const identity = findCheck(&report, "identity");
    try testing.expectEqual(Status.failure, identity.status);
    try testing.expect(std.mem.indexOf(u8, identity.detail, "daVinci Helper") != null);
}

test "doctor warns for an ad-hoc development signature" {
    var report = try evaluateJson(testing.allocator, "{\"CFBundleIdentifier\":\"com.davinci.app.dev\"," ++
        "\"CFBundleDisplayName\":\"daVinci Dev\"," ++
        "\"CFBundleExecutable\":\"DaVinci\"," ++
        "\"CFBundleShortVersionString\":\"1.2.3\"," ++
        "\"NSCameraUsageDescription\":\"camera\"," ++
        "\"NSMicrophoneUsageDescription\":\"microphone\"," ++
        "\"NSDesktopFolderUsageDescription\":\"desktop\"," ++
        "\"NSDocumentsFolderUsageDescription\":\"documents\"," ++
        "\"NSDownloadsFolderUsageDescription\":\"downloads\"," ++
        "\"NSRemovableVolumesUsageDescription\":\"removable\"," ++
        "\"NSNetworkVolumesUsageDescription\":\"network\"," ++
        "\"NSLocalNetworkUsageDescription\":\"local network\"}", .{
        .verified = true,
        .identifier = "com.davinci.app.dev",
        .ad_hoc = true,
    }, null);
    defer report.deinit();
    try testing.expect(report.passed());
    try testing.expectEqual(Status.warning, findCheck(&report, "signature").status);
    try testing.expectEqual(Status.warning, findCheck(&report, "launch-agent").status);
}

test "doctor rejects a release bundle without Developer ID" {
    var report = try evaluateJson(testing.allocator, validInfoJson(""), .{
        .verified = true,
        .identifier = "com.davinci.app",
        .ad_hoc = true,
    }, null);
    defer report.deinit();
    try testing.expect(!report.passed());
    try testing.expectEqual(Status.failure, findCheck(&report, "signature").status);
}

test "doctor warns when location is declared" {
    const info = validInfoJson(",\"NSLocationWhenInUseUsageDescription\":\"where\"");
    var report = try evaluateJson(testing.allocator, info, .{
        .verified = true,
        .identifier = "com.davinci.app",
        .has_developer_id = true,
        .team = "TEAM123456",
    }, .{
        .label = "com.davinci.app.agent",
        .bundle_program = "Contents/MacOS/davincid",
        .process_type = "Interactive",
        .associated_bundle_ids = &.{"com.davinci.app"},
        .has_keep_alive = true,
    });
    defer report.deinit();
    try testing.expect(report.passed());
    try testing.expectEqual(Status.warning, findCheck(&report, "location").status);
}

test "doctor parses codesign details" {
    const text =
        \\Executable=/Applications/daVinci.app/Contents/MacOS/DaVinci
        \\Identifier=com.davinci.app
        \\Authority=Developer ID Application: Example (TEAM123456)
        \\TeamIdentifier=TEAM123456
        \\Signature=adhoc
    ;
    const signature = parseSignature(text);
    try testing.expectEqualStrings("com.davinci.app", signature.identifier);
    try testing.expectEqualStrings("TEAM123456", signature.team);
    try testing.expect(signature.has_developer_id);
    try testing.expect(signature.ad_hoc);
}

fn allocationProbe(allocator: std.mem.Allocator, info_json: []const u8) !void {
    var report = try evaluateJson(allocator, info_json, .{
        .verified = true,
        .identifier = "com.davinci.app",
        .has_developer_id = true,
        .team = "TEAM123456",
    }, .{
        .label = "com.davinci.app.agent",
        .bundle_program = "Contents/MacOS/davincid",
        .process_type = "Interactive",
        .associated_bundle_ids = &.{"com.davinci.app"},
        .has_keep_alive = true,
    });
    defer report.deinit();
}

test "doctor report frees memory at every allocation" {
    try testing.checkAllAllocationFailures(testing.allocator, allocationProbe, .{validInfoJson("")});
}

test "readPlist owns strings after the process output is freed" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const contents =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        \\<plist version="1.0">
        \\<dict>
        \\  <key>CFBundleIdentifier</key>
        \\  <string>com.davinci.app</string>
        \\</dict>
        \\</plist>
    ;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "Info.plist", .data = contents });

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const directory_len = try tmp.dir.realPath(testing.io, &path_buffer);
    const path = try std.fs.path.join(testing.allocator, &.{ path_buffer[0..directory_len], "Info.plist" });
    defer testing.allocator.free(path);

    var plist = try readPlist(testing.allocator, testing.io, path);
    defer plist.deinit();
    const object = switch (plist.value) {
        .object => |object| object,
        else => return error.NotADictionary,
    };
    try testing.expectEqualStrings("com.davinci.app", stringField(object, "CFBundleIdentifier").?);
}

test "readSignature owns its verification error" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &path_buffer);
    const result = try readSignature(testing.allocator, testing.io, path_buffer[0..length]);
    defer result.deinit(testing.allocator);

    try testing.expect(!result.value.verified);
    try testing.expect(result.value.error_detail.len != 0);
    // An owned detail proves it does not point into the freed codesign output.
    if (result.error_text) |text| {
        try testing.expectEqual(result.value.error_detail.ptr, text.ptr);
    }
}

test "launch agent facts free the exact allocation" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const relative = "Contents/Library/LaunchAgents";
    try tmp.dir.createDirPath(testing.io, relative);
    const contents =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        \\<plist version="1.0">
        \\<dict>
        \\  <key>Label</key><string>com.davinci.app.agent</string>
        \\  <key>BundleProgram</key><string>Contents/MacOS/davincid</string>
        \\  <key>ProcessType</key><string>Interactive</string>
        \\  <key>AssociatedBundleIdentifiers</key>
        \\  <array><string>com.davinci.app</string><string>com.davinci.app.dev</string></array>
        \\  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
        \\</dict>
        \\</plist>
    ;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = relative ++ "/com.davinci.app.agent.plist", .data = contents });

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &path_buffer);
    var facts: Facts = .{ .bundle = path_buffer[0..length], .info = undefined, .signature = .{} };
    try addLaunchAgentFacts(testing.allocator, testing.io, facts.bundle, &facts);
    defer freeLaunchAgent(testing.allocator, &facts);

    const agent = facts.launch_agent.?;
    try testing.expectEqualStrings("com.davinci.app.agent", agent.label);
    try testing.expectEqualStrings("Contents/MacOS/davincid", agent.bundle_program);
    try testing.expectEqualStrings("Interactive", agent.process_type);
    try testing.expectEqual(@as(usize, 2), agent.associated_bundle_ids.len);
    try testing.expect(agent.has_keep_alive);
}
