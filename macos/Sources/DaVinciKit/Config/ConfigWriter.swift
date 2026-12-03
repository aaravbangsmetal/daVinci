import Foundation

/// One setting to change in `config.toml`. The value is already rendered in
/// the file's syntax; `nil` removes the line. Only named keys are touched, so
/// comments, ordering and settings written by another editor survive a save.
public struct ConfigEdit: Equatable, Sendable {
    public let key: String
    public let value: String?

    public init(key: String, value: String?) {
        self.key = key
        self.value = value
    }

    public static func string(_ key: String, _ value: String) -> ConfigEdit {
        ConfigEdit(key: key, value: quote(value))
    }

    public static func boolean(_ key: String, _ value: Bool) -> ConfigEdit {
        ConfigEdit(key: key, value: value ? "true" : "false")
    }

    public static func number(_ key: String, _ value: Double) -> ConfigEdit {
        ConfigEdit(key: key, value: String(value))
    }

    public static func shortcut(_ action: ShortcutAction, _ binding: ShortcutBinding?) -> ConfigEdit {
        ConfigEdit(
            key: "shortcut.\(action.rawValue)",
            value: quote(binding?.description ?? "none")
        )
    }

    static func quote(_ value: String) -> String {
        var escaped = ""
        for character in value {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            default: escaped.append(character)
            }
        }
        return "\"\(escaped)\""
    }
}

/// A rejected save. The app keeps the current file instead of replacing an
/// external edit it could not understand.
public enum ConfigWriteError: Error, Equatable, Sendable, CustomStringConvertible {
    case read(ConfigError)
    case invalid(ConfigError)
    case write(ConfigError)
    /// Another writer kept changing the file, so no complete merge was safe.
    case busy

    public var description: String {
        switch self {
        case .read(let error), .invalid(let error), .write(let error):
            return error.description
        case .busy:
            return "the file kept changing; the edit was not saved"
        }
    }
}

/// Rewrites only the named `key = value` lines in a settings file. Everything
/// else is copied byte for byte, which is what lets a hand edit and a settings
/// change share the file without either one deleting the other.
public enum ConfigTextPatch {
    public static func applying(_ edits: [ConfigEdit], to text: String) -> String {
        guard !edits.isEmpty else { return text }

        var body = text
        let hasBOM = body.hasPrefix("\u{FEFF}")
        if hasBOM { body.removeFirst() }

        let hadTrailingNewline = body.hasSuffix("\n")
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if hadTrailingNewline, lines.last == "" {
            lines.removeLast()
        } else if body.isEmpty {
            lines.removeAll()
        }

        var remaining = Dictionary(
            edits.map { ($0.key, $0.value) },
            uniquingKeysWith: { _, last in last }
        )
        var seen = Set<String>()
        var output: [String] = []
        output.reserveCapacity(lines.count + edits.count)

        for line in lines {
            guard let key = key(in: line), let value = remaining[key] else {
                output.append(line)
                continue
            }
            seen.insert(key)
            guard let value else { continue }
            output.append(leadingWhitespace(line) + key + " = " + value)
        }

        for edit in edits {
            guard !seen.contains(edit.key) else { continue }
            seen.insert(edit.key)
            guard let value = remaining[edit.key] else { continue }
            guard let value else { continue }
            output.append("\(edit.key) = \(value)")
        }

        var result = output.joined(separator: "\n")
        if hadTrailingNewline || !output.isEmpty {
            result += "\n"
        }
        if hasBOM {
            result = "\u{FEFF}" + result
        }
        return result
    }

    private static func key(in line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
              let equals = trimmed.firstIndex(of: "=")
        else { return nil }
        let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : String(key)
    }

    private static func leadingWhitespace(_ line: String) -> String {
        String(line.prefix { $0 == " " || $0 == "\t" })
    }
}

/// Applies edits to the file on disk. It reads the current file immediately
/// before writing and folds the edit into that text, so a hand edit made while
/// the settings window is open is kept. A broken hand edit is reported and the
/// file is left alone rather than replaced with a repaired version.
public enum ConfigWriter {
    public static func write(
        _ edits: [ConfigEdit],
        to url: URL
    ) -> Result<Void, ConfigWriteError> {
        guard !edits.isEmpty else { return .success(()) }

        for _ in 0..<4 {
            let current: String?
            switch readText(at: url) {
            case .success(let text): current = text
            case .failure(let error): return .failure(error)
            }

            let base = current ?? ConfigLoader.defaultFile
            let patched = ConfigTextPatch.applying(edits, to: base)

            do {
                _ = try ConfigLoader.parse(Data(patched.utf8))
            } catch let error as ConfigError {
                return .failure(.invalid(error))
            } catch {
                return .failure(.invalid(ConfigError(line: 1, reason: "could not parse the file")))
            }

            guard patched != base else { return .success(()) }

            // A hand edit may have landed between the read and this point.
            // Re-read and merge into the newer text instead of overwriting it.
            switch readText(at: url) {
            case .success(let latest):
                guard latest == current else { continue }
            case .failure(let error):
                return .failure(error)
            }

            do {
                try ConfigFile.write(Data(patched.utf8), to: url)
                return .success(())
            } catch let error as ConfigError {
                return .failure(.write(error))
            } catch {
                return .failure(.write(ConfigError(line: 1, reason: "could not write the file")))
            }
        }

        return .failure(.busy)
    }

    private static func readText(at url: URL) -> Result<String?, ConfigWriteError> {
        switch ConfigFile.read(at: url, createIfMissing: false) {
        case .success(let data):
            guard let data else { return .success(nil) }
            guard let text = String(data: data, encoding: .utf8) else {
                return .failure(.invalid(ConfigError(line: 1, reason: "file is not valid UTF-8")))
            }
            return .success(text)
        case .failure(let error):
            return .failure(.read(error))
        }
    }
}
