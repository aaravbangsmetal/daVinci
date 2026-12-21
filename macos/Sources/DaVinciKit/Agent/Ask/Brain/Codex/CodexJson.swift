import Foundation

/// JSON line helpers for the Codex app-server wire (newline-delimited JSON).
extension JSONValue {
    var intValue: Int? {
        guard case .number(let value) = self, value.isFinite else { return nil }
        return Int(exactly: value)
    }

    /// Serializes one value as a single JSON line. Integral numbers are written
    /// as integer tokens so request IDs stay `u64` on the Codex side.
    func jsonLine() -> String {
        switch self {
        case .null:
            return "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .number(let value):
            guard value.isFinite else { return "null" }
            if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
                return String(Int64(value))
            }
            return String(value)
        case .string(let value):
            return Self.quote(value)
        case .array(let items):
            return "[" + items.map { $0.jsonLine() }.joined(separator: ",") + "]"
        case .object(let object):
            let parts = object.keys.sorted().map { key in
                Self.quote(key) + ":" + object[key]!.jsonLine()
            }
            return "{" + parts.joined(separator: ",") + "}"
        }
    }

    static func parseLine(_ line: String) -> JSONValue? {
        let data = Data(line.utf8)
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00...0x1F:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }
}
