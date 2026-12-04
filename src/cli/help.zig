//! One-screen help text (`davinci help`).

const std = @import("std");

pub const text =
    \\daVinci controls sessions that keep running in the background.
    \\
    \\Usage: davinci [--json] [--on <host>] <command> [options]
    \\Commands:
    \\  new                 Create a window, tab and terminal pane
    \\  ls                  List windows, tabs and panes
    \\  attach <pane>       Attach to a pane (detach: Ctrl-\\ then d)
    \\  split <pane> [dir]  Split a pane (right, down, left, up)
    \\  close <id>          Close a pane (--tab, --window)
    \\  undo [id]           Restore the most recent close
    \\  open <url>          Open a browser pane
    \\  send <pane> <text>  Send text, or a key with --key
    \\  read <pane>         Read screen text (--history, --limit)
    \\  wait <pane>         Wait for --exit, --text or --prompt
    \\  status              Show the daemon and layout revision
    \\  stop                Stop the daemon and all sessions
    \\  doctor              Check the app's privacy identity and descriptions
    \\  help                Show this help
    \\
    \\IDs accept a short hexadecimal prefix. Options:
    \\  --json              Machine-readable output
    \\  --title <text>      new, open: window title
    \\  --tab-title <text>  new: tab title
    \\  --cwd <path>        new: pane directory
    \\  --key <key>         send: Enter, C-c, M-x
    \\  --timeout <ms>      wait: deadline (default 30000)
    \\  --bundle <path>     doctor: app bundle to inspect
    \\Exit codes: 0 ok, 1 error, 2 usage, 3 not found, 4 timeout
;

pub fn write(writer: *std.Io.Writer) !void {
    try writer.writeAll(text);
}

test "help stays one screen" {
    const lines = std.mem.count(u8, text, "\n");
    try std.testing.expect(lines <= 28);
    try std.testing.expect(std.mem.indexOf(u8, text, "davinci") != null);
}
