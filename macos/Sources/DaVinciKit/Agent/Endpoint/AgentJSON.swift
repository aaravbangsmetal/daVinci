import Foundation

public enum AgentJSONError: Error, Equatable, Sendable {
    case payloadTooLarge
    case invalidUTF8
    case invalidJSON
    case notObject
    case tooDeep
    case duplicateKey
    case trailingData
}

/// A parsed root object plus the raw spelling of its top-level number tokens,
/// so 64-bit unsigned fields such as `request_id` never pass through a Double.
public struct AgentJSONDocument: Sendable {
    public let value: JSONValue
    public let topLevelNumbers: [String: String]

    public init(value: JSONValue, topLevelNumbers: [String: String] = [:]) {
        self.value = value
        self.topLevelNumbers = topLevelNumbers
    }
}

/// The control JSON grammar (docs/protocol.md#control-json): UTF-8 objects
/// only, at most 16 objects or arrays counting the root as one, decoded
/// duplicate member names rejected, and no coercion between types.
public enum AgentJSON {
    public static let maxBytes = 256 * 1024
    public static let maxDepth = 16

    public static func parseObject(_ data: Data) throws -> JSONValue {
        try parseObjectWithTokens(data).value
    }

    public static func parseObjectWithTokens(_ data: Data) throws -> AgentJSONDocument {
        guard data.count <= maxBytes else { throw AgentJSONError.payloadTooLarge }
        guard String(data: data, encoding: .utf8) != nil else {
            throw AgentJSONError.invalidUTF8
        }
        var parser = Parser(bytes: [UInt8](data))
        let value = try parser.parseDocument()
        return AgentJSONDocument(value: value, topLevelNumbers: parser.topLevelNumbers)
    }

    public static func encode(_ value: JSONValue) -> Data {
        var out: [UInt8] = []
        write(value, to: &out)
        return Data(out)
    }

    /// Renders a JSON string literal, escaping quotes, backslashes and control
    /// characters. Non-ASCII text is written as UTF-8.
    public static func encodeString(_ text: String) -> Data {
        var out: [UInt8] = []
        writeString(text, to: &out)
        return Data(out)
    }

    private static func write(_ value: JSONValue, to out: inout [UInt8]) {
        switch value {
        case .null:
            out.append(contentsOf: Array("null".utf8))
        case .bool(let flag):
            out.append(contentsOf: Array((flag ? "true" : "false").utf8))
        case .number(let number):
            writeNumber(number, to: &out)
        case .string(let text):
            writeString(text, to: &out)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                write(item, to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let members):
            out.append(UInt8(ascii: "{"))
            for (index, key) in members.keys.sorted().enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                writeString(key, to: &out)
                out.append(UInt8(ascii: ":"))
                write(members[key] ?? .null, to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func writeNumber(_ number: Double, to out: inout [UInt8]) {
        guard number.isFinite else {
            out.append(contentsOf: Array("null".utf8))
            return
        }
        if number == number.rounded(), abs(number) < 9_007_199_254_740_992 {
            out.append(contentsOf: Array(String(Int64(number)).utf8))
        } else {
            out.append(contentsOf: Array(String(number).utf8))
        }
    }

    private static func writeString(_ text: String, to out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22:
                out.append(contentsOf: Array("\\\"".utf8))
            case 0x5C:
                out.append(contentsOf: Array("\\\\".utf8))
            case 0x08:
                out.append(contentsOf: Array("\\b".utf8))
            case 0x0C:
                out.append(contentsOf: Array("\\f".utf8))
            case 0x0A:
                out.append(contentsOf: Array("\\n".utf8))
            case 0x0D:
                out.append(contentsOf: Array("\\r".utf8))
            case 0x09:
                out.append(contentsOf: Array("\\t".utf8))
            case 0x00..<0x20:
                let hex = String(scalar.value, radix: 16)
                out.append(contentsOf: Array("\\u".utf8))
                out.append(contentsOf: Array(String(repeating: "0", count: 4 - hex.count).utf8))
                out.append(contentsOf: Array(hex.utf8))
            default:
                out.append(contentsOf: Array(String(scalar).utf8))
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        var topLevelNumbers: [String: String] = [:]

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func parseDocument() throws -> JSONValue {
            skipWhitespace()
            guard index < bytes.count else { throw AgentJSONError.invalidJSON }
            guard bytes[index] == UInt8(ascii: "{") else { throw AgentJSONError.notObject }
            let value = try parseObject(depth: 1, recordNumbers: true)
            skipWhitespace()
            guard index == bytes.count else { throw AgentJSONError.trailingData }
            return value
        }

        mutating func skipWhitespace() {
            while index < bytes.count {
                switch bytes[index] {
                case 0x20, 0x09, 0x0A, 0x0D:
                    index += 1
                default:
                    return
                }
            }
        }

        mutating func parseValue(depth: Int) throws -> JSONValue {
            guard index < bytes.count else { throw AgentJSONError.invalidJSON }
            switch bytes[index] {
            case UInt8(ascii: "{"):
                guard depth + 1 <= AgentJSON.maxDepth else { throw AgentJSONError.tooDeep }
                return try parseObject(depth: depth + 1, recordNumbers: false)
            case UInt8(ascii: "["):
                guard depth + 1 <= AgentJSON.maxDepth else { throw AgentJSONError.tooDeep }
                return try parseArray(depth: depth + 1)
            case UInt8(ascii: "\""):
                return .string(try parseString())
            case UInt8(ascii: "t"):
                try expectLiteral("true")
                return .bool(true)
            case UInt8(ascii: "f"):
                try expectLiteral("false")
                return .bool(false)
            case UInt8(ascii: "n"):
                try expectLiteral("null")
                return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                return .number(try parseNumber().value)
            default:
                throw AgentJSONError.invalidJSON
            }
        }

        mutating func parseObject(depth: Int, recordNumbers: Bool) throws -> JSONValue {
            index += 1
            var members: [String: JSONValue] = [:]
            skipWhitespace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                index += 1
                return .object(members)
            }
            while true {
                skipWhitespace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else {
                    throw AgentJSONError.invalidJSON
                }
                let key = try parseString()
                guard members[key] == nil else { throw AgentJSONError.duplicateKey }
                skipWhitespace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else {
                    throw AgentJSONError.invalidJSON
                }
                index += 1
                skipWhitespace()
                if recordNumbers, index < bytes.count,
                   bytes[index] == UInt8(ascii: "-") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index])
                {
                    let start = index
                    let parsed = try parseNumber()
                    topLevelNumbers[key] = String(decoding: bytes[start..<index], as: UTF8.self)
                    members[key] = .number(parsed.value)
                } else {
                    members[key] = try parseValue(depth: depth)
                }
                skipWhitespace()
                guard index < bytes.count else { throw AgentJSONError.invalidJSON }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                    continue
                }
                if bytes[index] == UInt8(ascii: "}") {
                    index += 1
                    return .object(members)
                }
                throw AgentJSONError.invalidJSON
            }
        }

        mutating func parseArray(depth: Int) throws -> JSONValue {
            index += 1
            var items: [JSONValue] = []
            skipWhitespace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            }
            while true {
                skipWhitespace()
                items.append(try parseValue(depth: depth))
                skipWhitespace()
                guard index < bytes.count else { throw AgentJSONError.invalidJSON }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                    continue
                }
                if bytes[index] == UInt8(ascii: "]") {
                    index += 1
                    return .array(items)
                }
                throw AgentJSONError.invalidJSON
            }
        }

        mutating func parseString() throws -> String {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else {
                throw AgentJSONError.invalidJSON
            }
            index += 1
            var scalars = String.UnicodeScalarView()
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: "\"") {
                    index += 1
                    return String(scalars)
                }
                if byte == UInt8(ascii: "\\") {
                    index += 1
                    guard index < bytes.count else { throw AgentJSONError.invalidJSON }
                    let escape = bytes[index]
                    index += 1
                    switch escape {
                    case UInt8(ascii: "\""): scalars.append("\"")
                    case UInt8(ascii: "\\"): scalars.append("\\")
                    case UInt8(ascii: "/"): scalars.append("/")
                    case UInt8(ascii: "b"): scalars.append(UnicodeScalar(0x08))
                    case UInt8(ascii: "f"): scalars.append(UnicodeScalar(0x0C))
                    case UInt8(ascii: "n"): scalars.append(UnicodeScalar(0x0A))
                    case UInt8(ascii: "r"): scalars.append(UnicodeScalar(0x0D))
                    case UInt8(ascii: "t"): scalars.append(UnicodeScalar(0x09))
                    case UInt8(ascii: "u"):
                        let first = try parseHex4()
                        if (0xD800...0xDBFF).contains(first) {
                            guard index + 1 < bytes.count,
                                  bytes[index] == UInt8(ascii: "\\"),
                                  bytes[index + 1] == UInt8(ascii: "u")
                            else { throw AgentJSONError.invalidJSON }
                            index += 2
                            let second = try parseHex4()
                            guard (0xDC00...0xDFFF).contains(second) else {
                                throw AgentJSONError.invalidJSON
                            }
                            let combined =
                                0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
                            guard let scalar = UnicodeScalar(combined) else {
                                throw AgentJSONError.invalidJSON
                            }
                            scalars.append(scalar)
                        } else if (0xDC00...0xDFFF).contains(first) {
                            throw AgentJSONError.invalidJSON
                        } else {
                            guard let scalar = UnicodeScalar(first) else {
                                throw AgentJSONError.invalidJSON
                            }
                            scalars.append(scalar)
                        }
                    default:
                        throw AgentJSONError.invalidJSON
                    }
                    continue
                }
                guard byte >= 0x20 else { throw AgentJSONError.invalidJSON }
                if byte < 0x80 {
                    scalars.append(UnicodeScalar(byte))
                    index += 1
                    continue
                }
                let length: Int
                switch byte {
                case 0xC2...0xDF: length = 2
                case 0xE0...0xEF: length = 3
                case 0xF0...0xF4: length = 4
                default: throw AgentJSONError.invalidJSON
                }
                guard index + length <= bytes.count else { throw AgentJSONError.invalidJSON }
                let slice = bytes[index..<(index + length)]
                guard let decoded = String(bytes: slice, encoding: .utf8),
                      decoded.unicodeScalars.count == 1
                else { throw AgentJSONError.invalidJSON }
                scalars.append(decoded.unicodeScalars.first!)
                index += length
            }
            throw AgentJSONError.invalidJSON
        }

        mutating func parseHex4() throws -> UInt32 {
            guard index + 4 <= bytes.count else { throw AgentJSONError.invalidJSON }
            var value: UInt32 = 0
            for offset in 0..<4 {
                let byte = bytes[index + offset]
                let digit: UInt32
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt32(byte - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(byte - UInt8(ascii: "a")) + 10
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(byte - UInt8(ascii: "A")) + 10
                default: throw AgentJSONError.invalidJSON
                }
                value = (value << 4) | digit
            }
            index += 4
            return value
        }

        mutating func parseNumber() throws -> (value: Double, token: String) {
            let start = index
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard index < bytes.count else { throw AgentJSONError.invalidJSON }
            if bytes[index] == UInt8(ascii: "0") {
                index += 1
                if index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                    throw AgentJSONError.invalidJSON
                }
            } else if (UInt8(ascii: "1")...UInt8(ascii: "9")).contains(bytes[index]) {
                while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                    index += 1
                }
            } else {
                throw AgentJSONError.invalidJSON
            }
            if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                guard index < bytes.count,
                      (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index])
                else { throw AgentJSONError.invalidJSON }
                while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                    index += 1
                }
            }
            if index < bytes.count,
               bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E")
            {
                index += 1
                if index < bytes.count,
                   bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-")
                {
                    index += 1
                }
                guard index < bytes.count,
                      (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index])
                else { throw AgentJSONError.invalidJSON }
                while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                    index += 1
                }
            }
            let token = String(decoding: bytes[start..<index], as: UTF8.self)
            guard let value = Double(token), value.isFinite else {
                throw AgentJSONError.invalidJSON
            }
            return (value, token)
        }

        mutating func expectLiteral(_ literal: String) throws {
            let expected = Array(literal.utf8)
            guard index + expected.count <= bytes.count else {
                throw AgentJSONError.invalidJSON
            }
            for offset in 0..<expected.count where bytes[index + offset] != expected[offset] {
                throw AgentJSONError.invalidJSON
            }
            index += expected.count
        }
    }
}

public extension AgentJSONDocument {
    /// A required unsigned 64-bit integer field written as a decimal JSON
    /// integer token with no sign, fraction or exponent.
    func unsignedInteger(_ name: String) -> UInt64? {
        guard let token = topLevelNumbers[name],
              !token.isEmpty,
              token.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = UInt64(token)
        else { return nil }
        return value
    }
}
