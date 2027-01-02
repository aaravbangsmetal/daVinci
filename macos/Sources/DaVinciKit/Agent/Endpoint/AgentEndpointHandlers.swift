import Foundation

enum AgentEndpointHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(AgentPingHandler())
        router.register(PaneReadHandler())
        router.register(PaneActHandler())
        AgentFilesHandlers.register(into: router)
    }
}

/// `app.ping {}` answers `{}` (docs/protocol.md#app-methods).
@MainActor
private struct AgentPingHandler: AgentHandler {
    let method = "app.ping"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard params.objectValue != nil else {
            throw AgentError(code: "invalid_params", message: "params must be an object")
        }
        return .object([:])
    }
}
