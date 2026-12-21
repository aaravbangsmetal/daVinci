enum AnswersAndMarksHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        AnswersAndMarksController.shared.start()
        CompanionOverlay.shared.start()
    }
}
