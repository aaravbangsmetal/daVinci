enum CodexBrainHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(BrainWriteHandler())
    }
}
