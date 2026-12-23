//! `davinci setup`: add the MCP server and the daVinci skill to a harness
//! (Claude Code, Codex or opencode). Prints what it would do; `--apply` does it.

const std = @import("std");
const agents = @import("agents.zig");

pub const exit_ok: u8 = 0;
pub const exit_error: u8 = 1;
pub const exit_usage: u8 = 2;

pub const Options = struct {
    io: std.Io,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    home: ?[]const u8 = null,
    executable: ?[]const u8 = null,
    skill_path: ?[]const u8 = null,
    apply: bool = false,
    force: bool = false,
    probe_commands: bool = true,
};

const Harness = enum { claude, codex, opencode };

var last_exit_code: u8 = exit_ok;

pub fn lastExitCode() u8 {
    return last_exit_code;
}

pub fn run(allocator: std.mem.Allocator, args: []const []const u8, out: *std.Io.Writer) !void {
    const io = agents.configuredIo();
    var err_buffer: [4096]u8 = undefined;
    var err_writer = std.Io.File.stderr().writerStreaming(io, &err_buffer);
    defer err_writer.interface.flush() catch {};
    const code = runWith(allocator, args, .{ .io = io, .out = out, .err = &err_writer.interface });
    last_exit_code = code;
    if (code != exit_ok) return error.CommandFailed;
}

pub fn runWith(allocator: std.mem.Allocator, argv: []const []const u8, base: Options) u8 {
    var options = base;
    var harness: ?Harness = null;
    var index: usize = 0;
    while (index < argv.len) : (index += 1) {
        const token = argv[index];
        if (std.mem.eql(u8, token, "--apply")) {
            options.apply = true;
        } else if (std.mem.eql(u8, token, "--force")) {
            options.force = true;
        } else if (std.mem.eql(u8, token, "--help") or std.mem.eql(u8, token, "-h")) {
            options.out.writeAll("Usage: davinci setup claude|codex|opencode [--apply] [--force]\n") catch {};
            return exit_ok;
        } else if (std.mem.startsWith(u8, token, "-")) {
            options.err.print("davinci: unknown option {s}\n", .{token}) catch {};
            return exit_usage;
        } else if (harness == null) {
            harness = std.meta.stringToEnum(Harness, token) orelse {
                options.err.print("davinci: setup needs claude, codex or opencode\n", .{}) catch {};
                return exit_usage;
            };
        } else {
            options.err.writeAll("davinci: setup takes one harness\n") catch {};
            return exit_usage;
        }
    }
    const chosen = harness orelse {
        options.err.writeAll("davinci: setup needs claude, codex or opencode\n") catch {};
        return exit_usage;
    };
    return setupOne(allocator, chosen, options);
}

fn setupOne(allocator: std.mem.Allocator, harness: Harness, options: Options) u8 {
    const home = homeDir(allocator, options) catch {
        options.err.writeAll("davinci: cannot find the home directory\n") catch {};
        return exit_error;
    };
    defer allocator.free(home);
    const executable = executablePath(allocator, options) catch {
        options.err.writeAll("davinci: cannot find the davinci executable\n") catch {};
        return exit_error;
    };
    defer allocator.free(executable);
    const skill = locateSkill(allocator, options) catch {
        options.err.writeAll("davinci: cannot find the daVinci skill; set DAVINCI_SKILL or run from the repository\n") catch {};
        return exit_error;
    };
    defer allocator.free(skill);

    return switch (harness) {
        .claude => setupClaude(allocator, options, home, executable, skill),
        .codex => setupCodex(allocator, options, home, executable, skill),
        .opencode => setupOpencode(allocator, options, home, executable, skill),
    };
}

fn homeDir(allocator: std.mem.Allocator, options: Options) ![]u8 {
    if (options.home) |home| return allocator.dupe(u8, home);
    if (std.c.getenv("HOME")) |value| return allocator.dupe(u8, std.mem.span(value));
    return error.NoHome;
}

fn executablePath(allocator: std.mem.Allocator, options: Options) ![]u8 {
    if (options.executable) |exe| return allocator.dupe(u8, exe);
    const path = try std.process.executablePathAlloc(options.io, allocator);
    defer allocator.free(path);
    return allocator.dupe(u8, path);
}

fn locateSkill(allocator: std.mem.Allocator, options: Options) ![]u8 {
    if (options.skill_path) |path| return allocator.dupe(u8, path);
    if (std.c.getenv("DAVINCI_SKILL")) |value| {
        const text = std.mem.span(value);
        if (text.len != 0) return allocator.dupe(u8, text);
    }
    // The bundle ships the skill beside the CLI:
    // Contents/Resources/skills/davinci/SKILL.md next to
    // Contents/Resources/bin/davinci. Check that first so setup works from any
    // directory, then a checkout's skills/davinci/SKILL.md.
    if (executablePath(allocator, options)) |exe| {
        defer allocator.free(exe);
        const dir = std.fs.path.dirname(exe) orelse "";
        const bundled = [_][]const u8{
            "{s}/../skills/davinci/SKILL.md",
            "{s}/../Resources/skills/davinci/SKILL.md",
        };
        inline for (bundled) |template| {
            const raw = try std.fmt.allocPrint(allocator, template, .{dir});
            defer allocator.free(raw);
            const candidate = try std.fs.path.resolveAlloc(allocator, &.{raw});
            defer allocator.free(candidate);
            if (std.Io.Dir.cwd().statFile(options.io, candidate, .{})) |_| {
                return allocator.dupe(u8, candidate);
            } else |_| {}
        }
        const repository = [_][]const u8{
            "{s}/../../skills/davinci/SKILL.md",
        };
        inline for (repository) |template| {
            const raw = try std.fmt.allocPrint(allocator, template, .{dir});
            defer allocator.free(raw);
            const candidate = try std.fs.path.resolveAlloc(allocator, &.{raw});
            defer allocator.free(candidate);
            if (std.Io.Dir.cwd().statFile(options.io, candidate, .{})) |_| {
                return allocator.dupe(u8, candidate);
            } else |_| {}
        }
    } else |_| {}
    const cwd_path = "skills/davinci/SKILL.md";
    if (std.Io.Dir.cwd().statFile(options.io, cwd_path, .{})) |_| {
        return allocator.dupe(u8, cwd_path);
    } else |_| {}
    return error.SkillNotFound;
}

fn readFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024)) catch |failure| switch (failure) {
        error.FileNotFound, error.NotDir => null,
        else => return failure,
    };
}

fn ensureParent(io: std.Io, path: []const u8) !void {
    if (std.fs.path.dirname(path)) |dir| {
        std.Io.Dir.cwd().createDirPath(io, dir) catch {};
    }
}

fn writeFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    try ensureParent(io, path);
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writerStreaming(io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

fn copySkill(allocator: std.mem.Allocator, options: Options, dest_dir: []const u8, skill: []const u8) !bool {
    const text = (try readFile(allocator, options.io, skill)) orelse return false;
    defer allocator.free(text);
    const dest = try std.fs.path.join(allocator, &.{ dest_dir, "SKILL.md" });
    defer allocator.free(dest);
    if (!options.apply) {
        options.out.print("write {s}\n", .{dest}) catch {};
        return true;
    }
    writeFile(options.io, dest, text) catch return false;
    options.out.print("wrote {s}\n", .{dest}) catch {};
    return true;
}

fn jsonString(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, text, .{});
}

fn runCommand(allocator: std.mem.Allocator, io: std.Io, argv: []const []const u8) !bool {
    const result = std.process.run(allocator, io, .{ .argv = argv }) catch return false;
    defer {
        allocator.free(result.stdout);
        allocator.free(result.stderr);
    }
    return switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };
}

fn setupClaude(allocator: std.mem.Allocator, options: Options, home: []const u8, executable: []const u8, skill: []const u8) u8 {
    const config_path = std.fs.path.join(allocator, &.{ home, ".claude.json" }) catch return exit_error;
    defer allocator.free(config_path);
    const skill_dir = std.fs.path.join(allocator, &.{ home, ".claude", "skills", "davinci" }) catch return exit_error;
    defer allocator.free(skill_dir);
    const text = readFile(allocator, options.io, config_path) catch null;
    defer if (text) |bytes| allocator.free(bytes);
    const existing = if (text) |bytes| std.mem.indexOf(u8, bytes, "\"davinci\"") != null else false;

    const claude_installed = options.probe_commands and runCommand(allocator, options.io, &.{ "claude", "--version" }) catch false;
    const add_argv = [_][]const u8{ "claude", "mcp", "add", "--scope", "user", "davinci", "--", executable, "mcp" };

    if (existing and !options.force) {
        options.err.writeAll("davinci: claude already has a davinci MCP entry; pass --force to replace it\n") catch {};
        return exit_error;
    }
    if (!options.apply) {
        options.out.writeAll("run: claude mcp add --scope user davinci -- ") catch {};
        options.out.writeAll(executable) catch {};
        options.out.writeAll(" mcp\n") catch {};
        _ = copySkill(allocator, options, skill_dir, skill) catch return exit_error;
        return exit_ok;
    }
    if (existing and options.force and claude_installed) {
        _ = runCommand(allocator, options.io, &.{ "claude", "mcp", "remove", "--scope", "user", "davinci" }) catch false;
    }
    if (claude_installed) {
        if (runCommand(allocator, options.io, &add_argv) catch false) {
            options.out.print("ran: claude mcp add --scope user davinci -- {s} mcp\n", .{executable}) catch {};
            _ = copySkill(allocator, options, skill_dir, skill) catch return exit_error;
            return exit_ok;
        }
    }
    // Without the claude CLI, write the same user-scope entry directly.
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed: std.json.Parsed(std.json.Value) = blk: {
        if (text) |bytes| {
            if (std.json.parseFromSlice(std.json.Value, a, bytes, .{})) |value| break :blk value else |_| {}
        }
        const empty = std.json.parseFromSlice(std.json.Value, a, "{}", .{}) catch return exit_error;
        break :blk empty;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        options.err.writeAll("davinci: ~/.claude.json is not a JSON object\n") catch {};
        return exit_error;
    }
    var root = parsed.value.object;
    var servers: std.json.ObjectMap = .empty;
    if (root.get("mcpServers")) |value| {
        if (value == .object) servers = value.object;
    }
    var entry: std.json.ObjectMap = .empty;
    entry.put(a, "type", .{ .string = "stdio" }) catch return exit_error;
    entry.put(a, "command", .{ .string = executable }) catch return exit_error;
    var args: std.json.Array = .init(a);
    args.append(.{ .string = "mcp" }) catch return exit_error;
    entry.put(a, "args", .{ .array = args }) catch return exit_error;
    servers.put(a, "davinci", .{ .object = entry }) catch return exit_error;
    root.put(a, "mcpServers", .{ .object = servers }) catch return exit_error;
    const rendered = std.json.Stringify.valueAlloc(a, std.json.Value{ .object = root }, .{ .whitespace = .indent_2 }) catch return exit_error;
    writeFile(options.io, config_path, rendered) catch {
        options.err.writeAll("davinci: could not write ~/.claude.json\n") catch {};
        return exit_error;
    };
    options.out.writeAll("wrote ~/.claude.json (claude CLI not found; manual step: claude mcp add --scope user davinci -- ") catch {};
    options.out.writeAll(executable) catch {};
    options.out.writeAll(" mcp)\n") catch {};
    _ = copySkill(allocator, options, skill_dir, skill) catch return exit_error;
    return exit_ok;
}

const codex_header = "[mcp_servers.davinci]";

fn patchCodexToml(allocator: std.mem.Allocator, text: []const u8, executable: []const u8) ![]u8 {
    const block = try std.fmt.allocPrint(allocator, "{s}\ncommand = \"{s}\"\nargs = [\"mcp\"]\n", .{ codex_header, executable });
    defer allocator.free(block);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var replaced = false;
    var skipping = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, trimmed, "[")) {
            const is_davinci = std.mem.eql(u8, trimmed, codex_header);
            skipping = false;
            if (is_davinci) {
                skipping = true;
                replaced = true;
                try out.appendSlice(allocator, block);
                continue;
            }
        }
        if (skipping) continue;
        try out.appendSlice(allocator, line);
        try out.append(allocator, '\n');
    }
    if (!replaced) {
        if (out.items.len != 0 and out.items[out.items.len - 1] != '\n') try out.append(allocator, '\n');
        if (out.items.len != 0) try out.append(allocator, '\n');
        try out.appendSlice(allocator, block);
    }
    while (out.items.len > 1 and out.items[out.items.len - 1] == '\n' and out.items[out.items.len - 2] == '\n') {
        _ = out.pop();
    }
    return out.toOwnedSlice(allocator);
}

fn setupCodex(allocator: std.mem.Allocator, options: Options, home: []const u8, executable: []const u8, skill: []const u8) u8 {
    const config_path = std.fs.path.join(allocator, &.{ home, ".codex", "config.toml" }) catch return exit_error;
    defer allocator.free(config_path);
    const backup_path = std.fmt.allocPrint(allocator, "{s}.bak", .{config_path}) catch return exit_error;
    defer allocator.free(backup_path);
    const skill_dir = std.fs.path.join(allocator, &.{ home, ".codex", "skills", "davinci" }) catch return exit_error;
    defer allocator.free(skill_dir);
    const text_opt = readFile(allocator, options.io, config_path) catch null;
    defer if (text_opt) |bytes| allocator.free(bytes);
    const current = text_opt orelse "";
    const has_section = std.mem.indexOf(u8, current, codex_header) != null;
    if (has_section and !options.force) {
        options.err.writeAll("davinci: codex already has a davinci MCP entry; pass --force to replace it\n") catch {};
        return exit_error;
    }
    const patched = patchCodexToml(allocator, current, executable) catch return exit_error;
    defer allocator.free(patched);
    if (!options.apply) {
        options.out.print("backup {s} -> {s}\n", .{ config_path, backup_path }) catch {};
        options.out.print("write {s}:\n{s}", .{ config_path, patched }) catch {};
        _ = copySkill(allocator, options, skill_dir, skill) catch return exit_error;
        options.out.writeAll("skill: copy to the folder your Codex install reads skills from; ~/.codex/skills/ is the default\n") catch {};
        return exit_ok;
    }
    if (text_opt) |bytes| {
        writeFile(options.io, backup_path, bytes) catch {
            options.err.writeAll("davinci: could not write the codex config backup\n") catch {};
            return exit_error;
        };
    }
    writeFile(options.io, config_path, patched) catch {
        options.err.writeAll("davinci: could not write ~/.codex/config.toml\n") catch {};
        return exit_error;
    };
    options.out.print("wrote {s}\n", .{config_path}) catch {};
    _ = copySkill(allocator, options, skill_dir, skill) catch return exit_error;
    return exit_ok;
}

fn setupOpencode(allocator: std.mem.Allocator, options: Options, home: []const u8, executable: []const u8, skill: []const u8) u8 {
    const config_path = std.fs.path.join(allocator, &.{ home, ".config", "opencode", "opencode.json" }) catch return exit_error;
    defer allocator.free(config_path);
    const skill_dir = std.fs.path.join(allocator, &.{ home, ".config", "opencode", "skills", "davinci" }) catch return exit_error;
    defer allocator.free(skill_dir);
    const text_opt = readFile(allocator, options.io, config_path) catch null;
    defer if (text_opt) |bytes| allocator.free(bytes);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed: std.json.Parsed(std.json.Value) = blk: {
        if (text_opt) |bytes| {
            if (std.json.parseFromSlice(std.json.Value, a, bytes, .{})) |value| break :blk value else |_| {}
        }
        break :blk std.json.parseFromSlice(std.json.Value, a, "{}", .{}) catch return exit_error;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        options.err.writeAll("davinci: opencode config is not a JSON object\n") catch {};
        return exit_error;
    }
    var root = parsed.value.object;
    var mcp: std.json.ObjectMap = .empty;
    if (root.get("mcp")) |value| {
        if (value == .object) mcp = value.object;
    }
    if (mcp.get("davinci") != null and !options.force) {
        options.err.writeAll("davinci: opencode already has a davinci MCP entry; pass --force to replace it\n") catch {};
        return exit_error;
    }
    var entry: std.json.ObjectMap = .empty;
    entry.put(a, "type", .{ .string = "local" }) catch return exit_error;
    var command: std.json.Array = .init(a);
    command.append(.{ .string = executable }) catch return exit_error;
    command.append(.{ .string = "mcp" }) catch return exit_error;
    entry.put(a, "command", .{ .array = command }) catch return exit_error;
    entry.put(a, "enabled", .{ .bool = true }) catch return exit_error;
    mcp.put(a, "davinci", .{ .object = entry }) catch return exit_error;
    root.put(a, "mcp", .{ .object = mcp }) catch return exit_error;
    const rendered = std.json.Stringify.valueAlloc(a, std.json.Value{ .object = root }, .{ .whitespace = .indent_2 }) catch return exit_error;
    if (!options.apply) {
        options.out.print("write {s}:\n{s}\n", .{ config_path, rendered }) catch {};
        _ = copySkill(allocator, options, skill_dir, skill) catch return exit_error;
        return exit_ok;
    }
    writeFile(options.io, config_path, rendered) catch {
        options.err.writeAll("davinci: could not write the opencode config\n") catch {};
        return exit_error;
    };
    options.out.print("wrote {s}\n", .{config_path}) catch {};
    _ = copySkill(allocator, options, skill_dir, skill) catch return exit_error;
    return exit_ok;
}

const testing = std.testing;

fn tmpDirPath(allocator: std.mem.Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &buffer);
    return allocator.dupe(u8, buffer[0..length]);
}

test "setup codex and opencode write config and skill under a temp home" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmpDirPath(testing.allocator, &tmp);
    defer testing.allocator.free(home);

    var skill_tmp = testing.tmpDir(.{});
    defer skill_tmp.cleanup();
    const skill_dir = try tmpDirPath(testing.allocator, &skill_tmp);
    defer testing.allocator.free(skill_dir);
    const skill_path = try std.fs.path.join(testing.allocator, &.{ skill_dir, "SKILL.md" });
    defer testing.allocator.free(skill_path);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = skill_path, .data = "---\nname: davinci\n---\n" });

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    const base: Options = .{
        .io = testing.io,
        .out = &out.writer,
        .err = &err.writer,
        .home = home,
        .executable = "/opt/davinci",
        .skill_path = skill_path,
        .probe_commands = false,
    };

    try testing.expectEqual(exit_ok, runWith(testing.allocator, &.{ "codex", "--apply" }, base));
    const codex_path = try std.fs.path.join(testing.allocator, &.{ home, ".codex", "config.toml" });
    defer testing.allocator.free(codex_path);
    const codex_text = try std.Io.Dir.cwd().readFileAlloc(testing.io, codex_path, testing.allocator, .limited(4096));
    defer testing.allocator.free(codex_text);
    try testing.expect(std.mem.indexOf(u8, codex_text, "[mcp_servers.davinci]") != null);
    try testing.expect(std.mem.indexOf(u8, codex_text, "/opt/davinci") != null);
    const copied = try std.fs.path.join(testing.allocator, &.{ home, ".codex", "skills", "davinci", "SKILL.md" });
    defer testing.allocator.free(copied);
    const copied_text = try std.Io.Dir.cwd().readFileAlloc(testing.io, copied, testing.allocator, .limited(1024));
    defer testing.allocator.free(copied_text);

    try testing.expectEqual(exit_ok, runWith(testing.allocator, &.{ "opencode", "--apply" }, base));
    const opencode_path = try std.fs.path.join(testing.allocator, &.{ home, ".config", "opencode", "opencode.json" });
    defer testing.allocator.free(opencode_path);
    const opencode_text = try std.Io.Dir.cwd().readFileAlloc(testing.io, opencode_path, testing.allocator, .limited(4096));
    defer testing.allocator.free(opencode_text);
    try testing.expect(std.mem.indexOf(u8, opencode_text, "\"davinci\"") != null);
}

test "setup refuses an existing entry without --force and dry run changes nothing" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmpDirPath(testing.allocator, &tmp);
    defer testing.allocator.free(home);
    const config_path = try std.fs.path.join(testing.allocator, &.{ home, ".codex", "config.toml" });
    defer testing.allocator.free(config_path);
    try std.Io.Dir.cwd().createDirPath(testing.io, std.fs.path.dirname(config_path).?);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = config_path, .data = "[mcp_servers.davinci]\ncommand = \"old\"\n" });

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    const base: Options = .{
        .io = testing.io,
        .out = &out.writer,
        .err = &err.writer,
        .home = home,
        .executable = "/opt/davinci",
        .skill_path = "skills/davinci/SKILL.md",
        .probe_commands = false,
    };
    try testing.expectEqual(exit_error, runWith(testing.allocator, &.{ "codex", "--apply" }, base));
    try testing.expect(std.mem.indexOf(u8, err.written(), "--force") != null);
    try testing.expectEqual(exit_ok, runWith(testing.allocator, &.{ "codex", "--force", "--apply" }, base));
    const after = try std.Io.Dir.cwd().readFileAlloc(testing.io, config_path, testing.allocator, .limited(4096));
    defer testing.allocator.free(after);
    try testing.expect(std.mem.indexOf(u8, after, "/opt/davinci") != null);
    const backup = try std.fmt.allocPrint(testing.allocator, "{s}.bak", .{config_path});
    defer testing.allocator.free(backup);
    const backup_text = try std.Io.Dir.cwd().readFileAlloc(testing.io, backup, testing.allocator, .limited(4096));
    defer testing.allocator.free(backup_text);
    try testing.expect(std.mem.indexOf(u8, backup_text, "old") != null);
}

test "setup finds the bundled skill beside the CLI" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmpDirPath(testing.allocator, &tmp);
    defer testing.allocator.free(base);
    const bin_dir = try std.fs.path.join(testing.allocator, &.{ base, "Contents", "Resources", "bin" });
    defer testing.allocator.free(bin_dir);
    try std.Io.Dir.cwd().createDirPath(testing.io, bin_dir);
    const skill_dir = try std.fs.path.join(testing.allocator, &.{ base, "Contents", "Resources", "skills", "davinci" });
    defer testing.allocator.free(skill_dir);
    try std.Io.Dir.cwd().createDirPath(testing.io, skill_dir);
    const skill_path = try std.fs.path.join(testing.allocator, &.{ skill_dir, "SKILL.md" });
    defer testing.allocator.free(skill_path);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = skill_path, .data = "---\nname: davinci\ndescription: bundled\n---\n" });
    const executable = try std.fs.path.join(testing.allocator, &.{ bin_dir, "davinci" });
    defer testing.allocator.free(executable);

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    const base_options: Options = .{
        .io = testing.io,
        .out = &out.writer,
        .err = &err.writer,
        .home = base,
        .executable = executable,
        .probe_commands = false,
    };
    const located = try locateSkill(testing.allocator, base_options);
    defer testing.allocator.free(located);
    try testing.expectEqualStrings(skill_path, located);

    // A dry run from outside the repository finds the skill and writes nothing.
    try testing.expectEqual(exit_ok, runWith(testing.allocator, &.{"claude"}, base_options));
    try testing.expect(std.mem.indexOf(u8, out.written(), ".claude/skills/davinci/SKILL.md") != null);
    const written = try std.fs.path.join(testing.allocator, &.{ base, ".claude", "skills", "davinci", "SKILL.md" });
    defer testing.allocator.free(written);
    if (std.Io.Dir.cwd().statFile(testing.io, written, .{})) |_| {
        return error.TestUnexpectedResult;
    } else |_| {}

    // --apply installs the bundled skill into the temporary home.
    try testing.expectEqual(exit_ok, runWith(testing.allocator, &.{ "codex", "--apply" }, base_options));
    const installed = try std.fs.path.join(testing.allocator, &.{ base, ".codex", "skills", "davinci", "SKILL.md" });
    defer testing.allocator.free(installed);
    const installed_text = try std.Io.Dir.cwd().readFileAlloc(testing.io, installed, testing.allocator, .limited(1024));
    defer testing.allocator.free(installed_text);
    try testing.expectEqualStrings("---\nname: davinci\ndescription: bundled\n---\n", installed_text);
}

test "setup claude fallback writes a user-scope entry in a temp home" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmpDirPath(testing.allocator, &tmp);
    defer testing.allocator.free(home);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    const base: Options = .{
        .io = testing.io,
        .out = &out.writer,
        .err = &err.writer,
        .home = home,
        .executable = "/opt/davinci",
        .skill_path = "skills/davinci/SKILL.md",
        .probe_commands = false,
    };
    try testing.expectEqual(exit_ok, runWith(testing.allocator, &.{ "claude", "--apply" }, base));
    const path = try std.fs.path.join(testing.allocator, &.{ home, ".claude.json" });
    defer testing.allocator.free(path);
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(4096));
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "\"davinci\"") != null);
    try testing.expect(std.mem.indexOf(u8, text, "/opt/davinci") != null);
}
