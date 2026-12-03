import Foundation

/// Keyboard modifiers in the wire order used by the daemon's `Key` payload.
/// Side bits are only meaningful when the matching modifier bit is set.
public struct TerminalModifiers: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let shift = TerminalModifiers(rawValue: 1 << 0)
    public static let control = TerminalModifiers(rawValue: 1 << 1)
    public static let option = TerminalModifiers(rawValue: 1 << 2)
    public static let command = TerminalModifiers(rawValue: 1 << 3)
    public static let capsLock = TerminalModifiers(rawValue: 1 << 4)
    public static let numLock = TerminalModifiers(rawValue: 1 << 5)
    public static let shiftRight = TerminalModifiers(rawValue: 1 << 6)
    public static let controlRight = TerminalModifiers(rawValue: 1 << 7)
    public static let optionRight = TerminalModifiers(rawValue: 1 << 8)
    public static let commandRight = TerminalModifiers(rawValue: 1 << 9)
}

/// The daemon only assigns meaning to these values after it reads the
/// authoritative terminal modes, but the action and key numbers are fixed by
/// the libghostty-vt key event enum.
public enum TerminalKeyAction: UInt8, Equatable, Hashable, Sendable {
    case release = 0
    case press = 1
    case keyRepeat = 2
}

/// One key event in the shape of the v0 protocol's `pane.send` `Key` value.
/// `text` is the unmodified layout text, never a C0 control or DEL byte.
public struct TerminalKeyEvent: Equatable, Sendable {
    public var action: TerminalKeyAction
    public var flags: UInt8
    public var mods: TerminalModifiers
    public var consumedMods: TerminalModifiers
    public var key: UInt32
    public var unshifted: UInt32
    public var text: String

    public init(
        action: TerminalKeyAction = .press,
        flags: UInt8 = 0,
        mods: TerminalModifiers = [],
        consumedMods: TerminalModifiers = [],
        key: UInt32,
        unshifted: UInt32 = 0,
        text: String = ""
    ) {
        self.action = action
        self.flags = flags
        self.mods = mods
        self.consumedMods = consumedMods
        self.key = key
        self.unshifted = unshifted
        self.text = text
    }
}

/// `pane.send` takes exactly one of committed literal text and a key event.
public enum TerminalInputEvent: Equatable, Sendable {
    case text(String)
    case key(TerminalKeyEvent)
}

/// The app sends events to the daemon through this seam. Encoding stays in the
/// daemon, where the authoritative terminal modes live.
@MainActor
public protocol TerminalInputSink: AnyObject {
    func send(_ event: TerminalInputEvent)
}

/// Which Option keys act as terminal Alt instead of starting a composition.
/// The side matters on keyboards that differ between the two Option keys.
public enum OptionAsAlt: String, CaseIterable, Equatable, Sendable {
    case none
    case left
    case right
    case both

    public func includes(right: Bool) -> Bool {
        switch self {
        case .none: return false
        case .left: return !right
        case .right: return right
        case .both: return true
        }
    }
}
