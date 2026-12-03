import Foundation

extension ShortcutKey {
    /// The name `FinderShortcut` displays. It keeps the menu glyphs for named
    /// keys instead of upper-casing a word such as "return".
    var finderName: String {
        switch self {
        case .returnKey: "return"
        case .escape: "escape"
        case .delete: "delete"
        case .forwardDelete: "forward-delete"
        case .up: "up"
        case .down: "down"
        case .left: "left"
        case .right: "right"
        case .pageUp: "page-up"
        case .pageDown: "page-down"
        default: rawValue
        }
    }
}

extension ShortcutBinding {
    /// A finder row shows the same chord the dispatcher matches, so a rebind
    /// cannot leave the picker advertising the old key.
    public var finderShortcut: FinderShortcut {
        var result: Set<FinderShortcut.Modifier> = []
        if modifiers.contains(.control) { result.insert(.control) }
        if modifiers.contains(.option) { result.insert(.option) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.command) { result.insert(.command) }
        return FinderShortcut(key: key.finderName, modifiers: result)
    }
}
