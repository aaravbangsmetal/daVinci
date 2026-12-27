import Foundation
import Workspace

enum ConsentHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(ConsentInputHandler())
    }
}

/// `consent.input {pane, step?}` asks the person to let the calling agent type
/// in a pane it did not create (docs/agents.md#consent-and-safety). A grant
/// lasts per pane per session; the call waits up to 60 s for the answer and
/// answers `denied` with `reason:"needs_grant"` if the person declines.
@MainActor
private struct ConsentInputHandler: AgentHandler {
    let method = "consent.input"
    let effect: AgentEffect = .input

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard let pane = params["pane"]?.stringValue, WorkspaceID(pane) != nil else {
            throw AgentError(code: "invalid_params", message: "pane must be a 32-digit id")
        }
        if let raw = params["step"] {
            guard case .string = raw else {
                throw AgentError(code: "invalid_params", message: "step must be a string")
            }
        }
        if let refusal = await AgentConsentGate.shared.requireInputGrant(
            pane: pane,
            context: context
        ) {
            throw refusal
        }
        return .object(["granted": .bool(true)])
    }
}
