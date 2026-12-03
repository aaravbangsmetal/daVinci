import Foundation

/// Reads the `shortcut.<action> = "<chord>"` lines that share `config.toml`
/// with the other settings. Non-shortcut lines are ignored so this can run
/// next to the full config parser; a line that names an unknown action or a
/// malformed chord is reported with its line and does not replace the last
/// good binding.
public enum ShortcutFile {
    public static let maxBytes = 64 * 1024

    public struct Result: Equatable, Sendable {
        public let overrides: [ShortcutOverride]
        public let errors: [ShortcutConfigError]

        public init(overrides: [ShortcutOverride], errors: [ShortcutConfigError]) {
            self.overrides = overrides
            self.errors = errors
        }
    }

    public static func parse(_ data: Data) -> Result {
        var overrides: [ShortcutOverride] = []
        var errors: [ShortcutConfigError] = []
        guard data.count <= maxBytes else {
            return Result(
                overrides: [],
                errors: [
                    ShortcutConfigError(
                        line: 1,
                        reason: "file is larger than \(maxBytes) bytes"
                    )
                ]
            )
        }
        guard var text = String(data: data, encoding: .utf8) else {
            return Result(
                overrides: [],
                errors: [ShortcutConfigError(line: 1, reason: "file is not valid UTF-8")]
            )
        }
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        let normalized =
            text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var seen = Set<ShortcutAction>()

        for (offset, rawLine) in normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
        {
            let lineNumber = offset + 1
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let equals = line.firstIndex(of: "=") else { continue }

            let key = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
            guard key.hasPrefix("shortcut.") else { continue }

            let name = String(key.dropFirst("shortcut.".count))
            guard let action = ShortcutAction(rawValue: name) else {
                errors.append(
                    ShortcutConfigError(line: lineNumber, reason: "unknown action \"\(name)\"")
                )
                continue
            }
            guard seen.insert(action).inserted else {
                errors.append(
                    ShortcutConfigError(
                        line: lineNumber,
                        reason: "duplicate shortcut for \(action.title)"
                    )
                )
                continue
            }

            let rawValue = String(line[line.index(after: equals)...])
            let value = stripComment(rawValue).trimmingCharacters(in: .whitespaces)
            do {
                let binding = try binding(from: value)
                overrides.append(
                    ShortcutOverride(line: lineNumber, action: action, binding: binding)
                )
            } catch let error as ShortcutBindingError {
                errors.append(
                    ShortcutConfigError(
                        line: lineNumber,
                        reason: "shortcut.\(name) \(error.description)"
                    )
                )
            } catch {
                errors.append(
                    ShortcutConfigError(
                        line: lineNumber,
                        reason: "shortcut.\(name) could not be read"
                    )
                )
            }
        }

        return Result(overrides: overrides, errors: errors)
    }

    /// Parse, apply and return everything at once. Invalid lines are kept in
    /// `errors`; the valid ones still apply over `base`.
    public static func load(
        _ data: Data,
        over defaultRegistry: ShortcutRegistry = .defaults
    ) -> (load: ShortcutRegistryLoad, errors: [ShortcutConfigError]) {
        let result = parse(data)
        let load = defaultRegistry.applying(result.overrides)
        return (load, result.errors + load.errors)
    }

    public static func binding(from value: String) throws -> ShortcutBinding? {
        if value.lowercased() == "none" { return nil }
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else {
            throw ShortcutBindingError.notAString
        }
        let text = try unquote(value)
        if text.isEmpty || text.lowercased() == "none" { return nil }
        return try ShortcutBinding.parse(text)
    }

    private static func unquote(_ value: String) throws -> String {
        var result = ""
        var escaped = false
        for character in value.dropFirst().dropLast() {
            if escaped {
                switch character {
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                default: throw ShortcutBindingError.invalidEscape(String(character))
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                throw ShortcutBindingError.notAString
            } else {
                result.append(character)
            }
        }
        guard !escaped else { throw ShortcutBindingError.trailingEscape }
        return result
    }

    private static func stripComment(_ value: String) -> String {
        var inString = false
        var escaped = false
        for (offset, character) in value.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "#" {
                return String(value.prefix(offset))
            }
        }
        return value
    }
}
