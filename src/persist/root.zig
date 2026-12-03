//! Versioned, atomic on-disk state.
//!
//! `snapshot` produces an owned copy of the live model for a disk worker,
//! `decode` validates untrusted JSON into a fresh model, `store` reads and
//! writes it atomically, `debounce` owns the layout save deadline, and
//! `history` owns bounded per-pane styled text.

const std = @import("std");

pub const module_name = "persist";

pub const snapshot = @import("snapshot.zig");
pub const decode = @import("decode.zig");
pub const debounce = @import("debounce.zig");
pub const store = @import("store.zig");
pub const history = @import("history.zig");

pub const Snapshot = snapshot.Snapshot;
pub const SaveBrowserUrl = snapshot.SaveBrowserUrl;
pub const Restored = decode.Restored;
pub const DecodeError = decode.DecodeError;
pub const Debounce = debounce.Debounce;
pub const Store = store.Store;
pub const LoadOutcome = store.LoadOutcome;
pub const LoadError = store.LoadError;
pub const SaveError = store.SaveError;
pub const max_file_bytes = store.max_file_bytes;
pub const HistoryStore = history.Store;
pub const HistoryPolicy = history.Policy;
pub const HistoryTimer = history.Timer;

test {
    _ = snapshot;
    _ = decode;
    _ = debounce;
    _ = store;
    _ = history;
    _ = @import("fault.zig");
    _ = @import("decode-test.zig");
}
