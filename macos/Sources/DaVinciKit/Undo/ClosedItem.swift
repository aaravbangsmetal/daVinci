import Foundation

/// Which part of the layout a close removed. One slot is kept per scope, so
/// the app mirrors the daemon's bounded closing list.
public enum CloseScope: String, CaseIterable, Equatable, Sendable {
    case pane
    case tab
    case window

    /// Name used in the toast. The program title follows it.
    public var noun: String {
        switch self {
        case .pane: "Pane"
        case .tab: "Tab"
        case .window: "Window"
        }
    }
}

/// A layout the user just closed and can still undo.
///
/// The content itself is not copied here. `UndoCloseHost` retains the live
/// pane, tab or window; this value only records where it was, whether it is
/// still restorable, and the order of nested closes.
public struct ClosedItem: Equatable, Sendable {
    /// The daemon keeps closing records for this long before terminating the
    /// retained programs. Keep the app's toast on the same clock.
    public static let graceSeconds: TimeInterval = 30

    /// An opaque handle the workspace maps to its pane, tab or window.
    public let id: UUID
    public let scope: CloseScope
    /// Bounded, control-character-free title for the toast.
    public let title: String
    /// Increases with every close. Undo chooses the highest unexpired value.
    public let sequence: UInt64
    public let closedAt: TimeInterval
    public let deadline: TimeInterval

    public init(
        id: UUID,
        scope: CloseScope,
        title: String = "",
        sequence: UInt64,
        closedAt: TimeInterval,
        graceSeconds: TimeInterval = ClosedItem.graceSeconds
    ) {
        self.id = id
        self.scope = scope
        self.title = ClosedItem.sanitizedTitle(title)
        self.sequence = sequence
        self.closedAt = closedAt
        self.deadline = closedAt + max(0, graceSeconds)
    }

    public func remaining(at now: TimeInterval) -> TimeInterval {
        max(0, deadline - now)
    }

    /// At the exact deadline the daemon refuses the undo, so the app must too.
    public func isExpired(at now: TimeInterval) -> Bool {
        now >= deadline
    }

    /// Terminal and program titles are untrusted. Keep one line, collapse
    /// whitespace and bound the result before it reaches the toast.
    public static func sanitizedTitle(_ title: String, limit: Int = 80) -> String {
        var scalars: [Unicode.Scalar] = []
        var lastWasSpace = true
        for scalar in title.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || scalar == " " {
                if !lastWasSpace {
                    scalars.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            scalars.append(scalar)
            lastWasSpace = false
            if scalars.count >= max(0, limit) { break }
        }
        while scalars.last == " " { scalars.removeLast() }
        return scalars.map { String($0) }.joined()
    }
}
