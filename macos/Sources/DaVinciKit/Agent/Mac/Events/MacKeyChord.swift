import Carbon
import CoreGraphics
import Foundation

/// A parsed key chord such as `cmd+shift+s` or `escape`.
public struct MacKeyChord: Equatable, Sendable {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: UInt8

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)

        public var cgFlags: CGEventFlags {
            var flags: CGEventFlags = []
            if contains(.command) { flags.insert(.maskCommand) }
            if contains(.shift) { flags.insert(.maskShift) }
            if contains(.option) { flags.insert(.maskAlternate) }
            if contains(.control) { flags.insert(.maskControl) }
            return flags
        }
    }

    /// The lowercased key name or character.
    public let key: String
    public let modifiers: Modifiers

    public init(key: String, modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public static func parse(_ text: String) -> MacKeyChord? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var modifiers: Modifiers = []
        var remainder = trimmed
        while let first = remainder.first, let glyph = Self.glyphModifier(first) {
            modifiers.insert(glyph)
            remainder.removeFirst()
        }
        if remainder.hasPrefix("+") {
            remainder.removeFirst()
        }
        let parts = remainder
            .split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let rawKey = parts.last, !rawKey.isEmpty else { return nil }

        for part in parts.dropLast() {
            switch part.lowercased() {
            case "cmd", "command", "⌘":
                modifiers.insert(.command)
            case "shift", "⇧":
                modifiers.insert(.shift)
            case "opt", "option", "alt", "⌥":
                modifiers.insert(.option)
            case "ctrl", "control", "⌃":
                modifiers.insert(.control)
            default:
                return nil
            }
        }

        var key = rawKey
        if key.lowercased() == "plus" {
            key = "+"
        } else if key.count == 1, let scalar = key.unicodeScalars.first,
                  CharacterSet.uppercaseLetters.contains(scalar) {
            modifiers.insert(.shift)
            key = key.lowercased()
        } else {
            key = key.lowercased()
        }
        return MacKeyChord(key: key, modifiers: modifiers)
    }

    private static func glyphModifier(_ character: Character) -> Modifiers? {
        switch character {
        case "\u{2318}": .command
        case "\u{21E7}": .shift
        case "\u{2325}": .option
        case "\u{2303}": .control
        default: nil
        }
    }
}

/// A key code and modifiers ready to post.
public struct MacKeyStroke: Equatable, Sendable {
    public let keyCode: CGKeyCode
    public let flags: CGEventFlags

    public init(keyCode: CGKeyCode, flags: CGEventFlags) {
        self.keyCode = keyCode
        self.flags = flags
    }
}

/// Resolves a chord against the current keyboard layout. Letter, digit and
/// punctuation key codes come from `UCKeyTranslate`; only hardware-position
/// keys that every layout shares (Return, arrows, function keys) use the
/// Carbon virtual key constants directly.
public enum MacChordResolver {
    private static let specialKeys: [String: Int] = [
        "return": kVK_Return,
        "enter": kVK_Return,
        "tab": kVK_Tab,
        "space": kVK_Space,
        "delete": kVK_Delete,
        "backspace": kVK_Delete,
        "del": kVK_Delete,
        "forwarddelete": kVK_ForwardDelete,
        "escape": kVK_Escape,
        "esc": kVK_Escape,
        "left": kVK_LeftArrow,
        "arrowleft": kVK_LeftArrow,
        "right": kVK_RightArrow,
        "arrowright": kVK_RightArrow,
        "up": kVK_UpArrow,
        "arrowup": kVK_UpArrow,
        "down": kVK_DownArrow,
        "arrowdown": kVK_DownArrow,
        "home": kVK_Home,
        "end": kVK_End,
        "pageup": kVK_PageUp,
        "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4,
        "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]

    public static func specialKeyCode(_ key: String) -> CGKeyCode? {
        specialKeys[key].map { CGKeyCode($0) }
    }

    public static func resolve(_ chord: MacKeyChord, layout: MacKeyboardLayout?) -> MacKeyStroke? {
        var flags = chord.modifiers.cgFlags
        if let special = specialKeyCode(chord.key) {
            return MacKeyStroke(keyCode: special, flags: flags)
        }
        guard chord.key.count == 1, let layout else { return nil }
        if let mapping = layout.unmodified[chord.key] {
            return MacKeyStroke(keyCode: mapping.keyCode, flags: flags)
        }
        if let mapping = layout.shifted[chord.key] {
            flags.insert(.maskShift)
            return MacKeyStroke(keyCode: mapping.keyCode, flags: flags)
        }
        return nil
    }

    public static func resolve(_ text: String, layout: MacKeyboardLayout?) -> MacKeyStroke? {
        guard let chord = MacKeyChord.parse(text) else { return nil }
        return resolve(chord, layout: layout)
    }
}

/// The characters each virtual key produces on the current layout, read
/// through `UCKeyTranslate` so chords follow the person's layout instead of
/// a fixed US table.
public struct MacKeyboardLayout: Sendable {
    public struct Mapping: Equatable, Sendable {
        public let keyCode: CGKeyCode
        public let needsShift: Bool

        public init(keyCode: CGKeyCode, needsShift: Bool) {
            self.keyCode = keyCode
            self.needsShift = needsShift
        }
    }

    public let unmodified: [String: Mapping]
    public let shifted: [String: Mapping]

    public init(unmodified: [String: Mapping], shifted: [String: Mapping]) {
        self.unmodified = unmodified
        self.shifted = shifted
    }

    public static func current() -> MacKeyboardLayout? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return from(layoutData: data)
    }

    public static func from(layoutData: Data) -> MacKeyboardLayout? {
        layoutData.withUnsafeBytes { raw -> MacKeyboardLayout? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return nil
            }
            var unmodified: [String: Mapping] = [:]
            var shifted: [String: Mapping] = [:]
            let shiftState = UInt32(shiftKey >> 8)
            for code in 0..<128 {
                let keyCode = CGKeyCode(code)
                if let character = translate(layout, keyCode: keyCode, modifiers: 0),
                   unmodified[character] == nil {
                    unmodified[character] = Mapping(keyCode: keyCode, needsShift: false)
                }
                if let character = translate(layout, keyCode: keyCode, modifiers: shiftState),
                   shifted[character] == nil {
                    shifted[character] = Mapping(keyCode: keyCode, needsShift: true)
                }
            }
            guard !unmodified.isEmpty else { return nil }
            return MacKeyboardLayout(unmodified: unmodified, shifted: shifted)
        }
    }

    private static func translate(
        _ layout: UnsafePointer<UCKeyboardLayout>,
        keyCode: CGKeyCode,
        modifiers: UInt32
    ) -> String? {
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 8)
        var length = 0
        let status = UCKeyTranslate(
            layout,
            UInt16(keyCode),
            UInt16(kUCKeyActionDown),
            modifiers,
            0,
            OptionBits(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState,
            chars.count,
            &length,
            &chars
        )
        guard status == noErr, length > 0 else { return nil }
        let string = String(utf16CodeUnits: chars, count: length).lowercased()
        guard string.count == 1, let scalar = string.unicodeScalars.first else { return nil }
        guard scalar.value >= 0x20, scalar.value != 0x7F, !(0xF700...0xF8FF).contains(scalar.value) else {
            return nil
        }
        return string
    }
}
