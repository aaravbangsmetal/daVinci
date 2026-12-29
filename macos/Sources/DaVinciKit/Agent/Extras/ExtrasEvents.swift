import AppKit
import Foundation

/// Publishes `focus` events when the focused pane changes. The registry has
/// no change hook, so a light main-run-loop timer compares the live focused
/// pane; `note(paneID:)` is also the single comparison point tests drive.
@MainActor
final class AgentFocusEventBridge: NSObject {
    static let shared = AgentFocusEventBridge()

    private var timer: Timer?
    private var lastPane: String?

    private override init() {
        super.init()
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(
            timeInterval: 0.05,
            target: self,
            selector: #selector(timerFired(_:)),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func reset() {
        lastPane = nil
    }

    @objc private func timerFired(_ timer: Timer) {
        poll()
    }

    func poll() {
        guard let pane = currentFocusedPane() else { return }
        note(paneID: pane)
    }

    /// Publishes once per change, so later polls with the same pane are quiet.
    func note(paneID: String) {
        guard paneID != lastPane else { return }
        lastPane = paneID
        AppEndpoint.publish(kind: "focus", data: .object(["pane": .string(paneID)]))
    }

    private func currentFocusedPane() -> String? {
        let registry = AgentWindowRegistry.shared
        if let key = NSApp.keyWindow,
           let session = registry.session(for: key),
           let pane = session.selectedPaneID
        {
            return pane
        }
        for (_, session) in registry.entries {
            if let pane = session.selectedPaneID { return pane }
        }
        return nil
    }
}

/// `events.subscribe {kinds}` (docs/protocol.md#app-methods): register this
/// connection for `focus`, `action`, `config` and other protocol events.
@MainActor
struct EventsSubscribeHandler: AgentHandler {
    let method = "events.subscribe"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        guard let raw = object["kinds"]?.arrayValue, !raw.isEmpty else {
            throw AgentError(
                code: "invalid_params",
                message: "kinds must be a non-empty array of strings"
            )
        }
        var kinds: [String] = []
        kinds.reserveCapacity(raw.count)
        for item in raw {
            guard case .string(let kind) = item,
                  !kind.isEmpty,
                  kind.utf8.count <= 64
            else {
                throw AgentError(
                    code: "invalid_params",
                    message: "kinds must be a non-empty array of strings"
                )
            }
            kinds.append(kind)
        }
        guard let id = AppEndpoint.subscribeCurrent(kinds: kinds) else {
            throw AgentError(code: "internal", message: "no endpoint connection for this call")
        }
        return .object(["subscription": .number(Double(id))])
    }
}
