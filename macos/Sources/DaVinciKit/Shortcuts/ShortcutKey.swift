import Foundation

/// A physical key, named for the US layout but matched by macOS virtual key
/// code. Defaults therefore do the same thing on every keyboard layout: the
/// key where a US keyboard prints `T` stays the new-tab key on Dvorak or
/// AZERTY, and the character the layout produces is never consulted.
public enum ShortcutKey: String, CaseIterable, Hashable, Sendable {
    case a, b, c, d, e, f, g, h, i, j, k, l, m
    case n, o, p, q, r, s, t, u, v, w, x, y, z
    case digit0 = "0", digit1 = "1", digit2 = "2", digit3 = "3", digit4 = "4"
    case digit5 = "5", digit6 = "6", digit7 = "7", digit8 = "8", digit9 = "9"
    case backquote = "`"
    case minus = "-"
    case equal = "="
    case leftBracket = "["
    case rightBracket = "]"
    case backslash = "\\"
    case semicolon = ";"
    case quote = "'"
    case comma = ","
    case period = "."
    case slash = "/"
    case tab
    case space
    case returnKey = "return"
    case escape
    case delete
    case forwardDelete = "forward-delete"
    case left
    case right
    case up
    case down
    case home
    case end
    case pageUp = "page-up"
    case pageDown = "page-down"
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case f13, f14, f15, f16, f17, f18, f19, f20

    /// macOS virtual key code. These numbers are part of the hardware event,
    /// not the keyboard layout, so a binding survives a layout switch.
    public var keyCode: UInt16 {
        switch self {
        case .a: 0x00
        case .s: 0x01
        case .d: 0x02
        case .f: 0x03
        case .h: 0x04
        case .g: 0x05
        case .z: 0x06
        case .x: 0x07
        case .c: 0x08
        case .v: 0x09
        case .b: 0x0B
        case .q: 0x0C
        case .w: 0x0D
        case .e: 0x0E
        case .r: 0x0F
        case .y: 0x10
        case .t: 0x11
        case .digit1: 0x12
        case .digit2: 0x13
        case .digit3: 0x14
        case .digit4: 0x15
        case .digit6: 0x16
        case .digit5: 0x17
        case .equal: 0x18
        case .digit9: 0x19
        case .digit7: 0x1A
        case .minus: 0x1B
        case .digit8: 0x1C
        case .digit0: 0x1D
        case .rightBracket: 0x1E
        case .o: 0x1F
        case .u: 0x20
        case .leftBracket: 0x21
        case .i: 0x22
        case .p: 0x23
        case .returnKey: 0x24
        case .l: 0x25
        case .j: 0x26
        case .quote: 0x27
        case .k: 0x28
        case .semicolon: 0x29
        case .backslash: 0x2A
        case .comma: 0x2B
        case .slash: 0x2C
        case .n: 0x2D
        case .m: 0x2E
        case .period: 0x2F
        case .tab: 0x30
        case .space: 0x31
        case .backquote: 0x32
        case .delete: 0x33
        case .escape: 0x35
        case .f17: 0x40
        case .f18: 0x4F
        case .f19: 0x50
        case .f20: 0x5A
        case .f5: 0x60
        case .f6: 0x61
        case .f7: 0x62
        case .f3: 0x63
        case .f8: 0x64
        case .f9: 0x65
        case .f11: 0x67
        case .f13: 0x69
        case .f16: 0x6A
        case .f14: 0x6B
        case .f10: 0x6D
        case .f12: 0x6F
        case .f15: 0x71
        case .home: 0x73
        case .pageUp: 0x74
        case .forwardDelete: 0x75
        case .end: 0x77
        case .f4: 0x76
        case .f2: 0x78
        case .pageDown: 0x79
        case .f1: 0x7A
        case .left: 0x7B
        case .right: 0x7C
        case .down: 0x7D
        case .up: 0x7E
        }
    }

    /// Names accepted in the settings file, including the aliases people type.
    public static func named(_ raw: String) -> ShortcutKey? {
        let name = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if let exact = ShortcutKey(rawValue: name) { return exact }
        switch name {
        case "enter": return .returnKey
        case "esc": return .escape
        case "backspace": return .delete
        case "del": return .forwardDelete
        case "delete-forward": return .forwardDelete
        case "backtick", "grave": return .backquote
        case "left-bracket": return .leftBracket
        case "right-bracket": return .rightBracket
        case "apostrophe": return .quote
        case "arrow-left": return .left
        case "arrow-right": return .right
        case "arrow-up": return .up
        case "arrow-down": return .down
        case "pageup": return .pageUp
        case "pagedown": return .pageDown
        default: return nil
        }
    }

    /// The key at a hardware code, regardless of the layout's characters.
    public static func from(keyCode: UInt16) -> ShortcutKey? {
        // The table is small and built once; callers use this only for events.
        for key in ShortcutKey.allCases where key.keyCode == keyCode {
            return key
        }
        return nil
    }

    /// How the key appears to the right of the modifier glyphs.
    public var display: String {
        switch self {
        case .tab: "\u{21E5}"
        case .returnKey: "\u{21A9}"
        case .escape: "\u{238B}"
        case .delete: "\u{232B}"
        case .forwardDelete: "\u{2326}"
        case .left: "\u{2190}"
        case .right: "\u{2192}"
        case .up: "\u{2191}"
        case .down: "\u{2193}"
        case .home: "\u{2196}"
        case .end: "\u{2198}"
        case .pageUp: "\u{21DE}"
        case .pageDown: "\u{21DF}"
        case .space: "Space"
        default: rawValue.uppercased()
        }
    }
}
