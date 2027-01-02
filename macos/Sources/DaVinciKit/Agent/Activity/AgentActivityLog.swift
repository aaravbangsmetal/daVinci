import Foundation

/// One call an agent made. It holds the action, target IDs, result and time
/// and never terminal text, typed input, environment values or tokens (rule 9).
public struct AgentLogEntry: Equatable, Sendable {
    public let time: Date
    public let agent: String
    public let action: String
    public let pane: String?
    public let result: String

    public init(time: Date, agent: String, action: String, pane: String?, result: String) {
        self.time = time
        self.agent = agent
        self.action = action
        self.pane = pane
        self.result = result
    }
}

/// A bounded local log of what agents did in this session. The ring holds
/// at most 512 entries; the oldest are dropped first.
@MainActor
public final class AgentActivityLog {
    public static let shared = AgentActivityLog()
    public let limit = 512
    public private(set) var entries: [AgentLogEntry] = []

    private init() {}

    public func record(action: String, pane: String?, agent: String, result: String) {
        entries.append(
            AgentLogEntry(time: Date(), agent: agent, action: action, pane: pane, result: result)
        )
        if entries.count > limit {
            entries.removeFirst(entries.count - limit)
        }
    }

    public func recent(limit count: Int = 50) -> [AgentLogEntry] {
        Array(entries.suffix(max(0, count)))
    }

    public func reset() {
        entries.removeAll()
    }
}
