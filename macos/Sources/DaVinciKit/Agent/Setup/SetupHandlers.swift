import Foundation

/// The `setup.status` app method: the same live status Settings › Agents
/// shows, read for a calling agent. Setup itself runs in a visible pane.
enum SetupHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(SetupStatusHandler())
    }
}

struct SetupStatusHandler: AgentHandler {
    let method = "setup.status"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        _ = params
        _ = context
        let commands: [String: String]
        switch ConfigFile.load(at: ConfigFile.defaultURL(), createIfMissing: false) {
        case .success(let config): commands = config.agentCommands
        case .failure: commands = AppConfig.default.agentCommands
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let environment = ProcessInfo.processInfo.environment
        let status = await Task.detached(priority: .utility) {
            SetupStatusReader.snapshot(commands: commands, home: home, environment: environment)
        }.value
        return status.jsonValue
    }
}
