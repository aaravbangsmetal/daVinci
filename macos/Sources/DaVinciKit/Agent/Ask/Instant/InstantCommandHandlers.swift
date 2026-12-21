enum InstantCommandHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        _ = router
        InstantCommandExecutor.shared.rebuildTable()
    }
}
