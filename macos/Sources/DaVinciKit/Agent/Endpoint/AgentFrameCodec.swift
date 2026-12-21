import Foundation

/// The frame types the app endpoint accepts (docs/protocol.md#app-endpoint).
/// Only control frames cross this socket; any other type closes the
/// connection.
public enum AgentFrameType: UInt8, Sendable, Equatable {
    case hello = 1
    case welcome = 2
    case request = 3
    case response = 4
    case event = 5
    case resync = 23
}

/// The fixed 24-byte header shared with the daemon protocol, decoded field by
/// field from little-endian bytes. Nothing is ever cast from the wire.
public struct AgentFrameHeader: Equatable, Sendable {
    public var payloadLength: UInt32
    public var type: AgentFrameType
    public var flags: UInt8
    public var streamID: UInt64
    public var sequence: UInt64

    public static let byteLength = 24

    public init(
        payloadLength: UInt32,
        type: AgentFrameType,
        flags: UInt8 = 0,
        streamID: UInt64 = 0,
        sequence: UInt64 = 0
    ) {
        self.payloadLength = payloadLength
        self.type = type
        self.flags = flags
        self.streamID = streamID
        self.sequence = sequence
    }
}

public enum AgentFrameError: Error, Equatable, Sendable {
    case truncated
    case unknownType(UInt8)
    case nonzeroFlags
    case nonzeroReserved
    case payloadTooLarge
    case nonzeroStreamID
    case nonzeroSequence
}

/// Encodes and decodes the app endpoint's frame header and payloads.
public enum AgentFrameCodec {
    public static let headerLength = 24
    /// Both directions cap a control JSON payload at 256 KiB.
    public static let payloadLimit = 256 * 1024

    public static func decodeHeader(_ bytes: Data) throws -> AgentFrameHeader {
        guard bytes.count >= headerLength else { throw AgentFrameError.truncated }
        return try bytes.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            let length =
                UInt32(b[0])
                | (UInt32(b[1]) << 8)
                | (UInt32(b[2]) << 16)
                | (UInt32(b[3]) << 24)
            let rawType = b[4]
            let flags = b[5]
            let reserved = UInt16(b[6]) | (UInt16(b[7]) << 8)
            var streamID: UInt64 = 0
            for index in 8..<16 {
                streamID |= UInt64(b[index]) << UInt64((index - 8) * 8)
            }
            var sequence: UInt64 = 0
            for index in 16..<24 {
                sequence |= UInt64(b[index]) << UInt64((index - 16) * 8)
            }
            guard reserved == 0 else { throw AgentFrameError.nonzeroReserved }
            guard let type = AgentFrameType(rawValue: rawType) else {
                throw AgentFrameError.unknownType(rawType)
            }
            guard flags == 0 else { throw AgentFrameError.nonzeroFlags }
            guard length <= UInt32(payloadLimit) else { throw AgentFrameError.payloadTooLarge }
            guard streamID == 0 else { throw AgentFrameError.nonzeroStreamID }
            guard sequence == 0 else { throw AgentFrameError.nonzeroSequence }
            return AgentFrameHeader(payloadLength: length, type: type)
        }
    }

    public static func encodeHeader(_ header: AgentFrameHeader) -> Data {
        var data = Data(count: headerLength)
        data.withUnsafeMutableBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            let length = header.payloadLength
            b[0] = UInt8(length & 0xFF)
            b[1] = UInt8((length >> 8) & 0xFF)
            b[2] = UInt8((length >> 16) & 0xFF)
            b[3] = UInt8((length >> 24) & 0xFF)
            b[4] = header.type.rawValue
            b[5] = header.flags
            b[6] = 0
            b[7] = 0
            for index in 0..<8 {
                b[8 + index] = UInt8((header.streamID >> UInt64(index * 8)) & 0xFF)
                b[16 + index] = UInt8((header.sequence >> UInt64(index * 8)) & 0xFF)
            }
        }
        return data
    }

    /// One complete frame: the 24-byte header followed by the payload.
    public static func encode(type: AgentFrameType, payload: Data) throws -> Data {
        guard payload.count <= payloadLimit else { throw AgentFrameError.payloadTooLarge }
        var frame = encodeHeader(
            AgentFrameHeader(payloadLength: UInt32(payload.count), type: type)
        )
        frame.append(payload)
        return frame
    }
}
