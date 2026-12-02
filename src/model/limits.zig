//! Bounds the model enforces.
//!
//! These numbers are the "Fixed limits" table in docs/phases.md. The model may
//! not import `protocol`, which owns the canonical copy, so they are repeated
//! here. Keep both identical; change them only with a measurement.

/// Open windows per daemon.
pub const max_windows: usize = 64;
/// Tabs across all windows.
pub const max_tabs: usize = 512;
/// Panes across all windows. A tab always holds a pane, so this also caps the
/// number of tabs that can exist at once below `max_tabs`.
pub const max_panes: usize = 256;
/// Splits between a tab's root and any pane.
pub const max_split_depth: usize = 32;
/// Window, tab and pane titles, in bytes.
pub const max_title_bytes: usize = 1024;
/// Working directory paths, in bytes.
pub const max_path_bytes: usize = 4096;
/// Browser pane URLs, in bytes.
pub const max_url_bytes: usize = 8192;

// Not in the "Fixed limits" table; P4.1 defines the ratio range.
pub const min_ratio: f32 = 0.05;
pub const max_ratio: f32 = 0.95;
