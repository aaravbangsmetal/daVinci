import Foundation

enum AskLoopHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(AskSubmitHandler())
        router.register(AskStopHandler())
        router.register(AskStatsHandler())
    }
}

@MainActor
private struct AskSubmitHandler: AgentHandler {
    let method = "ask.submit"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard let text = params["text"]?.stringValue, !text.isEmpty else {
            throw AgentError(code: "invalid_params", message: "text is required")
        }
        let session = AskSession.shared.submit(text: text)
        return .object(["session": .number(Double(session))])
    }
}

@MainActor
private struct AskStopHandler: AgentHandler {
    let method = "ask.stop"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        AskSession.shared.stop()
        return .object([:])
    }
}

@MainActor
private struct AskStatsHandler: AgentHandler {
    let method = "ask.stats"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        await AskLoop.shared.statsLog.snapshot()
    }
}
