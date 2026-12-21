import Foundation

/// What running one step returned.
public struct StepOutcome: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case ok
        case denied
        case failed
        case needsConfirmation
        case staleTarget
        case stopped
    }

    public var status: Status
    public var detail: String

    public init(status: Status = .ok, detail: String = "") {
        self.status = status
        self.detail = detail
    }
}

/// Runs gated steps against the Mac target. P21.2 and P21.3 implement it;
/// P20.5 and P21.6 call it.
public protocol StepExecutor {
    func run(_ step: Step, mapping: FrameMapping) async -> StepOutcome
    func releaseAll()
}
