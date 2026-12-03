import AppKit

/// Translation from macOS virtual key codes to libghostty-vt's physical key
/// values. The numbers mirror `ghostty/vt/key/event.h` for the pinned engine
/// (1.0.2); the daemon validates them again before it encodes.
public enum TerminalPhysicalKeyMap {
    public static func ghosttyKey(forVirtualKey keyCode: UInt16) -> UInt32 {
        switch keyCode {
        // Writing system keys (W3C § 3.1.1).
        case 0x32: return 1 // Backquote
        case 0x2A: return 2 // Backslash
        case 0x21: return 3 // BracketLeft
        case 0x1E: return 4 // BracketRight
        case 0x2B: return 5 // Comma
        case 0x1D: return 6 // Digit0
        case 0x12: return 7 // Digit1
        case 0x13: return 8 // Digit2
        case 0x14: return 9 // Digit3
        case 0x15: return 10 // Digit4
        case 0x17: return 11 // Digit5
        case 0x16: return 12 // Digit6
        case 0x1A: return 13 // Digit7
        case 0x1C: return 14 // Digit8
        case 0x19: return 15 // Digit9
        case 0x18: return 16 // Equal
        case 0x0A: return 17 // IntlBackslash (ISO section)
        case 0x5E: return 18 // IntlRo (JIS underscore)
        case 0x5D: return 19 // IntlYen
        case 0x00: return 20 // A
        case 0x0B: return 21 // B
        case 0x08: return 22 // C
        case 0x02: return 23 // D
        case 0x0E: return 24 // E
        case 0x03: return 25 // F
        case 0x05: return 26 // G
        case 0x04: return 27 // H
        case 0x22: return 28 // I
        case 0x26: return 29 // J
        case 0x28: return 30 // K
        case 0x25: return 31 // L
        case 0x2E: return 32 // M
        case 0x2D: return 33 // N
        case 0x1F: return 34 // O
        case 0x23: return 35 // P
        case 0x0C: return 36 // Q
        case 0x0F: return 37 // R
        case 0x01: return 38 // S
        case 0x11: return 39 // T
        case 0x20: return 40 // U
        case 0x09: return 41 // V
        case 0x0D: return 42 // W
        case 0x07: return 43 // X
        case 0x10: return 44 // Y
        case 0x06: return 45 // Z
        case 0x1B: return 46 // Minus
        case 0x2F: return 47 // Period
        case 0x27: return 48 // Quote
        case 0x29: return 49 // Semicolon
        case 0x2C: return 50 // Slash

        // Functional keys (W3C § 3.1.2).
        case 0x3A: return 51 // AltLeft
        case 0x3D: return 52 // AltRight
        case 0x33: return 53 // Backspace
        case 0x39: return 54 // CapsLock
        case 0x6E: return 55 // ContextMenu
        case 0x3B: return 56 // ControlLeft
        case 0x3E: return 57 // ControlRight
        case 0x24: return 58 // Enter
        case 0x37: return 59 // MetaLeft
        case 0x36: return 60 // MetaRight
        case 0x38: return 61 // ShiftLeft
        case 0x3C: return 62 // ShiftRight
        case 0x31: return 63 // Space
        case 0x30: return 64 // Tab
        case 0x66: return 66 // KanaMode (JIS Eisu)
        case 0x68: return 66 // KanaMode (JIS Kana)

        // Control pad and arrows (W3C § 3.2, § 3.3).
        case 0x75: return 68 // Delete
        case 0x77: return 69 // End
        case 0x72: return 70 // Help
        case 0x73: return 71 // Home
        case 0x7D: return 75 // ArrowDown
        case 0x7B: return 76 // ArrowLeft
        case 0x7C: return 77 // ArrowRight
        case 0x7E: return 78 // ArrowUp

        // Numpad section (W3C § 3.4).
        case 0x52: return 80 // Numpad0
        case 0x53: return 81 // Numpad1
        case 0x54: return 82 // Numpad2
        case 0x55: return 83 // Numpad3
        case 0x56: return 84 // Numpad4
        case 0x57: return 85 // Numpad5
        case 0x58: return 86 // Numpad6
        case 0x59: return 87 // Numpad7
        case 0x5B: return 88 // Numpad8
        case 0x5C: return 89 // Numpad9
        case 0x45: return 90 // NumpadAdd
        case 0x47: return 92 // NumpadClear
        case 0x5F: return 94 // NumpadComma (JIS keypad comma)
        case 0x41: return 95 // NumpadDecimal
        case 0x4B: return 96 // NumpadDivide
        case 0x4C: return 97 // NumpadEnter
        case 0x51: return 98 // NumpadEqual
        case 0x43: return 104 // NumpadMultiply
        case 0x4E: return 107 // NumpadSubtract

        // Function section (W3C § 3.5).
        case 0x35: return 120 // Escape
        case 0x7A: return 121 // F1
        case 0x78: return 122 // F2
        case 0x63: return 123 // F3
        case 0x76: return 124 // F4
        case 0x60: return 125 // F5
        case 0x61: return 126 // F6
        case 0x62: return 127 // F7
        case 0x64: return 128 // F8
        case 0x65: return 129 // F9
        case 0x6D: return 130 // F10
        case 0x67: return 131 // F11
        case 0x6F: return 132 // F12
        case 0x69: return 133 // F13
        case 0x6B: return 134 // F14
        case 0x71: return 135 // F15
        case 0x6A: return 136 // F16
        case 0x40: return 137 // F17
        case 0x4F: return 138 // F18
        case 0x50: return 139 // F19
        case 0x5A: return 140 // F20
        case 0x3F: return 146 // Fn

        // Media keys (W3C § 3.6).
        case 0x48: return 171 // AudioVolumeUp
        case 0x49: return 169 // AudioVolumeDown
        case 0x4A: return 170 // AudioVolumeMute

        default: return 0 // Unidentified
        }
    }

    /// Keys the input method should see so dead keys, composition and the emoji
    /// picker can turn them into text. Everything else is a terminal key event.
    public static func isTextKey(_ key: UInt32) -> Bool {
        (1...50).contains(key) || key == 63 || (80...108).contains(key)
    }

    public static func isModifierKey(_ key: UInt32) -> Bool {
        switch key {
        case 51, 52, 54, 56, 57, 59, 60, 61, 62, 146, 147:
            return true
        default:
            return false
        }
    }

    public static func isModifierVirtualKey(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F:
            return true
        default:
            return false
        }
    }

    /// Whether the modifier named by a `flagsChanged` event is now down.
    public static func modifierIsPressed(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        switch keyCode {
        case 0x38, 0x3C: return flags.contains(.shift)
        case 0x3B, 0x3E: return flags.contains(.control)
        case 0x3A, 0x3D: return flags.contains(.option)
        case 0x36, 0x37: return flags.contains(.command)
        case 0x39: return flags.contains(.capsLock)
        case 0x3F: return flags.contains(.function)
        default: return false
        }
    }

    /// Device-dependent bits that distinguish the left and right modifier
    /// keys. AppKit's public flag values only say that a modifier is down.
    private enum DeviceBit {
        static let leftControl: UInt = 0x0000_0001
        static let leftShift: UInt = 0x0000_0002
        static let rightShift: UInt = 0x0000_0004
        static let leftCommand: UInt = 0x0000_0008
        static let rightCommand: UInt = 0x0000_0010
        static let leftOption: UInt = 0x0000_0020
        static let rightOption: UInt = 0x0000_0040
        static let rightControl: UInt = 0x0000_2000
    }

    public static func modifierIsRight(
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags,
        leftBit: UInt,
        rightBit: UInt,
        leftKey: UInt16,
        rightKey: UInt16
    ) -> Bool {
        if keyCode == rightKey { return true }
        if keyCode == leftKey { return false }
        let raw = flags.rawValue
        let left = raw & leftBit != 0
        let right = raw & rightBit != 0
        return right && !left
    }

    public static func shiftIsRight(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        modifierIsRight(
            keyCode: keyCode,
            flags: flags,
            leftBit: DeviceBit.leftShift,
            rightBit: DeviceBit.rightShift,
            leftKey: 0x38,
            rightKey: 0x3C
        )
    }

    public static func controlIsRight(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        modifierIsRight(
            keyCode: keyCode,
            flags: flags,
            leftBit: DeviceBit.leftControl,
            rightBit: DeviceBit.rightControl,
            leftKey: 0x3B,
            rightKey: 0x3E
        )
    }

    public static func optionIsRight(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        modifierIsRight(
            keyCode: keyCode,
            flags: flags,
            leftBit: DeviceBit.leftOption,
            rightBit: DeviceBit.rightOption,
            leftKey: 0x3A,
            rightKey: 0x3D
        )
    }

    public static func commandIsRight(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        modifierIsRight(
            keyCode: keyCode,
            flags: flags,
            leftBit: DeviceBit.leftCommand,
            rightBit: DeviceBit.rightCommand,
            leftKey: 0x37,
            rightKey: 0x36
        )
    }
}
