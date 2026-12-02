//! Versioned, atomic on-disk state.
//!
//! `snapshot` produces an owned copy of the live model for a disk worker,
//! `decode` validates untrusted JSON into a fresh model, `store` reads and
//! writes it atomically, and `debounce` owns the save deadline. Only the
//! visible layout is stored; terminal history is out of scope.

const std = @import("std");

pub const module_name = "persist";

pub const snapshot = @import("snapshot.zig");
pub const decode = @import("decode.zig");
pub const debounce = @import("debounce.zig");
pub const store = @import("store.zig");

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

test {
    _ = snapshot;
    _ = decode;
    _ = debounce;
    _ = store;
    _ = @import("decode-test.zig");
}
