//! `davinci brain`: the Ask brain relay (P20.3).
//!
//! Runs the person's installed Codex as `codex app-server`, locked down, and
//! relays newline-delimited JSON-RPC between it and the app endpoint on
//! `app.sock`. The relay is a pane program; the daemon still owns the child
//! process and never sees the traffic (D89).

const std = @import("std");
const c = std.c;

pub const max_line_bytes = 4 * 1024 * 1024;
pub const max_queue_lines = 64;

/// Features that act on the machine. Every name the installed Codex knows is
/// disabled; a version that lacks a name simply skips it. `shell_tool` must be
/// present and must disable, or the relay fails closed.
const lockdown_features = [_][]const u8{
    "shell_tool",
    "shell_snapshot",
    "shell_snapshot_v2",
    "shell_zsh_fork",
    "unified_exec",
    "unified_exec_tty",
    "unified_exec_zsh_fork",
    "exec_permission_approvals",
    "apps",
    "apps_early_resource_discovery",
    "apps_mcp_path_override",
    "enable_mcp_apps",
    "codex_apps_mcp_2026_07_28",
    "plugins",
    "plugin_hooks",
    "plugin_sharing",
    "remote_plugin",
    "recommended_plugins",
    "plugin_discovery_prefetch",
    "browser_use",
    "browser_use_external",
    "browser_use_full_cdp_access",
    "browser_annotation_api",
    "in_app_browser",
    "computer_use",
    "in_app_local_automation",
    "web_search_cached",
    "web_search_indexed_default",
    "web_search_request",
    "standalone_web_search",
    "search_tool",
    "multi_agent",
    "multi_agent_v2",
    "multi_agent_v2_dynamic_tools",
    "multi_agent_mode",
    "runtime_agent_instances",
    "subagent_default_context_limits",
    "subagent_thread_environments",
    "wake_on_agent_messages",
    "agent_message_board",
    "agent_message_board_mcp",
    "memories",
    "external_agent_memory_import",
    "hooks",
    "image_generation",
    "code_mode",
    "js_repl",
    "request_permissions_tool",
};

/// The environment keys Codex needs to find its sign-in and run. Keys, tokens
/// and every other inherited variable are left out.
const env_allowlist = [_][]const u8{
    "HOME",
    "USER",
    "LOGNAME",
    "TMPDIR",
    "LANG",
    "LC_ALL",
    "LC_CTYPE",
    "TERM",
    "PATH",
    "SHELL",
    "CODEX_HOME",
    "__CF_USER_TEXT_ENCODING",
};

const Provider = enum { codex };

pub const Error = error{
    InvalidArguments,
    CodexNotFound,
    UntrustedCodex,
    FeatureProbeFailed,
    ShellToolCannotBeDisabled,
    FeatureNotDisabled,
    TempFolder,
    Spawn,
    Socket,
    Connect,
    Handshake,
    Protocol,
    Write,
    Read,
    Timeout,
    CodexExited,
} || std.mem.Allocator.Error;

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, out: *std.Io.Writer) !void {
    _ = out;
    var ignore_pipe: c.Sigaction = .{ .handler = .{ .handler = c.SIG.IGN }, .mask = 0, .flags = 0 };
    _ = c.sigaction(.PIPE, &ignore_pipe, null);
    const provider = try parseArgs(args);
    switch (provider) {
        .codex => {},
    }

    const codex = try findCodex(allocator);
    defer allocator.free(codex);

    var env = try buildEnv(allocator);
    defer freeEnv(allocator, &env);

    const features = try probeLockdown(allocator, codex, env.slice());
    defer allocator.free(features);

    const cwd = try createTempFolder(allocator);
    defer {
        _ = c.rmdir(cwd.ptr);
        allocator.free(cwd);
    }

    var child = try spawnCodex(allocator, codex, features, env.slice(), cwd);
    defer child.kill();

    const app_fd = try connectApp(allocator);
    defer _ = c.close(app_fd);

    try relay(allocator, app_fd, &child);
}

fn parseArgs(args: []const []const u8) Error!Provider {
    var provider: ?[]const u8 = null;
    var index: usize = 0;
    while (index < args.len) : (index += 1) {
        const token = args[index];
        if (std.mem.eql(u8, token, "--provider")) {
            if (index + 1 >= args.len) return error.InvalidArguments;
            index += 1;
            provider = args[index];
        } else if (std.mem.startsWith(u8, token, "--provider=")) {
            provider = token["--provider=".len..];
        } else {
            return error.InvalidArguments;
        }
    }
    const value = provider orelse return error.InvalidArguments;
    if (std.mem.eql(u8, value, "codex")) return .codex;
    return error.InvalidArguments;
}

fn findCodex(allocator: std.mem.Allocator) Error![:0]u8 {
    if (std.c.getenv("DAVINCI_CODEX")) |raw| {
        const explicit = std.mem.span(raw);
        if (explicit.len == 0) return error.CodexNotFound;
        if (!try trustedBinary(allocator, explicit)) return error.UntrustedCodex;
        return allocator.dupeSentinel(u8, explicit, 0);
    }

    var candidates: std.ArrayList([]u8) = .empty;
    defer {
        for (candidates.items) |item| allocator.free(item);
        candidates.deinit(allocator);
    }

    if (std.c.getenv("HOME")) |home_raw| {
        const home = std.mem.span(home_raw);
        try candidates.append(allocator, try std.fmt.allocPrint(allocator, "{s}/.local/bin/codex", .{home}));
    }
    try candidates.append(allocator, try allocator.dupe(u8, "/opt/homebrew/bin/codex"));
    try candidates.append(allocator, try allocator.dupe(u8, "/usr/local/bin/codex"));

    if (std.c.getenv("PATH")) |path_raw| {
        const path = std.mem.span(path_raw);
        var iterator = std.mem.splitScalar(u8, path, ':');
        while (iterator.next()) |entry| {
            if (entry.len == 0 or entry[0] != '/') continue;
            try candidates.append(allocator, try std.fmt.allocPrint(allocator, "{s}/codex", .{entry}));
        }
    }

    for (candidates.items) |candidate| {
        if (try trustedBinary(allocator, candidate)) return allocator.dupeSentinel(u8, candidate, 0);
    }
    return error.CodexNotFound;
}

/// The binary resolves to a regular executable owned by the user or root, and
/// neither it nor the folder holding it is writable by group or others.
fn trustedBinary(allocator: std.mem.Allocator, path: []const u8) Error!bool {
    if (path.len == 0 or path[0] != '/' or std.mem.indexOfScalar(u8, path, 0) != null) return false;
    const path_z = allocator.dupeSentinel(u8, path, 0) catch return false;
    defer allocator.free(path_z);

    var binary_stat: c.Stat = undefined;
    if (c.stat(path_z.ptr, &binary_stat) != 0) return false;
    if (!trustedEntry(&binary_stat, 0o100000)) return false;
    if (c.access(path_z.ptr, c.X_OK) != 0) return false;

    const folder = std.fs.path.dirname(path) orelse "/";
    const folder_z = allocator.dupeSentinel(u8, folder, 0) catch return false;
    defer allocator.free(folder_z);
    var folder_stat: c.Stat = undefined;
    if (c.stat(folder_z.ptr, &folder_stat) != 0) return false;
    if (!trustedEntry(&folder_stat, 0o040000)) return false;
    return true;
}

fn trustedEntry(stat: *const c.Stat, kind_mask: u32) bool {
    const uid = c.getuid();
    if (stat.uid != uid and stat.uid != 0) return false;
    if (stat.mode & 0o022 != 0) return false;
    if ((stat.mode & 0o170000) != kind_mask) return false;
    return true;
}

const Env = struct {
    entries: std.ArrayList([:0]u8) = .empty,
    pointers: std.ArrayList(?[*:0]const u8) = .empty,

    fn slice(self: *const Env) []const ?[*:0]const u8 {
        return self.pointers.items;
    }
};

fn buildEnv(allocator: std.mem.Allocator) Error!Env {
    var env: Env = .{};
    errdefer freeEnv(allocator, &env);

    var cursor: [*:null]?[*:0]const u8 = @ptrCast(c.environ);
    while (cursor[0]) |entry| : (cursor += 1) {
        const text = std.mem.span(entry);
        const equals = std.mem.indexOfScalar(u8, text, '=') orelse continue;
        const name = text[0..equals];
        if (!envAllowed(name)) continue;
        const copy = try allocator.dupeSentinel(u8, text, 0);
        try env.entries.append(allocator, copy);
        try env.pointers.append(allocator, copy.ptr);
    }
    try env.pointers.append(allocator, null);
    return env;
}

fn freeEnv(allocator: std.mem.Allocator, env: *Env) void {
    for (env.entries.items) |entry| allocator.free(entry);
    env.entries.deinit(allocator);
    env.pointers.deinit(allocator);
    env.* = .{};
}

fn envAllowed(name: []const u8) bool {
    for (env_allowlist) |allowed| {
        if (std.mem.eql(u8, name, allowed)) return true;
    }
    return false;
}

const Feature = struct {
    name: []const u8,
    enabled: bool,
};

/// Parses `codex features list`: `<name> <stage> <true|false>` per line.
fn parseFeatureList(allocator: std.mem.Allocator, text: []const u8) ![]Feature {
    var list: std.ArrayList(Feature) = .empty;
    errdefer {
        for (list.items) |item| allocator.free(item.name);
        list.deinit(allocator);
    }
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        var tokens = std.mem.tokenizeAny(u8, line, " \t");
        const name = tokens.next() orelse continue;
        _ = tokens.next() orelse continue;
        var state: []const u8 = "";
        while (tokens.next()) |token| state = token;
        const enabled = if (std.mem.eql(u8, state, "true"))
            true
        else if (std.mem.eql(u8, state, "false"))
            false
        else
            continue;
        try list.append(allocator, .{ .name = try allocator.dupe(u8, name), .enabled = enabled });
    }
    return list.toOwnedSlice(allocator);
}

fn featureState(features: []const Feature, name: []const u8) ?bool {
    for (features) |feature| {
        if (std.mem.eql(u8, feature.name, name)) return feature.enabled;
    }
    return null;
}

/// Lists the features this Codex knows, keeps the machine-acting names, and
/// verifies that `shell_tool` and every chosen name actually disable.
fn probeLockdown(allocator: std.mem.Allocator, codex: []const u8, env: []const ?[*:0]const u8) Error![][]const u8 {
    const baseline_text = runCapture(allocator, codex, &.{ codex, "features", "list" }, env) catch
        return error.FeatureProbeFailed;
    defer allocator.free(baseline_text);

    const baseline = parseFeatureList(allocator, baseline_text) catch return error.FeatureProbeFailed;
    defer {
        for (baseline) |item| allocator.free(item.name);
        allocator.free(baseline);
    }

    const shell_state = featureState(baseline, "shell_tool") orelse return error.ShellToolCannotBeDisabled;
    if (!shell_state) {
        // Already disabled by the person's config; still pass the flag below.
    }

    var chosen: std.ArrayList([]const u8) = .empty;
    defer chosen.deinit(allocator);
    for (lockdown_features) |name| {
        if (featureState(baseline, name) != null) try chosen.append(allocator, name);
    }
    if (chosen.items.len == 0) return error.ShellToolCannotBeDisabled;

    var verify_args: std.ArrayList([]const u8) = .empty;
    defer verify_args.deinit(allocator);
    try verify_args.append(allocator, codex);
    try verify_args.append(allocator, "features");
    try verify_args.append(allocator, "list");
    for (chosen.items) |name| {
        try verify_args.append(allocator, "--disable");
        try verify_args.append(allocator, name);
    }

    const verified_text = runCapture(allocator, codex, verify_args.items, env) catch
        return error.FeatureProbeFailed;
    defer allocator.free(verified_text);
    const verified = parseFeatureList(allocator, verified_text) catch return error.FeatureProbeFailed;
    defer {
        for (verified) |item| allocator.free(item.name);
        allocator.free(verified);
    }

    if (featureState(verified, "shell_tool") != false) return error.ShellToolCannotBeDisabled;

    return chosen.toOwnedSlice(allocator);
}

fn createTempFolder(allocator: std.mem.Allocator) Error![:0]u8 {
    const base_raw = if (std.c.getenv("TMPDIR")) |value| std.mem.span(value) else "/tmp";
    const base = std.mem.trimEnd(u8, base_raw, "/");
    var attempt: usize = 0;
    while (attempt < 16) : (attempt += 1) {
        const random = (@as(u64, @intCast(c.getpid())) *% 1000003) ^ (nowMs() *% 0x9e3779b97f4a7c15) ^ attempt;
        const path = std.fmt.allocPrintSentinel(allocator, "{s}/davinci-brain-{x}", .{ base, random }, 0) catch
            return error.TempFolder;
        if (c.mkdir(path.ptr, 0o700) == 0) return path;
        allocator.free(path);
    }
    return error.TempFolder;
}

const Child = struct {
    pid: c.pid_t,
    stdin_fd: c.fd_t,
    stdout_fd: c.fd_t,
    reaped: bool = false,

    fn kill(self: *Child) void {
        _ = c.close(self.stdin_fd);
        _ = c.close(self.stdout_fd);
        if (!self.reaped) {
            _ = c.kill(self.pid, .TERM);
            var status: c_int = 0;
            var waited: usize = 0;
            while (waited < 100) : (waited += 1) {
                const result = c.waitpid(self.pid, &status, c.W.NOHANG);
                if (result == self.pid) {
                    self.reaped = true;
                    break;
                }
                if (result < 0) {
                    self.reaped = true;
                    break;
                }
                sleepMs(10);
            }
            if (!self.reaped) {
                _ = c.kill(self.pid, .KILL);
                _ = c.waitpid(self.pid, &status, 0);
                self.reaped = true;
            }
        }
    }
};

fn spawnCodex(
    allocator: std.mem.Allocator,
    codex: []const u8,
    features: []const []const u8,
    env: []const ?[*:0]const u8,
    cwd: [:0]const u8,
) Error!Child {
    var stdin_pipe: [2]c.fd_t = undefined;
    var stdout_pipe: [2]c.fd_t = undefined;
    if (c.pipe(&stdin_pipe) != 0) return error.Spawn;
    defer {
        // Child ends are closed below; error paths close both.
    }
    if (c.pipe(&stdout_pipe) != 0) {
        _ = c.close(stdin_pipe[0]);
        _ = c.close(stdin_pipe[1]);
        return error.Spawn;
    }

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) {
        _ = c.close(stdin_pipe[0]);
        _ = c.close(stdin_pipe[1]);
        _ = c.close(stdout_pipe[0]);
        _ = c.close(stdout_pipe[1]);
        return error.Spawn;
    }
    defer _ = c.posix_spawn_file_actions_destroy(&actions);

    const devnull = "/dev/null";
    if (c.posix_spawn_file_actions_adddup2(&actions, stdin_pipe[0], 0) != 0 or
        c.posix_spawn_file_actions_adddup2(&actions, stdout_pipe[1], 1) != 0 or
        c.posix_spawn_file_actions_addopen(&actions, 2, devnull, 1, 0) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, stdin_pipe[0]) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, stdin_pipe[1]) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, stdout_pipe[0]) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, stdout_pipe[1]) != 0)
    {
        _ = c.close(stdin_pipe[0]);
        _ = c.close(stdin_pipe[1]);
        _ = c.close(stdout_pipe[0]);
        _ = c.close(stdout_pipe[1]);
        return error.Spawn;
    }
    if (c.posix_spawn_file_actions_addchdir_np(&actions, cwd.ptr) != 0) {
        _ = c.close(stdin_pipe[0]);
        _ = c.close(stdin_pipe[1]);
        _ = c.close(stdout_pipe[0]);
        _ = c.close(stdout_pipe[1]);
        return error.Spawn;
    }

    const codex_z = allocator.dupeSentinel(u8, codex, 0) catch {
        _ = c.close(stdin_pipe[0]);
        _ = c.close(stdin_pipe[1]);
        _ = c.close(stdout_pipe[0]);
        _ = c.close(stdout_pipe[1]);
        return error.OutOfMemory;
    };
    defer allocator.free(codex_z);

    var argv: std.ArrayList(?[*:0]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, codex_z.ptr);
    try argv.append(allocator, "app-server");
    // Build sentinel copies that live through posix_spawn.
    var owned: std.ArrayList([:0]u8) = .empty;
    defer {
        for (owned.items) |item| allocator.free(item);
        owned.deinit(allocator);
    }
    for (features) |name| {
        try argv.append(allocator, "--disable");
        const z = try allocator.dupeSentinel(u8, name, 0);
        try owned.append(allocator, z);
        try argv.append(allocator, z.ptr);
    }
    const config_flags = [_][]const u8{ "web_search=disabled", "mcp_servers={}" };
    for (config_flags) |flag| {
        try argv.append(allocator, "-c");
        const z = try allocator.dupeSentinel(u8, flag, 0);
        try owned.append(allocator, z);
        try argv.append(allocator, z.ptr);
    }
    try argv.append(allocator, null);

    var pid: c.pid_t = undefined;
    const argv_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(argv.items.ptr);
    const env_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(env.ptr);
    if (c.posix_spawn(&pid, codex_z.ptr, &actions, null, argv_ptr, env_ptr) != 0) {
        _ = c.close(stdin_pipe[0]);
        _ = c.close(stdin_pipe[1]);
        _ = c.close(stdout_pipe[0]);
        _ = c.close(stdout_pipe[1]);
        return error.Spawn;
    }

    _ = c.close(stdin_pipe[0]);
    _ = c.close(stdout_pipe[1]);
    setNonBlocking(stdin_pipe[1]);
    setNonBlocking(stdout_pipe[0]);
    return .{ .pid = pid, .stdin_fd = stdin_pipe[1], .stdout_fd = stdout_pipe[0] };
}

fn setNonBlocking(fd: c.fd_t) void {
    const flags = c.fcntl(fd, c.F.GETFL, @as(c_int, 0));
    if (flags < 0) return;
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    _ = c.fcntl(fd, c.F.SETFL, flags | nonblock);
}

fn connectApp(allocator: std.mem.Allocator) Error!c.fd_t {
    const path = try appSocketPath(allocator);
    defer allocator.free(path);

    var fd: c.fd_t = -1;
    var attempt: usize = 0;
    while (attempt < 100) : (attempt += 1) {
        fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
        if (fd < 0) return error.Socket;
        var address: c.sockaddr.un = .{ .path = @splat(0) };
        const written = std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0) catch {
            _ = c.close(fd);
            return error.Socket;
        };
        address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
        if (c.connect(fd, @ptrCast(&address), address.len) == 0) {
            _ = c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
            return fd;
        }
        _ = c.close(fd);
        sleepMs(50);
    }
    return error.Connect;
}

fn appSocketPath(allocator: std.mem.Allocator) Error![:0]u8 {
    if (std.c.getenv("DAVINCI_SOCKET")) |raw| {
        const daemon_socket = std.mem.span(raw);
        if (daemon_socket.len > 0) {
            const dir = std.fs.path.dirname(daemon_socket) orelse "/";
            return std.fmt.allocPrintSentinel(allocator, "{s}/app.sock", .{dir}, 0);
        }
    }
    const home_raw = std.c.getenv("HOME") orelse return error.Connect;
    const home = std.mem.span(home_raw);
    return std.fmt.allocPrintSentinel(
        allocator,
        "{s}/Library/Application Support/daVinci/run/app.sock",
        .{home},
        0,
    );
}

fn relay(allocator: std.mem.Allocator, app_fd: c.fd_t, child: *Child) Error!void {
    var app_in: std.ArrayList(u8) = .empty;
    defer app_in.deinit(allocator);
    var app_in_pos: usize = 0;
    defer app_in_pos = 0;

    // Handshake: HELLO {versions:[0], client_kind:"brain"} then WELCOME.
    {
        const hello_payload = "{\"versions\":[0],\"client_kind\":\"brain\"}";
        const hello_frame = try encodeFrame(allocator, 1, hello_payload);
        defer allocator.free(hello_frame);
        try writeAllBlocking(app_fd, hello_frame, 2000);

        const welcome = try readFrameBlocking(allocator, app_fd, &app_in, &app_in_pos, 3000);
        defer allocator.free(welcome.payload);
        if (welcome.message_type != 2) return error.Handshake;
        try validateWelcome(allocator, welcome.payload);
    }
    setNonBlocking(app_fd);

    var to_codex: std.ArrayList([]u8) = .empty;
    defer {
        for (to_codex.items) |line| allocator.free(line);
        to_codex.deinit(allocator);
    }
    var codex_out_offset: usize = 0;

    var to_app: std.ArrayList([]u8) = .empty;
    defer {
        for (to_app.items) |frame| allocator.free(frame);
        to_app.deinit(allocator);
    }
    var app_out_offset: usize = 0;

    var codex_buf: std.ArrayList(u8) = .empty;
    defer codex_buf.deinit(allocator);
    var dropping_line = false;

    var app_closed = false;
    var child_exited = false;
    var closing_deadline: ?u64 = null;

    while (true) {
        if (!child_exited and try childExited(child)) {
            child_exited = true;
            closing_deadline = nowMs() + 500;
            try queueClosed(allocator, &to_app, "codex exited");
        }

        // Read app frames when the codex queue has room.
        if (!app_closed and to_codex.items.len < max_queue_lines and app_in.items.len - app_in_pos < 8 * 1024 * 1024) {
            var scratch: [16 * 1024]u8 = undefined;
            const count = c.read(app_fd, &scratch, scratch.len);
            if (count > 0) {
                try app_in.appendSlice(allocator, scratch[0..@intCast(count)]);
            } else if (count == 0) {
                app_closed = true;
            } else switch (c.errno(count)) {
                .AGAIN, .INTR => {},
                else => app_closed = true,
            }
        }
        if (app_closed) break;

        // Extract complete app frames.
        while (to_codex.items.len < max_queue_lines) {
            const frame = try extractFrame(allocator, &app_in, &app_in_pos) orelse break;
            defer allocator.free(frame.payload);
            try handleAppFrame(allocator, app_fd, &to_codex, &to_app, frame);
        }

        // Read codex stdout only while the app queue has room.
        if (to_app.items.len < max_queue_lines and !child_exited) {
            var scratch: [16 * 1024]u8 = undefined;
            const count = c.read(child.stdout_fd, &scratch, scratch.len);
            if (count > 0) {
                try codex_buf.appendSlice(allocator, scratch[0..@intCast(count)]);
            } else if (count == 0) {
                if (!child_exited) {
                    child_exited = true;
                    closing_deadline = nowMs() + 500;
                    try queueClosed(allocator, &to_app, "codex closed");
                }
            } else switch (c.errno(count)) {
                .AGAIN, .INTR => {},
                else => {
                    if (!child_exited) {
                        child_exited = true;
                        closing_deadline = nowMs() + 500;
                        try queueClosed(allocator, &to_app, "codex closed");
                    }
                },
            }
            // Split complete lines.
            while (to_app.items.len < max_queue_lines) {
                const newline = std.mem.indexOfScalar(u8, codex_buf.items, '\n') orelse {
                    if (codex_buf.items.len > max_line_bytes) {
                        codex_buf.clearRetainingCapacity();
                        dropping_line = true;
                    }
                    break;
                };
                var line = codex_buf.items[0..newline];
                if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
                if (dropping_line) {
                    dropping_line = false;
                } else if (line.len > max_line_bytes) {
                    // Over-long lines are dropped, never buffered.
                } else {
                    try queueLine(allocator, &to_app, "brain.line", line);
                }
                const remaining = codex_buf.items.len - (newline + 1);
                std.mem.copyForwards(u8, codex_buf.items[0..remaining], codex_buf.items[newline + 1 ..]);
                codex_buf.shrinkRetainingCapacity(remaining);
            }
        }

        // Write queued frames and lines without blocking.
        if (to_app.items.len > 0) {
            const written = writeNonBlocking(app_fd, to_app.items[0], &app_out_offset);
            if (written == .closed) break;
            if (written == .done) {
                allocator.free(to_app.orderedRemove(0));
                app_out_offset = 0;
            }
        }
        if (to_codex.items.len > 0) {
            const written = writeNonBlocking(child.stdin_fd, to_codex.items[0], &codex_out_offset);
            if (written == .done) {
                allocator.free(to_codex.orderedRemove(0));
                codex_out_offset = 0;
            } else if (written == .closed) {
                child_exited = true;
            }
        }

        if (child_exited) {
            if (to_app.items.len == 0) break;
            if (closing_deadline) |deadline| {
                if (nowMs() >= deadline) break;
            }
        }

        // Wait for readiness. Poll the app socket for both directions, and the
        // codex pipes when their queues have room.
        var poll_fds: [3]std.posix.pollfd = undefined;
        var poll_count: usize = 0;
        var app_events: i16 = 0;
        if (to_codex.items.len < max_queue_lines) app_events |= std.posix.POLL.IN;
        if (to_app.items.len > 0) app_events |= std.posix.POLL.OUT;
        if (app_events != 0) {
            poll_fds[poll_count] = .{ .fd = app_fd, .events = app_events, .revents = 0 };
            poll_count += 1;
        }
        if (to_app.items.len < max_queue_lines and !child_exited) {
            poll_fds[poll_count] = .{ .fd = child.stdout_fd, .events = std.posix.POLL.IN, .revents = 0 };
            poll_count += 1;
        }
        if (to_codex.items.len > 0) {
            poll_fds[poll_count] = .{ .fd = child.stdin_fd, .events = std.posix.POLL.OUT, .revents = 0 };
            poll_count += 1;
        }
        if (poll_count == 0) break;
        _ = std.posix.poll(poll_fds[0..poll_count], 200) catch {};
    }
}

fn validateWelcome(allocator: std.mem.Allocator, payload: []const u8) Error!void {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, payload, .{}) catch return error.Handshake;
    defer parsed.deinit();
    if (parsed.value != .object) return error.Handshake;
    const version = parsed.value.object.get("version") orelse return error.Handshake;
    if (version != .number_string and version != .integer and version != .float) return error.Handshake;
}

const FrameView = struct {
    message_type: u8,
    payload: []u8,
};

fn encodeFrame(allocator: std.mem.Allocator, message_type: u8, payload: []const u8) ![]u8 {
    if (payload.len > std.math.maxInt(u32)) return error.Protocol;
    const buffer = try allocator.alloc(u8, 24 + payload.len);
    std.mem.writeInt(u32, buffer[0..4], @intCast(payload.len), .little);
    buffer[4] = message_type;
    buffer[5] = 0;
    std.mem.writeInt(u16, buffer[6..8], 0, .little);
    std.mem.writeInt(u64, buffer[8..16], 0, .little);
    std.mem.writeInt(u64, buffer[16..24], 0, .little);
    @memcpy(buffer[24..], payload);
    return buffer;
}

fn extractFrame(allocator: std.mem.Allocator, buffer: *std.ArrayList(u8), pos: *usize) Error!?FrameView {
    const available = buffer.items.len - pos.*;
    if (available < 24) return null;
    const header = buffer.items[pos.* .. pos.* + 24];
    const payload_len = std.mem.readInt(u32, header[0..4], .little);
    const message_type = header[4];
    if (payload_len > 8 * 1024 * 1024) return error.Protocol;
    if (available < 24 + payload_len) return null;
    const start = pos.* + 24;
    const payload = try allocator.dupe(u8, buffer.items[start .. start + payload_len]);
    pos.* = start + payload_len;
    if (pos.* * 2 > buffer.items.len) {
        const remaining = buffer.items.len - pos.*;
        std.mem.copyForwards(u8, buffer.items[0..remaining], buffer.items[pos.*..]);
        buffer.shrinkRetainingCapacity(remaining);
        pos.* = 0;
    }
    return .{ .message_type = message_type, .payload = payload };
}

fn readFrameBlocking(
    allocator: std.mem.Allocator,
    fd: c.fd_t,
    buffer: *std.ArrayList(u8),
    pos: *usize,
    timeout_ms: u64,
) Error!FrameView {
    const deadline = nowMs() + timeout_ms;
    while (true) {
        if (try extractFrame(allocator, buffer, pos)) |frame| return frame;
        const remaining = if (deadline > nowMs()) deadline - nowMs() else 0;
        if (remaining == 0) return error.Timeout;
        var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        const ready = std.posix.poll(&fds, @intCast(@min(remaining, 1000))) catch return error.Read;
        if (ready <= 0) continue;
        var scratch: [4096]u8 = undefined;
        const count = c.read(fd, &scratch, scratch.len);
        if (count > 0) {
            try buffer.appendSlice(allocator, scratch[0..@intCast(count)]);
        } else if (count == 0) {
            return error.Read;
        } else switch (c.errno(count)) {
            .AGAIN, .INTR => {},
            else => return error.Read,
        }
    }
}

fn writeAllBlocking(fd: c.fd_t, bytes: []const u8, timeout_ms: u64) Error!void {
    const deadline = nowMs() + timeout_ms;
    var offset: usize = 0;
    while (offset < bytes.len) {
        const count = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (count > 0) {
            offset += @intCast(count);
            continue;
        }
        if (count == 0) return error.Write;
        switch (c.errno(count)) {
            .AGAIN, .INTR => {},
            else => return error.Write,
        }
        if (nowMs() >= deadline) return error.Timeout;
        var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.OUT, .revents = 0 }};
        _ = std.posix.poll(&fds, 100) catch {};
    }
}

const WriteResult = enum { progress, done, closed };

fn writeNonBlocking(fd: c.fd_t, bytes: []const u8, offset: *usize) WriteResult {
    while (offset.* < bytes.len) {
        const remaining = bytes[offset.*..];
        const count = c.write(fd, remaining.ptr, remaining.len);
        if (count > 0) {
            offset.* += @intCast(count);
            continue;
        }
        if (count == 0) return .closed;
        switch (c.errno(count)) {
            .AGAIN, .INTR => return .progress,
            else => return .closed,
        }
    }
    return .done;
}

fn handleAppFrame(
    allocator: std.mem.Allocator,
    app_fd: c.fd_t,
    to_codex: *std.ArrayList([]u8),
    to_app: *std.ArrayList([]u8),
    frame: FrameView,
) Error!void {
    switch (frame.message_type) {
        3 => {
            // REQUEST from the app endpoint: only brain.write is served.
            const parsed = std.json.parseFromSlice(std.json.Value, allocator, frame.payload, .{}) catch return;
            defer parsed.deinit();
            if (parsed.value != .object) return;
            const object = parsed.value.object;
            const id_value = object.get("request_id") orelse return;
            const request_id = readRequestId(id_value) orelse return;
            const method = if (object.get("method")) |value| if (value == .string) value.string else "" else "";
            if (std.mem.eql(u8, method, "brain.write")) {
                const params = object.get("params") orelse return;
                if (params != .object) return;
                const line_value = params.object.get("line") orelse return;
                if (line_value != .string) return;
                if (line_value.string.len > max_line_bytes) {
                    try queueResponseError(allocator, to_app, request_id, "invalid_params", "line too long");
                    return;
                }
                try queueCodexLine(allocator, to_codex, line_value.string);
                try queueResponseOk(allocator, to_app, request_id);
            } else {
                try queueResponseError(allocator, to_app, request_id, "unknown_method", "unknown method");
            }
        },
        5 => {
            // Defensive: an EVENT with kind brain.write is also a line for stdin.
            const parsed = std.json.parseFromSlice(std.json.Value, allocator, frame.payload, .{}) catch return;
            defer parsed.deinit();
            if (parsed.value != .object) return;
            const object = parsed.value.object;
            const kind = if (object.get("kind")) |value| if (value == .string) value.string else "" else "";
            if (!std.mem.eql(u8, kind, "brain.write")) return;
            const line_value = object.get("line") orelse return;
            if (line_value != .string or line_value.string.len > max_line_bytes) return;
            try queueCodexLine(allocator, to_codex, line_value.string);
        },
        4, 23 => {},
        else => {},
    }
    _ = app_fd;
}

fn readRequestId(value: std.json.Value) ?u64 {
    return switch (value) {
        .number_string => |text| std.fmt.parseInt(u64, text, 10) catch null,
        .integer => |int| if (int >= 0) @intCast(int) else null,
        else => null,
    };
}

fn queueCodexLine(allocator: std.mem.Allocator, queue: *std.ArrayList([]u8), line: []const u8) Error!void {
    if (queue.items.len >= max_queue_lines) return;
    const copy = try allocator.alloc(u8, line.len + 1);
    @memcpy(copy[0..line.len], line);
    copy[line.len] = '\n';
    try queue.append(allocator, copy);
}

fn queueLine(
    allocator: std.mem.Allocator,
    queue: *std.ArrayList([]u8),
    kind: []const u8,
    line: []const u8,
) Error!void {
    if (queue.items.len >= max_queue_lines) return;
    const Payload = struct { kind: []const u8, line: []const u8 };
    const payload = std.json.Stringify.valueAlloc(allocator, Payload{ .kind = kind, .line = line }, .{}) catch return error.OutOfMemory;
    defer allocator.free(payload);
    try queue.append(allocator, try encodeFrame(allocator, 5, payload));
}

fn queueClosed(allocator: std.mem.Allocator, queue: *std.ArrayList([]u8), reason: []const u8) Error!void {
    if (queue.items.len >= max_queue_lines) return;
    const Payload = struct { kind: []const u8, reason: []const u8 };
    const payload = std.json.Stringify.valueAlloc(allocator, Payload{
        .kind = "brain.closed",
        .reason = reason,
    }, .{}) catch return error.OutOfMemory;
    defer allocator.free(payload);
    try queue.append(allocator, try encodeFrame(allocator, 5, payload));
}

fn queueResponseOk(allocator: std.mem.Allocator, queue: *std.ArrayList([]u8), request_id: u64) Error!void {
    if (queue.items.len >= max_queue_lines) return;
    const payload = try std.fmt.allocPrint(allocator, "{{\"request_id\":{d},\"result\":{{}}}}", .{request_id});
    defer allocator.free(payload);
    try queue.append(allocator, try encodeFrame(allocator, 4, payload));
}

fn queueResponseError(
    allocator: std.mem.Allocator,
    queue: *std.ArrayList([]u8),
    request_id: u64,
    code: []const u8,
    message: []const u8,
) Error!void {
    if (queue.items.len >= max_queue_lines) return;
    const Payload = struct {
        request_id: u64,
        @"error": struct { code: []const u8, message: []const u8 },
    };
    const payload = try std.json.Stringify.valueAlloc(allocator, Payload{
        .request_id = request_id,
        .@"error" = .{ .code = code, .message = message },
    }, .{});
    defer allocator.free(payload);
    try queue.append(allocator, try encodeFrame(allocator, 4, payload));
}

fn childExited(child: *Child) Error!bool {
    if (child.reaped) return true;
    var status: c_int = 0;
    const result = c.waitpid(child.pid, &status, c.W.NOHANG);
    if (result == child.pid) {
        child.reaped = true;
        return true;
    }
    if (result < 0) {
        child.reaped = true;
        return true;
    }
    return false;
}

fn runCapture(
    allocator: std.mem.Allocator,
    image: []const u8,
    argv: []const []const u8,
    env: []const ?[*:0]const u8,
) ![]u8 {
    var fds: [2]c.fd_t = undefined;
    if (c.pipe(&fds) != 0) return error.Spawn;
    defer _ = c.close(fds[0]);

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) {
        _ = c.close(fds[1]);
        return error.Spawn;
    }
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    const devnull = "/dev/null";
    if (c.posix_spawn_file_actions_addopen(&actions, 0, devnull, 0, 0) != 0 or
        c.posix_spawn_file_actions_adddup2(&actions, fds[1], 1) != 0 or
        c.posix_spawn_file_actions_addopen(&actions, 2, devnull, 1, 0) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, fds[0]) != 0 or
        c.posix_spawn_file_actions_addclose(&actions, fds[1]) != 0)
    {
        _ = c.close(fds[1]);
        return error.Spawn;
    }

    var args_z: std.ArrayList([:0]u8) = .empty;
    defer {
        for (args_z.items) |item| allocator.free(item);
        args_z.deinit(allocator);
    }
    var args_ptrs: std.ArrayList(?[*:0]const u8) = .empty;
    defer args_ptrs.deinit(allocator);
    for (argv) |arg| {
        const z = try allocator.dupeSentinel(u8, arg, 0);
        try args_z.append(allocator, z);
        try args_ptrs.append(allocator, z.ptr);
    }
    try args_ptrs.append(allocator, null);

    const image_z = try allocator.dupeSentinel(u8, image, 0);
    defer allocator.free(image_z);

    var pid: c.pid_t = undefined;
    const argv_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(args_ptrs.items.ptr);
    const env_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(env.ptr);
    if (c.posix_spawn(&pid, image_z.ptr, &actions, null, argv_ptr, env_ptr) != 0) {
        _ = c.close(fds[1]);
        return error.Spawn;
    }
    _ = c.close(fds[1]);

    setNonBlocking(fds[0]);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    const deadline = nowMs() + 5000;
    while (true) {
        var scratch: [4096]u8 = undefined;
        const count = c.read(fds[0], &scratch, scratch.len);
        if (count > 0) {
            if (output.items.len < 4 * 1024 * 1024) try output.appendSlice(allocator, scratch[0..@intCast(count)]);
            continue;
        }
        if (count == 0) break;
        switch (c.errno(count)) {
            .AGAIN, .INTR => {},
            else => break,
        }
        if (nowMs() >= deadline) {
            _ = c.kill(pid, .KILL);
            break;
        }
        var poll_fds = [_]std.posix.pollfd{.{ .fd = fds[0], .events = std.posix.POLL.IN, .revents = 0 }};
        _ = std.posix.poll(&poll_fds, 50) catch {};
    }
    var status: c_int = 0;
    _ = c.waitpid(pid, &status, 0);
    return output.toOwnedSlice(allocator);
}

fn nowMs() u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn sleepMs(ms: u64) void {
    var fds = [_]c.pollfd{};
    _ = c.poll(&fds, 0, @intCast(ms));
}

const testing = std.testing;

test "brain args require the codex provider" {
    try testing.expectEqual(Provider.codex, try parseArgs(&.{ "--provider", "codex" }));
    try testing.expectEqual(Provider.codex, try parseArgs(&.{"--provider=codex"}));
    try testing.expectError(error.InvalidArguments, parseArgs(&.{}));
    try testing.expectError(error.InvalidArguments, parseArgs(&.{ "--provider", "other" }));
}

test "feature list parses stages and states" {
    const features = try parseFeatureList(testing.allocator,
        \\shell_tool                               stable             true
        \\browser_use                              stable             false
        \\goals                                    under development  false
    );
    defer {
        for (features) |item| testing.allocator.free(item.name);
        testing.allocator.free(features);
    }
    try testing.expectEqual(@as(usize, 3), features.len);
    try testing.expectEqual(true, featureState(features, "shell_tool").?);
    try testing.expectEqual(false, featureState(features, "browser_use").?);
    try testing.expectEqual(@as(?bool, null), featureState(features, "missing"));
}

test "environment allowlist drops api keys" {
    try testing.expect(envAllowed("HOME"));
    try testing.expect(envAllowed("CODEX_HOME"));
    try testing.expect(!envAllowed("OPENAI_API_KEY"));
    try testing.expect(!envAllowed("ANTHROPIC_API_KEY"));
}

test "frames encode little-endian header and round trip payload" {
    const frame = try encodeFrame(testing.allocator, 5, "{\"kind\":\"brain.line\",\"line\":\"hi\"}");
    defer testing.allocator.free(frame);
    try testing.expectEqual(@as(u32, 33), std.mem.readInt(u32, frame[0..4], .little));
    try testing.expectEqual(@as(u8, 5), frame[4]);

    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(testing.allocator);
    try buffer.appendSlice(testing.allocator, frame);
    var pos: usize = 0;
    const view = (try extractFrame(testing.allocator, &buffer, &pos)).?;
    defer testing.allocator.free(view.payload);
    try testing.expectEqual(@as(u8, 5), view.message_type);
    try testing.expectEqualStrings("{\"kind\":\"brain.line\",\"line\":\"hi\"}", view.payload);
}

test "line queue is bounded at 64 lines" {
    var queue: std.ArrayList([]u8) = .empty;
    defer {
        for (queue.items) |item| testing.allocator.free(item);
        queue.deinit(testing.allocator);
    }
    var i: usize = 0;
    while (i < 80) : (i += 1) try queueCodexLine(testing.allocator, &queue, "line");
    try testing.expectEqual(@as(usize, max_queue_lines), queue.items.len);
}
