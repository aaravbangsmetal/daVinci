enum InstantCommandHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        InstantCommands.warm()
    }
}
