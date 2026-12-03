import Foundation

/// A key press reduced to the values the tab strip cares about. Keeping this
/// independent of `NSEvent` lets the key map be tested without a window.
public struct TabStripKeyInput: Equatable, Sendable {
    public let characters: String
    public let keyCode: UInt16
    public let command: Bool
    public let shift: Bool
    public let control: Bool
    public let option: Bool

    public init(
        characters: String,
        keyCode: UInt16,
        command: Bool = false,
        shift: Bool = false,
        control: Bool = false,
        option: Bool = false
    ) {
        self.characters = characters
        self.keyCode = keyCode
        self.command = command
        self.shift = shift
        self.control = control
        self.option = option
    }
}

/// A tab action that is also available from the keyboard.
public enum TabStripCommand: Equatable, Sendable {
    case select(index: Int)
    case selectNext
    case selectPrevious
    case selectFirst
    case selectLast
    case newTab
    case close
    case rename
    case moveLeft
    case moveRight
    case moveToNewWindow
}

public enum TabStripKeyMapper {
    // Virtual key codes from Carbon's HIToolbox. They are layout independent.
    public enum KeyCode {
        public static let returnKey: UInt16 = 36
        public static let tab: UInt16 = 48
        public static let escape: UInt16 = 53
        public static let leftArrow: UInt16 = 123
        public static let rightArrow: UInt16 = 124
        public static let home: UInt16 = 115
        public static let end: UInt16 = 119
    }

    /// Map one key press. A command that cannot apply to `tabCount` tabs is
    /// rejected rather than clamped, so a stale shortcut does nothing.
    public static func command(
        for input: TabStripKeyInput,
        tabCount: Int
    ) -> TabStripCommand? {
        guard tabCount > 0 else {
            if input.command, input.characters.lowercased() == "t" {
                return .newTab
            }
            return nil
        }

        if input.control, input.keyCode == KeyCode.tab {
            return input.shift ? .selectPrevious : .selectNext
        }

        if input.command {
            let characters = input.characters.lowercased()
            if characters == "t" { return .newTab }
            if characters == "w" { return .close }
            if characters == "[" || characters == "{" { return .selectPrevious }
            if characters == "]" || characters == "}" { return .selectNext }
            if input.shift, input.keyCode == KeyCode.leftArrow { return .moveLeft }
            if input.shift, input.keyCode == KeyCode.rightArrow { return .moveRight }
            if !input.shift, input.keyCode == KeyCode.leftArrow { return .selectFirst }
            if !input.shift, input.keyCode == KeyCode.rightArrow { return .selectLast }
            if let number = Int(characters), (1...9).contains(number) {
                if number == 9 {
                    return .select(index: tabCount - 1)
                }
                let index = number - 1
                return index < tabCount ? .select(index: index) : nil
            }
        }

        switch input.keyCode {
        case KeyCode.leftArrow:
            return .selectPrevious
        case KeyCode.rightArrow:
            return .selectNext
        case KeyCode.tab:
            return input.shift ? .selectPrevious : .selectNext
        case KeyCode.home:
            return .selectFirst
        case KeyCode.end:
            return .selectLast
        case KeyCode.returnKey:
            return .rename
        case KeyCode.escape:
            return nil
        default:
            return nil
        }
    }
}
