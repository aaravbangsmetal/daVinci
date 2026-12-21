import CoreGraphics
import Foundation

/// A cardinal direction for nudging an Ask answer card or mark.
public enum SurfaceDirection: String, CaseIterable, Equatable, Sendable {
    case left
    case right
    case up
    case down
}

/// An instant command that modifies an active Ask answer card or mark.
public enum SurfaceCommand: Equatable, Sendable {
    case resize(bigger: Bool)
    case close
    case pin
    case copy
    case insert
    case color(String)
    case move(SurfaceDirection)
    case clearAll
}

/// One instant command resolved without invoking a language model.
public enum InstantCommand: Equatable, Sendable {
    case action(ShortcutAction)
    case setting(key: String, value: String)
    case step(Step)
    case surface(SurfaceCommand)

    /// Equivalent P21.1 step when the command maps directly to the step grammar.
    /// Surface commands that depend on the live card text (`copy`, `insert`) or
    /// relative geometry (`resize`, `move`) are applied by `InstantCommandExecutor`.
    public func toStep(targetSurfaceID: String? = nil) -> Step? {
        switch self {
        case .action(let action):
            return .doAction(id: action.rawValue, pane: nil)
        case .setting(let key, let value):
            return .set(key: key, value: value)
        case .step(let step):
            return step
        case .surface(let command):
            switch command {
            case .clearAll:
                return .clear
            case .close:
                guard let id = targetSurfaceID else { return nil }
                return .erase(id: id)
            case .pin:
                guard let id = targetSurfaceID else { return nil }
                return .pin(id: id)
            case .color(let name):
                guard let id = targetSurfaceID else { return nil }
                return .edit(id: id, change: SurfaceChange(color: name))
            case .resize, .move, .copy, .insert:
                return nil
            }
        }
    }
}

/// One matched instant command with its provenance and ranking score.
public struct InstantMatch: Equatable, Sendable {
    public let command: InstantCommand
    public let matchedPhrase: String
    public let score: Int
    public let isExact: Bool

    public init(
        command: InstantCommand,
        matchedPhrase: String,
        score: Int,
        isExact: Bool
    ) {
        self.command = command
        self.matchedPhrase = matchedPhrase
        self.score = score
        self.isExact = isExact
    }
}
