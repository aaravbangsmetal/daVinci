import Foundation

/// One `ui.find` search over a pane's retained rows.
struct AgentFindOutcome: Equatable, Sendable {
    let matches: Int
    let current: Int?
}

enum AgentPaneFinder {
    /// Runs the same incremental search the find bar uses, off the main
    /// actor, and reports the match count and the 1-based current match.
    static func find(
        lines: [FindLine],
        version: UInt64,
        query: String
    ) async -> AgentFindOutcome {
        await Task.detached(priority: .userInitiated) {
            guard !query.isEmpty, !lines.isEmpty else {
                return AgentFindOutcome(matches: 0, current: nil)
            }
            var session = FindSession()
            session.setContent(lines, version: version)
            session.update(query: query)
            while session.searchStep(budgetSeconds: 0.01) {}
            let matches = min(session.matchCount, Int(UInt32.max))
            return AgentFindOutcome(
                matches: matches,
                current: session.currentIndex.map { $0 + 1 }
            )
        }.value
    }
}

/// `ui.find {pane, query}` (docs/protocol.md#app-methods): match count and
/// current match for one pane, never the matched text.
@MainActor
struct UIFindHandler: AgentHandler {
    let method = "ui.find"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let pane = try AgentExtrasValidation.pane(object["pane"])
        guard let query = object["query"]?.stringValue else {
            throw AgentError(code: "invalid_params", message: "query must be a string")
        }
        guard let host = AgentWindowRegistry.shared.host(ofPane: pane),
              let view = host.session.paneView(forPaneID: pane)
        else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        var lines = view.findContentLines()
        var version = view.findContentVersion
        var outcome = await AgentPaneFinder.find(
            lines: lines,
            version: version,
            query: query
        )
        // The app mirror can lag the daemon by a frame right after output; a
        // fresh frame updates the version, so wait briefly before reporting no
        // match.
        var waited = 0
        while outcome.matches == 0, waited < 250 {
            try? await Task.sleep(for: .milliseconds(25))
            waited += 25
            let nextVersion = view.findContentVersion
            guard nextVersion != version else { continue }
            version = nextVersion
            lines = view.findContentLines()
            outcome = await AgentPaneFinder.find(
                lines: lines,
                version: version,
                query: query
            )
        }
        var result: [String: JSONValue] = ["matches": .number(Double(outcome.matches))]
        if let current = outcome.current {
            result["current"] = .number(Double(current))
        }
        return .object(result)
    }
}
