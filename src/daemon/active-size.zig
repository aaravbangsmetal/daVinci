//! Per-pane authoritative size policy (docs/phases.md P5.6).
//!
//! Many views may show one pane. The view that last sent a key, click or paste
//! owns the size; moving the pointer, scrolling or focusing a window never
//! changes it. Live changes are throttled to one PTY resize per interval, and
//! the latest requested size always reaches the PTY even when no later event
//! arrives to flush it.
//!
//! The owner keeps each view's declared size and passes it with every event.
//! That keeps this policy free of per-view storage and bounds: a detached or
//! never-active view cannot leave a stale size behind.

const std = @import("std");

/// A terminal size in cells. Pixel dimensions are not part of the PTY size
/// policy; the renderer owns cell geometry.
pub const Size = struct {
    cols: u16,
    rows: u16,

    pub fn eql(a: Size, b: Size) bool {
        return a.cols == b.cols and a.rows == b.rows;
    }
};

/// Identifies one view of a pane for as long as it exists. A subscription
/// stream ID is scoped to its connection, so the owner must combine the
/// connection identity with the stream ID; a bare stream ID would collide
/// between clients.
pub const ViewId = struct {
    connection: u64,
    stream: u64,
};

/// Input that makes its view the size owner. Focus and pointer motion are
/// deliberately absent; they must not call `input`.
pub const Activation = enum { key, click, paste };

/// At most one PTY resize per interval. 16 ms matches a 60 Hz frame, so a drag
/// produces at most one terminal resize per displayed frame.
pub const coalesce_ms: u64 = 16;

pub const Policy = struct {
    active_view: ?ViewId = null,
    committed: Size,
    desired: Size,
    pending: bool = false,
    /// Absolute monotonic milliseconds. Set only while `pending` is true.
    deadline_ms: ?u64 = null,
    /// The interval is measured from the last resize actually applied, not
    /// from the latest request. That bounds the resize rate even under a
    /// continuous stream of events.
    last_applied_ms: ?u64 = null,

    pub fn init(initial: Size) Policy {
        return .{ .committed = initial, .desired = initial };
    }

    pub fn activeView(self: *const Policy) ?ViewId {
        return self.active_view;
    }

    pub fn current(self: *const Policy) Size {
        return self.committed;
    }

    /// Records an attach and the size that must be applied before its
    /// snapshot. Attaching is an explicit view operation, so it claims size
    /// ownership immediately rather than waiting for focus or typing.
    pub fn attach(self: *Policy, view: ViewId, size: Size, now_ms: u64) Size {
        self.active_view = view;
        self.committed = size;
        self.desired = size;
        self.pending = false;
        self.deadline_ms = null;
        self.last_applied_ms = now_ms;
        return size;
    }

    /// A key, click or paste. The event's view becomes the size owner and its
    /// latest declared size is applied on the next allowed turn.
    pub fn input(self: *Policy, view: ViewId, activation: Activation, size: Size, now_ms: u64) void {
        _ = activation;
        self.active_view = view;
        self.request(size, now_ms);
    }

    /// A live view-size change. It only matters for the active view; an
    /// inactive view's resize is remembered by its owner and applied if that
    /// view later sends input. This is what prevents two windows from
    /// fighting over the PTY size.
    pub fn resize(self: *Policy, view: ViewId, size: Size, now_ms: u64) void {
        if (!self.isActive(view)) return;
        self.request(size, now_ms);
    }

    /// Focus changes never claim size ownership and never schedule a resize.
    pub fn focus(self: *Policy, view: ViewId) void {
        _ = self;
        _ = view;
    }

    /// Removes a view. If it owned the size, the current size stays until
    /// another view sends input, matching the failure boundary in
    /// docs/architecture.md.
    pub fn detach(self: *Policy, view: ViewId) void {
        if (!self.isActive(view)) return;
        self.active_view = null;
        self.desired = self.committed;
        self.pending = false;
        self.deadline_ms = null;
    }

    /// Absolute time when the owner must call `flush`, or null when nothing
    /// is pending. A service adds this to its other deadlines and wakes even
    /// when no socket or PTY event follows the last resize.
    pub fn nextDeadline(self: *const Policy) ?u64 {
        if (!self.pending) return null;
        return self.deadline_ms;
    }

    /// Applies the newest desired size once its interval opens. Returns null
    /// before the deadline, or when the latest request returned to the
    /// committed size. The caller must then resize the PTY and publish the
    /// ordered RESIZE event.
    pub fn flush(self: *Policy, now_ms: u64) ?Size {
        if (!self.pending) return null;
        const deadline = self.deadline_ms orelse return null;
        if (now_ms < deadline) return null;

        self.pending = false;
        self.deadline_ms = null;
        if (self.desired.eql(self.committed)) return null;

        self.committed = self.desired;
        self.last_applied_ms = now_ms;
        return self.committed;
    }

    fn isActive(self: *const Policy, view: ViewId) bool {
        const active = self.active_view orelse return false;
        return active.connection == view.connection and active.stream == view.stream;
    }

    fn request(self: *Policy, size: Size, now_ms: u64) void {
        if (self.pending and size.eql(self.desired)) return;
        self.desired = size;
        if (size.eql(self.committed)) {
            // A drag that ends where it started needs no PTY resize at all.
            self.pending = false;
            self.deadline_ms = null;
            return;
        }
        if (self.pending) return; // Keep the earliest deadline; newest size wins.

        self.pending = true;
        self.deadline_ms = if (self.last_applied_ms) |last|
            @max(now_ms, last +| coalesce_ms)
        else
            now_ms;
    }
};
