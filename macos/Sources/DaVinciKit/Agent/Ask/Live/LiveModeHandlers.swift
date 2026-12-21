enum LiveModeHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        // Live mode is driven by the person's talk key and Stop, not by an app
        // endpoint method; the protocol has no live call to register.
    }
}
