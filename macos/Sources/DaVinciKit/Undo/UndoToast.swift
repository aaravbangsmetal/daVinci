import Foundation

/// The quiet, non-modal notice shown after a close.
///
/// A toast never offers a button: Command-Z is the whole interaction. It only
/// reports what was closed and how long the undo remains available.
public struct UndoToast: Equatable, Sendable {
    public let recordID: UUID
    public let scope: CloseScope
    public let title: String
    public let remainingSeconds: Int

    public init(item: ClosedItem, at now: TimeInterval) {
        recordID = item.id
        scope = item.scope
        title = item.title
        // Round up so the last partial second still reads as one second.
        remainingSeconds = max(0, Int(item.remaining(at: now).rounded(.up)))
    }

    public var message: String {
        title.isEmpty ? "\(scope.noun) closed" : "\(scope.noun) closed: \(title)"
    }

    public var detail: String {
        "\(remainingSeconds)s to undo"
    }

    /// One sentence for VoiceOver and the accessibility value.
    public var accessibilityLabel: String {
        "\(message). \(detail). Press Command-Z to undo."
    }
}
