import AppKit
import CDavinci
import Darwin
import Foundation

/// The local app endpoint on `app.sock` (docs/protocol.md#app-endpoint).
/// It speaks the daemon's 24-byte frame header and control JSON, listens
/// only for processes owned by the same user, and runs every connection on
/// its own serial queue.
@MainActor
public enum AppEndpoint {
    private static var server: AgentEndpointServer?
    private static var ready = false

    /// The `app_build` string in `WELCOME`. The C library carries the build
    /// version the app was linked with.
    nonisolated public static let appBuild: String = {
        if let raw = davinci_client_version() {
            let value = String(cString: raw)
            if !value.isEmpty { return value }
        }
        return "dev"
    }()

    /// True once the endpoint is accepting calls. False while the app is
    /// still launching or after it stops; calls answer `app_not_ready`.
    public static var isReady: Bool { ready }

    /// The socket path in use, once started.
    public static var activeSocketPath: String? { server?.socketPath }

    /// `DAVINCI_APP_SOCKET` when set, otherwise `app.sock` beside the daemon
    /// socket the app is using. Panes find it from `DAVINCI_SOCKET`'s
    /// directory, so the daemon and the pane environment stay unchanged.
    public static func defaultSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let custom = environment["DAVINCI_APP_SOCKET"], !custom.isEmpty {
            return custom
        }
        let daemon = TerminalDaemonLocator.selectedSocketPath(environment: environment)
        return URL(fileURLWithPath: daemon)
            .deletingLastPathComponent()
            .appendingPathComponent("app.sock")
            .path
    }

    /// Start on the configured path. Idempotent while already running.
    public static func start() {
        guard server == nil else { return }
        _ = start(socketPath: defaultSocketPath())
    }

    /// Start on an explicit path, for tests and isolated profiles. Returns
    /// false when another endpoint is already listening there or the socket
    /// cannot be created.
    @discardableResult
    public static func start(socketPath: String, ready isReady: Bool = true) -> Bool {
        guard server == nil else { return false }
        do {
            let created = try AgentEndpointServer(socketPath: socketPath)
            server = created
            created.start()
            ready = isReady
            // Tests and tools in this process (and children it starts) find
            // the endpoint from the environment.
            setenv("DAVINCI_APP_SOCKET", socketPath, 1)
            return true
        } catch AgentEndpointError.alreadyRunning {
            return false
        } catch {
            FileHandle.standardError.write(
                Data("daVinci: app endpoint could not start on \(socketPath)\n".utf8)
            )
            return false
        }
    }

    /// Stop listening and close every connection. The socket file is removed.
    public static func stop() {
        server?.stop()
        server = nil
        ready = false
    }

    /// Called by the connection while a request runs; only the handler body
    /// itself runs on the main actor. The consent gate and the activity log
    /// see the method and target IDs, never parameter text.
    @MainActor
    static func perform(
        method: String,
        params: JSONValue,
        context: AgentCallContext
    ) async -> Result<JSONValue, AgentError> {
        guard ready else {
            return .failure(
                AgentError(code: "app_not_ready", message: "The app is still launching.")
            )
        }
        let label = AgentConsentGate.agentLabel(context)
        let targetPane = params["pane"]?.stringValue ?? context.pane
        let actionID = method == "actions.invoke" ? params["action"]?.stringValue : nil
        let step = actionID ?? (method == "config.set" ? (params["key"]?.stringValue ?? method) : method)
        let activity = AgentActivityCenter.shared.begin(agent: label, step: step, pane: targetPane)
        let loggedAction: String
        if let actionID {
            loggedAction = "\(method):\(actionID)"
        } else if method == "config.set", let key = params["key"]?.stringValue {
            loggedAction = "\(method):\(key)"
        } else {
            loggedAction = method
        }

        let result: Result<JSONValue, AgentError>
        if let refusal = await AgentConsentGate.shared.refusal(
            method: method,
            params: params,
            context: context
        ) {
            result = .failure(refusal)
        } else {
            let tracksPanes = createsPanes(actionID)
            let before = tracksPanes ? livePaneIDs() : []
            result = await AgentRouter.shared.handle(method: method, params: params, context: context)
            if tracksPanes, case .success = result {
                noteNewPanes(createdAfter: before, context: context)
            }
            if case .success = result {
                AgentActivityCenter.shared.end(activity)
                recordLoggedAction(loggedAction, targetPane: targetPane, label: label, result: "ok")
                AppEndpoint.publish(
                    kind: "action",
                    data: .object([
                        "action": .string(actionID ?? method),
                        "pane": targetPane.map { .string($0) } ?? .null,
                        "agent": .string(label),
                    ])
                )
                return result
            }
        }
        AgentActivityCenter.shared.end(activity)
        let code: String
        if case .failure(let error) = result { code = error.code } else { code = "ok" }
        recordLoggedAction(loggedAction, targetPane: targetPane, label: label, result: code)
        return result
    }

    private static func recordLoggedAction(
        _ action: String,
        targetPane: String?,
        label: String,
        result: String
    ) {
        AgentActivityLog.shared.record(
            action: action,
            pane: targetPane,
            agent: label,
            result: result
        )
    }

    private static func livePaneIDs() -> Set<String> {
        var ids = Set<String>()
        for (_, session) in AgentWindowRegistry.shared.entries {
            for tab in session.tabs {
                ids.formUnion(tab.paneIDs)
            }
        }
        return ids
    }

    private static func createsPanes(_ actionID: String?) -> Bool {
        guard let actionID, let action = ShortcutAction(rawValue: actionID) else { return false }
        switch action {
        case .splitRight, .splitDown, .splitLeft, .splitUp, .newTab, .newWindow,
             .goToDirectory:
            return true
        default:
            return false
        }
    }

    /// A new pane arrives from the daemon a moment after the split; watch
    /// briefly so the pane the agent opened is known as its own.
    private static func noteNewPanes(createdAfter before: Set<String>, context: AgentCallContext) {
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                let created = livePaneIDs().subtracting(before)
                if !created.isEmpty {
                    AgentConsentGate.shared.noteCreatedPanes(Array(created), for: context)
                    return
                }
            }
        }
    }

    // MARK: - Events

    /// Registers a subscription for the connection whose handler is running
    /// and returns its ID. `events.subscribe` uses this.
    public static func subscribeCurrent(kinds: [String]) -> UInt64? {
        guard let connection = AgentEndpointConnection.currentConnection else { return nil }
        return connection.addSubscription(kinds: kinds)
    }

    /// Push one event to every subscribed connection. An overrun (more than
    /// 256 queued events) ends the subscription with `RESYNC`.
    public static func publish(kind: String, data: JSONValue) {
        server?.publish(kind: kind, data: data)
    }

    /// Sends a `brain.write` request to the active relay client, if connected.
    public static func sendBrainWrite(_ line: String) {
        server?.sendBrainWrite(line)
    }
}
