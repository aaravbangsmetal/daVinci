import CoreGraphics
import Foundation

public enum MacStopReason: String, Equatable, Sendable {
    case escapeTwice = "escape_twice"
    case personTookOver = "person_took_over"
}

public enum MacStopEventKind: Equatable, Sendable {
    case keyDown(UInt16)
    case mouseMoved
    case mouseDown
    case scroll
}

/// The pure stop rules: Esc twice within one second always trips; in Drive a
/// person's unmarked key or pointer event trips within that one event.
public struct MacStopDetector: Sendable {
    public static let escapeKeyCode: UInt16 = 53
    public static let escapeWindow: TimeInterval = 1.0

    public var driveActive = false
    private var lastEscape: TimeInterval?

    public init(driveActive: Bool = false) {
        self.driveActive = driveActive
    }

    public mutating func handle(
        _ kind: MacStopEventKind,
        isOurs: Bool,
        time: TimeInterval
    ) -> MacStopReason? {
        if isOurs { return nil }
        switch kind {
        case .keyDown(let keyCode):
            if keyCode == Self.escapeKeyCode {
                if let last = lastEscape, time >= last, time - last <= Self.escapeWindow {
                    lastEscape = nil
                    return .escapeTwice
                }
                lastEscape = time
                if driveActive { return .personTookOver }
                return nil
            }
            if driveActive { return .personTookOver }
            return nil
        case .mouseMoved, .mouseDown, .scroll:
            if driveActive { return .personTookOver }
            return nil
        }
    }

    public mutating func resetEscape() {
        lastEscape = nil
    }
}
