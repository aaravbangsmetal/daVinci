import Foundation

/// The app-side inbox for a live `davinci brain` connection. The app endpoint
/// forwards each `brain.write` line here when the relay pushes Codex output.
@MainActor
public final class CodexRelayBridge {
    public static let shared = CodexRelayBridge()

    private var continuation: AsyncStream<String>.Continuation?

    public init() {}

    /// A fresh stream of lines for one Codex brain. Any earlier stream ends.
    public func makeInbox() -> AsyncStream<String> {
        continuation?.finish()
        var captured: AsyncStream<String>.Continuation!
        let stream = AsyncStream<String> { captured = $0 }
        continuation = captured
        return stream
    }

    public func deliver(_ line: String) {
        continuation?.yield(line)
    }

    public func close() {
        continuation?.finish()
        continuation = nil
    }
}

/// `brain.write {line}`: a line from the relay, for the active Codex brain.
struct BrainWriteHandler: AgentHandler {
    let method = "brain.write"
    let effect: AgentEffect = .input

    @MainActor
    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard let line = params["line"]?.stringValue, line.utf8.count <= 4 * 1024 * 1024 else {
            throw AgentError(code: "invalid_params", message: "line must be a string up to 4 MiB")
        }
        CodexRelayBridge.shared.deliver(line)
        return .object([:])
    }
}
