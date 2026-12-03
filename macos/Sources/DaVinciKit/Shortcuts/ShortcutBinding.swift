import AppKit

/// The four modifiers a shortcut can use. Side-specific keys are not
/// distinguished: Command is Command whether it is the left or right key.
public struct ShortcutModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let control = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let shift = ShortcutModifiers(rawValue: 1 << 2)
    public static let command = ShortcutModifiers(rawValue: 1 << 3)

    /// Menu order: Control, Option, Shift, Command.
    public static let displayOrder: [(ShortcutModifiers, String)] = [
        (.control, "\u{2303}"),
        (.option, "\u{2325}"),
        (.shift, "\u{21E7}"),
        (.command, "\u{2318}"),
    ]

    /// Command, Control, Option, Shift, the order used in the settings file.
    public static let fileOrder: [(ShortcutModifiers, String)] = [
        (.command, "cmd"),
        (.control, "ctrl"),
        (.option, "opt"),
        (.shift, "shift"),
    ]
}

/// One key plus its modifiers. Matching compares the hardware key code and
/// the four modifiers, never the layout's characters, so a default keeps
/// working when the user switches to Dvorak or a national layout.
public struct ShortcutBinding: Hashable, Sendable, CustomStringConvertible {
    public let modifiers: ShortcutModifiers
    public let key: ShortcutKey

    public init(modifiers: ShortcutModifiers, key: ShortcutKey) {
        self.modifiers = modifiers
        self.key = key
    }

    public init(_ modifiers: ShortcutModifiers, _ key: ShortcutKey) {
        self.init(modifiers: modifiers, key: key)
    }

    /// A binding must include Command, Control or Option. Shift alone stays
    /// with the program, so a one-key rebind can never eat ordinary typing.
    public var isValid: Bool {
        !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    public var display: String {
        let symbols = ShortcutModifiers.displayOrder
            .filter { modifiers.contains($0.0) }
            .map(\.1)
            .joined()
        return symbols + key.display
    }

    /// The form written in `config.toml`, e.g. `cmd+shift+d`.
    public var description: String {
        let names = ShortcutModifiers.fileOrder
            .filter { modifiers.contains($0.0) }
            .map(\.1)
        return (names + [key.rawValue]).joined(separator: "+")
    }

    /// Builds a binding from a hardware event. Unknown keys fail, so an event
    /// can never accidentally match a binding that has no key.
    public init?(event: NSEvent) {
        guard event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged,
              let key = ShortcutKey.from(keyCode: event.keyCode)
        else {
            return nil
        }
        var modifiers: ShortcutModifiers = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self.init(modifiers: modifiers, key: key)
    }

    public func matches(event: NSEvent) -> Bool {
        ShortcutBinding(event: event) == self
    }

    /// Parses `cmd+shift+d`, `ctrl+tab` or a single key from the default file.
    /// Modifier names are case-insensitive and may appear in any order.
    public static func parse(_ text: String) throws -> ShortcutBinding {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw ShortcutBindingError.empty
        }

        let parts = trimmed.split(separator: "+", omittingEmptySubsequences: false)
        guard parts.count >= 2 else {
            throw ShortcutBindingError.missingModifier
        }
        guard let keyName = parts.last, !keyName.isEmpty else {
            throw ShortcutBindingError.missingKey
        }

        var modifiers: ShortcutModifiers = []
        for raw in parts.dropLast() {
            let token = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard !token.isEmpty else {
                throw ShortcutBindingError.invalidModifier(String(raw))
            }
            switch token {
            case "cmd", "command", "\u{2318}":
                modifiers.insert(.command)
            case "ctrl", "control", "\u{2303}":
                modifiers.insert(.control)
            case "opt", "option", "alt", "\u{2325}":
                modifiers.insert(.option)
            case "shift", "\u{21E7}":
                modifiers.insert(.shift)
            default:
                throw ShortcutBindingError.invalidModifier(token)
            }
        }

        guard let key = ShortcutKey.named(String(keyName)) else {
            throw ShortcutBindingError.unknownKey(String(keyName))
        }
        let binding = ShortcutBinding(modifiers: modifiers, key: key)
        guard binding.isValid else {
            throw ShortcutBindingError.missingModifier
        }
        return binding
    }
}

/// A rejected chord. The reason is shown verbatim in the settings error, so
/// it names what the user typed rather than an internal case.
public enum ShortcutBindingError: Error, Equatable, Sendable, CustomStringConvertible {
    case empty
    case missingKey
    case missingModifier
    case notAString
    case invalidEscape(String)
    case trailingEscape
    case invalidModifier(String)
    case unknownKey(String)

    public var description: String {
        switch self {
        case .empty:
            "a shortcut cannot be empty"
        case .missingKey:
            "a shortcut needs a key"
        case .missingModifier:
            "a shortcut must include Command, Control or Option"
        case .notAString:
            "a shortcut must be a quoted string or \"none\""
        case .invalidEscape(let name):
            "unsupported escape sequence \"\\\(name)\""
        case .trailingEscape:
            "ends with an incomplete escape"
        case .invalidModifier(let name):
            "unknown modifier \"\(name)\""
        case .unknownKey(let name):
            "unknown key \"\(name)\""
        }
    }
}
