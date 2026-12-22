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

/// What agents are doing while they act, and the person's Stop. Window
/// sessions observe this state and project it into the targeted pane header.
@MainActor
public final class AgentActivityCenter {
    public static let shared = AgentActivityCenter()

    public private(set) var activities: [AgentActivity] = []

    /// Called when activities start, change or end. Observers never store
    /// terminal contents (there are none here).
    public var onChange: (() -> Void)?
    private var observers: [UUID: () -> Void] = [:]

    private init() {}

    /// Registers a window or view that needs to refresh its projection of the
    /// current activity list. Multiple windows can observe independently.
    @discardableResult
    public func observe(_ observer: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    @discardableResult
    public func begin(agent: String, step: String, pane: String?) -> UUID {
        let activity = AgentActivity(agent: agent, step: step, pane: pane)
        activities.append(activity)
        notifyChange()
        return activity.id
    }

    public func update(_ id: UUID, step: String) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        guard activities[index].step != step else { return }
        activities[index].step = step
        notifyChange()
    }

    public func end(_ id: UUID) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities.remove(at: index)
        notifyChange()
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
        notifyChange()
    }

    /// Clears the display without touching grants (tests).
    public func reset() {
        activities.removeAll()
        notifyChange()
    }

    private func notifyChange() {
        onChange?()
        for observer in Array(observers.values) { observer() }
    }
}
