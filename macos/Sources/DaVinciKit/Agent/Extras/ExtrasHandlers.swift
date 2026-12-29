enum ExtrasHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(UIFindHandler())
        router.register(PaneImageHandler())
        router.register(EventsSubscribeHandler())
        AgentFocusEventBridge.shared.start()
    }
}
