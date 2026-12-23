import Foundation

/// The app-side inbox for a live `davinci brain` connection. The app endpoint
/// forwards each `brain.write` line here when the relay pushes Codex output.
@MainActor
public final class CodexRelayBridge {
    public static let shared = CodexRelayBridge()

    private var continuation: AsyncStream<String>.Continuation?
    private var relayConnected = false

    public init() {}

    /// A fresh stream of lines for one Codex brain. Any earlier stream ends.
    public func makeInbox() -> AsyncStream<String> {
        continuation?.finish()
        relayConnected = false
        var captured: AsyncStream<String>.Continuation!
        let stream = AsyncStream<String> { captured = $0 }
        continuation = captured
        return stream
    }

    public func deliver(_ line: String) {
        continuation?.yield(line)
    }

    public func markConnected() {
        relayConnected = true
    }

    public func waitForConnection(timeout: TimeInterval = 8) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !relayConnected {
            guard Date() < deadline else { throw CodexBrainError.transportClosed }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    public func close() {
        continuation?.finish()
        continuation = nil
        relayConnected = false
    }
}

/// The app-side `BrainTransport` for the relay connection on `app.sock`.
/// Codex output arrives as `brain.line`; requests are sent as `brain.write`.
public final class CodexAppEndpointTransport: BrainTransport, @unchecked Sendable {
    private let bridge: CodexRelayBridge
    private let inbox: AsyncStream<String>
    private var brainPane: CodexBrainPane.Started?

    @MainActor
    public init(bridge: CodexRelayBridge = .shared) {
        self.bridge = bridge
        self.inbox = bridge.makeInbox()
    }

    @MainActor
    public func attachBrainPane(_ pane: CodexBrainPane.Started) {
        brainPane = pane
    }

    public func send(_ line: String) async throws {
        guard line.utf8.count <= 4 * 1024 * 1024 else {
            throw CodexBrainError.protocolError("relay line exceeds 4 MiB")
        }
        await MainActor.run { AppEndpoint.sendBrainWrite(line) }
    }

    public func receive() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                for await line in inbox {
                    continuation.yield(line)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func close() {
        Task { @MainActor in
            bridge.close()
            if let brainPane {
                await CodexBrainPane.stop(brainPane)
            }
        }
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
