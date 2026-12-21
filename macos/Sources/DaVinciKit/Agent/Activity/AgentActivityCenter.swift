import Foundation

/// One call an agent is making right now, for the activity pill in a pane
/// header (docs/agents.md#consent-and-safety).
public struct AgentActivity: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let agent: String
    public var step: String
    public let pane: String?
    public let startedAt: Date

    public init(id: UUID = UUID(), agent: String, step: String, pane: String?, startedAt: Date = Date()) {
        self.id = id
        self.agent = agent
        self.step = step
        self.pane = pane
        self.startedAt = startedAt
    }
}

/// What agents are doing while they act, and the person's Stop.
///
/// Next: draw the activity pill in the pane header and the target pane's
/// focus highlight, with tokens and a recipe in docs/design.md. The preview
/// keeps the state and Stop here; confirmations use a plain native alert.
@MainActor
public final class AgentActivityCenter {
    public static let shared = AgentActivityCenter()

    public private(set) var activities: [AgentActivity] = []

    /// Called when activities start, change or end. Observers never store
    /// terminal contents (there are none here).
    public var onChange: (() -> Void)?

    private init() {}

    @discardableResult
    public func begin(agent: String, step: String, pane: String?) -> UUID {
        let activity = AgentActivity(agent: agent, step: step, pane: pane)
        activities.append(activity)
        onChange?()
        return activity.id
    }

    public func update(_ id: UUID, step: String) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        guard activities[index].step != step else { return }
        activities[index].step = step
        onChange?()
    }

    public func end(_ id: UUID) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities.remove(at: index)
        onChange?()
    }

    /// The latest call targeting one pane, if any.
    public func activity(forPane pane: String) -> AgentActivity? {
        activities.last { $0.pane == pane }
    }

    /// Stop: cancels pending agent confirmations and calls and ends every
    /// activity for the current turn.
    public func stop() {
        AgentConsentGate.shared.stop()
        activities.removeAll()
        onChange?()
    }

    /// Clears the display without touching grants (tests).
    public func reset() {
        activities.removeAll()
        onChange?()
    }
}
