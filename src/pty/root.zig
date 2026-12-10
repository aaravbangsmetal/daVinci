//! PTY and child-process lifecycle. Only the daemon links this module.
//!
//! Imports no other daVinci module; build.zig does not provide them.
//! Holds no global state: every PTY and child belongs to its caller.

const std = @import("std");

pub const module_name = "pty";

const pty = @import("pty.zig");
const spawn_mod = @import("spawn.zig");
const child_exit = @import("child-exit.zig");
const fd_limit = @import("fd-limit.zig");
const launcher = @import("launcher.zig");
const login_shell = @import("login-shell.zig");

pub const Pty = pty.Pty;
pub const Size = pty.Size;
pub const Step = pty.Step;
pub const Diagnostic = pty.Diagnostic;
pub const OpenError = pty.OpenError;

pub const SpawnOptions = spawn_mod.Options;
pub const SpawnError = spawn_mod.Error;
pub const Child = spawn_mod.Child;
pub const ExitStatus = child_exit.ExitStatus;
pub const reapChild = child_exit.reap;
pub const abortChild = child_exit.abort;
pub const spawn = spawn_mod.spawn;
pub const LoginShellOptions = login_shell.Options;
pub const spawnLoginShell = login_shell.spawn;
pub const default_path = login_shell.default_path;
pub const allowsInherited = login_shell.allowsInherited;
pub const localeFromInherited = login_shell.localeFromInherited;
pub const launcher_argument = launcher.argument;
pub const runLauncher = launcher.run;

pub const FdLimit = fd_limit.FdLimit;
pub const raiseFdLimit = fd_limit.raiseFdLimit;

pub const ProcessFacts = @import("process-facts.zig").Facts;
pub const termination = @import("termination.zig");

test {
    _ = login_shell;
    _ = @import("sys.zig");
    _ = @import("spawn-test.zig");
    _ = @import("process-facts-test.zig");
    _ = @import("termination-test.zig");
}

test "module builds" {
    try std.testing.expectEqualStrings("pty", module_name);
}
