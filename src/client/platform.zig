//! What the client core can do on the platform it is built for.

const builtin = @import("builtin");

/// iOS does not let an app start a child process, so there is no `ssh` there.
pub const has_ssh_process = builtin.target.os.tag == .macos;
