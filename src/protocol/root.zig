//! Wire format: frame encode, decode and limits (docs/protocol.md).
//!
//! Transport-neutral: works on byte slices and `std.Io.Writer`, never on
//! descriptors or sockets. Imports no other daVinci module; build.zig does
//! not provide them.

const std = @import("std");

/// Lets dependent modules prove the import resolves (see build.zig).
pub const module_name = "protocol";

pub const limits = @import("limits.zig");
pub const binary = @import("binary.zig");
pub const control = @import("control.zig");
pub const compression = @import("compression.zig");
pub const handshake = @import("handshake.zig");

const frame = @import("frame.zig");
pub const snapshot_prefix_only = frame.snapshot_prefix_only;
pub const snapshot_compressed = frame.snapshot_compressed;
pub const header_len = frame.header_len;
pub const MessageType = frame.MessageType;
pub const Header = frame.Header;
pub const HeaderError = frame.HeaderError;
pub const decodeHeader = frame.decodeHeader;

const decoder = @import("decoder.zig");
pub const Decoder = decoder.Decoder;
pub const Frame = decoder.Frame;
pub const DecodeError = decoder.Error;

pub const encoder = @import("encoder.zig");
pub const Outgoing = encoder.Outgoing;
pub const EncodeError = encoder.Error;
pub const encode = encoder.encode;
pub const encodeHeader = encoder.encodeHeader;
pub const encodedLen = encoder.encodedLen;
pub const write = encoder.write;

test {
    std.testing.refAllDecls(@This());
    _ = frame;
    _ = decoder;
    _ = @import("handshake.zig");
    _ = @import("binary-test.zig");
    _ = @import("control-test.zig");
    _ = @import("handshake-test.zig");
    _ = @import("flow-test.zig");
}
