enum CompanionHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        CompanionOverlay.shared.start()
    }
}
