//! Every fixed bound from docs/phases.md "Fixed limits", in one place.
//!
//! Change a value only with a measurement, and update the table in the same
//! change. Sizes are bytes, durations are milliseconds.

const std = @import("std");

const kib = 1024;
const mib = 1024 * kib;

/// Bytes read from one pane's PTY per loop turn before rotating to the next pane.
pub const pty_read_budget = 64 * kib;

pub const frame_payload_max = 1 * mib;
pub const snapshot_chunk_max = 64 * kib;

pub const control_json_max = 256 * kib;
pub const control_json_depth_max = 16;

pub const live_queue_per_subscription_max = 4 * mib;
pub const live_queue_per_client_max = 16 * mib;

pub const pending_input_per_pane_max = 16 * mib;
pub const pending_replies_per_pane_max = 1 * mib;

pub const parser_continuation_max = 1 * mib;

/// Before compression and eviction.
pub const scrollback_per_pane_max = 10 * mib;
/// Before compression and eviction.
pub const scrollback_total_max = 512 * mib;

pub const image_data_per_pane_max = 64 * mib;

pub const clients_max = 64;
pub const windows_max = 64;
pub const tabs_max = 512;
/// macOS allows 511 PTYs system-wide; this leaves room for other software.
pub const panes_max = 256;

pub const split_depth_max = 32;

pub const title_max = 1 * kib;
pub const path_max = 4 * kib;
pub const url_max = 8 * kib;

pub const clipboard_bytes_max = 64 * kib;
pub const clipboard_mime_max = 128;
pub const clipboard_parts_max = 8;
/// 4-byte header, at most 8 part headers (8 bytes each), and 64 KiB of
/// combined MIME and payload bytes.
pub const clipboard_payload_max = 4 + clipboard_parts_max * 8 + clipboard_bytes_max;

pub const columns_min = 2;
pub const columns_max = 2000;
pub const rows_min = 1;
pub const rows_max = 1000;

pub const handshake_deadline_ms = 2 * std.time.ms_per_s;
pub const partial_frame_deadline_ms = 10 * std.time.ms_per_s;

pub const undo_close_grace_ms = 30 * std.time.ms_per_s;
pub const hangup_to_kill_delay_ms = 5 * std.time.ms_per_s;

/// Text only, per pane.
pub const saved_history_per_pane_max = 2 * mib;

/// Adaptive between these bounds.
pub const remote_output_window_min = 64 * kib;
pub const remote_output_window_max = 4 * mib;

/// Unproven until P17.10.
pub const machines_max = 64;

/// Doubles after each attempt up to the maximum.
pub const resync_backoff_initial_ms = 250;
pub const resync_backoff_max_ms = 2 * std.time.ms_per_s;

const testing = std.testing;

test "values match the fixed limits table" {
    try testing.expectEqual(65536, pty_read_budget);
    try testing.expectEqual(1048576, frame_payload_max);
    try testing.expectEqual(65536, snapshot_chunk_max);
    try testing.expectEqual(262144, control_json_max);
    try testing.expectEqual(16, control_json_depth_max);
    try testing.expectEqual(4194304, live_queue_per_subscription_max);
    try testing.expectEqual(16777216, live_queue_per_client_max);
    try testing.expectEqual(16777216, pending_input_per_pane_max);
    try testing.expectEqual(1048576, pending_replies_per_pane_max);
    try testing.expectEqual(1048576, parser_continuation_max);
    try testing.expectEqual(10485760, scrollback_per_pane_max);
    try testing.expectEqual(536870912, scrollback_total_max);
    try testing.expectEqual(67108864, image_data_per_pane_max);
    try testing.expectEqual(64, clients_max);
    try testing.expectEqual(64, windows_max);
    try testing.expectEqual(512, tabs_max);
    try testing.expectEqual(256, panes_max);
    try testing.expectEqual(32, split_depth_max);
    try testing.expectEqual(1024, title_max);
    try testing.expectEqual(4096, path_max);
    try testing.expectEqual(8192, url_max);
    try testing.expectEqual(65536, clipboard_bytes_max);
    try testing.expectEqual(128, clipboard_mime_max);
    try testing.expectEqual(8, clipboard_parts_max);
    try testing.expectEqual(65604, clipboard_payload_max);
    try testing.expectEqual(2, columns_min);
    try testing.expectEqual(2000, columns_max);
    try testing.expectEqual(1, rows_min);
    try testing.expectEqual(1000, rows_max);
    try testing.expectEqual(2000, handshake_deadline_ms);
    try testing.expectEqual(10000, partial_frame_deadline_ms);
    try testing.expectEqual(30000, undo_close_grace_ms);
    try testing.expectEqual(5000, hangup_to_kill_delay_ms);
    try testing.expectEqual(2097152, saved_history_per_pane_max);
    try testing.expectEqual(65536, remote_output_window_min);
    try testing.expectEqual(4194304, remote_output_window_max);
    try testing.expectEqual(64, machines_max);
    try testing.expectEqual(250, resync_backoff_initial_ms);
    try testing.expectEqual(2000, resync_backoff_max_ms);
}

test "limits are mutually consistent" {
    // A snapshot chunk and a full PTY read must each fit in one frame.
    try testing.expect(snapshot_chunk_max <= frame_payload_max);
    try testing.expect(pty_read_budget <= frame_payload_max);
    try testing.expect(control_json_max <= frame_payload_max);
    try testing.expect(clipboard_payload_max <= frame_payload_max);
    // A frame payload length is a u32 on the wire.
    try testing.expect(frame_payload_max <= std.math.maxInt(u32));
    // One subscription's queue cannot exceed its client's.
    try testing.expect(live_queue_per_subscription_max <= live_queue_per_client_max);
    try testing.expect(scrollback_per_pane_max <= scrollback_total_max);
    try testing.expect(remote_output_window_min <= remote_output_window_max);
    try testing.expect(remote_output_window_max <= live_queue_per_subscription_max);
    try testing.expect(columns_min <= columns_max and rows_min <= rows_max);
    // Wire sizes are u16.
    try testing.expect(columns_max <= std.math.maxInt(u16) and rows_max <= std.math.maxInt(u16));
    try testing.expect(handshake_deadline_ms < partial_frame_deadline_ms);
    try testing.expect(resync_backoff_initial_ms <= resync_backoff_max_ms);
}
