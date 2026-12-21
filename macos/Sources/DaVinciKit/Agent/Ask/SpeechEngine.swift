import Foundation

/// A speech-to-text engine behind the Ask talk key. P20.7 owns the
/// implementations.
public protocol SpeechEngine: AnyObject {
    /// True when audio leaves this Mac for the engine's service.
    var leavesMac: Bool { get }

    func start(
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws
    func finish() async throws -> String
    func cancel()
}
