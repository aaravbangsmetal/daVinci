import Combine
import Foundation

/// How one step finished, and the SF Symbol the status item shows for it.
public enum AskStepResult: String, Equatable, Sendable {
    case pending
    case allowed
    case denied
    case failed

    public var symbolName: String {
        switch self {
        case .pending: "ellipsis.circle"
        case .allowed: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    public var label: String {
        switch self {
        case .pending: "Waiting"
        case .allowed: "Done"
        case .denied: "Denied"
        case .failed: "Failed"
        }
    }

    /// VoiceOver wording for a result glyph.
    public var accessibilityLabel: String {
        switch self {
        case .pending: "in progress"
        case .allowed: "done"
        case .denied: "denied"
        case .failed: "failed"
        }
    }
}

/// One line in the status item's current run.
public struct AskStepLine: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public var result: AskStepResult

    public init(id: UUID = UUID(), title: String, result: AskStepResult = .pending) {
        self.id = id
        self.title = title
        self.result = result
    }
}

/// One finished turn in the status item's recent runs. It keeps the request
/// and outcome only, never terminal text or a spoken transcript.
public struct AskRunRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let request: String
    public let outcome: String
    public let finishedAt: Date

    public init(
        id: UUID = UUID(),
        request: String,
        outcome: String,
        finishedAt: Date = Date()
    ) {
        self.id = id
        self.request = request
        self.outcome = outcome
        self.finishedAt = finishedAt
    }
}

/// The Ask status item's live state: the current run's steps, whether a
/// request is busy, and the bounded list of recent runs. The Ask loop feeds
/// it through `begin`, `noteStep` and `finish`; the status item observes it.
@MainActor
public final class AskPanelState: ObservableObject {
    public static let shared = AskPanelState()

    @Published public private(set) var steps: [AskStepLine] = []
    @Published public private(set) var isBusy = false
    @Published public private(set) var recentRuns: [AskRunRecord] = []
    @Published public private(set) var transcript = ""
    @Published public private(set) var request = ""

    public init() {}

    public func begin(request: String) {
        self.request = request
        steps = []
        transcript = ""
        isBusy = true
    }

    @discardableResult
    public func noteStep(_ title: String, result: AskStepResult = .pending) -> UUID {
        let line = AskStepLine(title: title, result: result)
        steps.append(line)
        return line.id
    }

    public func resolveStep(_ id: UUID, result: AskStepResult) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].result = result
    }

    public func notePartial(_ text: String) {
        transcript = text
    }

    public func setBusy(_ busy: Bool) {
        isBusy = busy
    }

    public func finish(request: String? = nil, outcome: String) {
        isBusy = false
        let text = request ?? self.request
        guard !text.isEmpty || !steps.isEmpty else { return }
        recentRuns.insert(
            AskRunRecord(request: text, outcome: outcome),
            at: 0
        )
        if recentRuns.count > DesignTokens.Ask.recentRunsLimit {
            recentRuns = Array(recentRuns.prefix(DesignTokens.Ask.recentRunsLimit))
        }
    }

    /// `AskSession.stop()` reaches here so the status item stops showing busy
    /// immediately, wherever Stop was pressed.
    public func noteStopped() {
        let wasActive = isBusy || steps.contains(where: { $0.result == .pending })
        isBusy = false
        for index in steps.indices where steps[index].result == .pending {
            steps[index].result = .denied
        }
        if wasActive, !request.isEmpty || !steps.isEmpty {
            finish(outcome: "Stopped")
        }
    }

    public func reset() {
        steps = []
        recentRuns = []
        transcript = ""
        request = ""
        isBusy = false
    }
}
