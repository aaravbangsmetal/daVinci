//! Daemon aliases for the protocol HELLO/WELCOME codec.
//!
//! The wire types and validation live in `src/protocol/handshake.zig` so the
//! codec stays transport-neutral. The daemon adds only its pinned engine build
//! identifier.

const std = @import("std");
const protocol = @import("protocol");

pub const codec = protocol.handshake;

pub const version = codec.version;
pub const version_min = codec.version_min;
pub const version_max = codec.version_max;
pub const ClientKind = codec.ClientKind;
pub const Limits = codec.Limits;
pub const Hello = codec.Hello;
pub const HelloOffer = codec.HelloOffer;
pub const Welcome = codec.Welcome;
pub const DecodedWelcome = codec.DecodedWelcome;
pub const Error = codec.Error;
pub const decodeHello = codec.decodeHello;
pub const decodeWelcome = codec.decodeWelcome;
pub const selectVersion = codec.selectVersion;
pub const validateWelcome = codec.validateWelcome;
pub const engineMatches = codec.engineMatches;
pub const enginesEqual = codec.enginesEqual;
pub const encodeHello = codec.encodeHello;
pub const encodeWelcome = codec.encodeWelcome;
pub const validEngineId = codec.validEngineId;
pub const validLimits = codec.validLimits;

/// The pinned libghostty-vt release in build.zig.zon. Both endpoints compare
/// the full string; only equal values may open a terminal stream.
pub const default_engine_build_id = "libghostty-vt-1.0.2";

test "the default engine identifier is a valid EngineId" {
    try std.testing.expect(validEngineId(default_engine_build_id));
}
