import AppKit
import Foundation
import Workspace

/// The pane kinds an agent can name. `WorkspacePaneKind` is the app model's
/// list; adding a case there fails `init(workspace:)` until the new kind has an
/// agent kind and a handler in `AgentPaneAgents`. D105 adds files, screen and
/// preview when P28.1 lands; P28.3 must not pretend they exist before then.
enum AgentPaneKind: String, CaseIterable, Sendable {
    case terminal
    case browser
    case screen

    init(workspace: WorkspacePaneKind) {
        switch workspace {
        case .terminal: self = .terminal
        case .browser: self = .browser
        case .screen: self = .screen
        }
    }
}

@MainActor
struct AgentResolvedPane {
    let paneID: String
    let kind: AgentPaneKind
    let host: (window: NSWindow, session: TerminalWindowSession)?
    let daemonSession: TerminalWindowSession
    let daemonTitle: String?
    let daemonURL: String?
}

/// Finds a pane in the live app mirror or in the daemon model behind one of the
/// attached sessions. Browser panes live only in the daemon model today, so
/// the resolver reads their kind from `window.list`.
@MainActor
enum AgentPaneResolver {
    static func resolve(_ raw: JSONValue?) async throws -> AgentResolvedPane {
        let paneID = try AgentExtrasValidation.pane(raw)
        let registry = AgentWindowRegistry.shared
        if let host = registry.host(ofPane: paneID) {
            return AgentResolvedPane(
                paneID: paneID,
                kind: .terminal,
                host: host,
                daemonSession: host.session,
                daemonTitle: host.session.agentPaneDetails(paneID: paneID)?.title,
                daemonURL: nil
            )
        }

        var visited = Set<ObjectIdentifier>()
        for (_, session) in registry.entries {
            guard visited.insert(ObjectIdentifier(session)).inserted else { continue }
            guard let listing = try? await listWindows(session) else { continue }
            guard let found = findPane(paneID, in: listing) else { continue }
            guard let workspaceKind = WorkspacePaneKind(rawValue: found.kind) else {
                throw AgentError(
                    code: "unsupported",
                    message: "the running daemon reported an unknown pane kind"
                )
            }
            return AgentResolvedPane(
                paneID: paneID,
                kind: AgentPaneKind(workspace: workspaceKind),
                host: nil,
                daemonSession: session,
                daemonTitle: found.title,
                daemonURL: found.url
            )
        }
        throw AgentError(code: "not_found", message: "no such pane")
    }

    private struct FoundPane {
        let kind: String
        let title: String?
        let url: String?
    }

    private static func listWindows(
        _ session: TerminalWindowSession
    ) async throws -> [[String: Any]] {
        var windows: [[String: Any]] = []
        var offset: Int? = 0
        var pages = 0
        while let start = offset, pages < 64 {
            pages += 1
            let json = start == 0 ? "{}" : "{\"offset\":\(start)}"
            let data = try await session.agentRequest(
                method: "window.list",
                paramsJSON: Data(json.utf8)
            )
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                throw AgentError(code: "internal", message: "the daemon returned an invalid window list")
            }
            if let page = object["windows"] as? [[String: Any]] {
                windows.append(contentsOf: page)
            }
            if let next = object["next_offset"] as? NSNumber {
                let value = next.intValue
                offset = value > start ? value : nil
            } else {
                offset = nil
            }
        }
        return windows
    }

    private static func findPane(_ paneID: String, in windows: [[String: Any]]) -> FoundPane? {
        for window in windows {
            guard let tabs = window["tabs"] as? [[String: Any]] else { continue }
            for tab in tabs {
                guard let panes = tab["panes"] as? [[String: Any]] else { continue }
                for pane in panes {
                    guard pane["pane_id"] as? String == paneID else { continue }
                    return FoundPane(
                        kind: pane["kind"] as? String ?? "terminal",
                        title: pane["title"] as? String,
                        url: pane["url"] as? String
                    )
                }
            }
        }
        return nil
    }
}

@MainActor
enum AgentDaemonRequest {
    static func call(
        _ session: TerminalWindowSession,
        method: String,
        params: [String: Any]
    ) async throws -> [String: Any] {
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: params)
        } catch {
            throw AgentError(code: "invalid_params", message: "params could not be encoded")
        }
        do {
            let result = try await session.agentRequest(method: method, paramsJSON: data)
            guard let object = try JSONSerialization.jsonObject(with: result) as? [String: Any]
            else {
                throw AgentError(code: "internal", message: "the daemon returned an invalid result")
            }
            return object
        } catch let error as AgentError {
            throw error
        } catch let DavinciClientError.daemon(code, message) {
            if code == "unknown_method" {
                throw AgentError(code: "unsupported", message: message)
            }
            throw AgentError(code: code, message: message)
        } catch {
            throw AgentError(code: "internal", message: "the daemon request failed")
        }
    }
}

@MainActor
protocol AgentPaneKindAgent {
    func read(
        _ pane: AgentResolvedPane,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue

    func act(
        _ pane: AgentResolvedPane,
        action: String,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue
}

/// One handler per pane kind. The exhaustive switch keeps a new kind from
/// shipping without both `pane.read` and `pane.act`.
@MainActor
enum AgentPaneAgents {
    static func handler(for kind: AgentPaneKind) -> (any AgentPaneKindAgent)? {
        switch kind {
        case .terminal: TerminalPaneKindAgent()
        case .browser: BrowserPaneKindAgent()
        case .screen: ScreenPaneKindAgent()
        }
    }

    /// Every agent pane kind has a non-nil handler. `AgentPaneKind.init`
    /// switches exhaustively over `WorkspacePaneKind`, so a new app pane kind
    /// fails to compile until it reaches this list and the switch above.
    static var everyKindHasHandler: Bool {
        AgentPaneKind.allCases.allSatisfy { handler(for: $0) != nil }
    }
}

/// `pane.read {pane, kind?, source?, limit?}` (docs/agents.md): a structured
/// snapshot of the pane, shaped by its kind.
@MainActor
struct PaneReadHandler: AgentHandler {
    let method = "pane.read"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let pane = try await AgentPaneResolver.resolve(object["pane"])
        try AgentPaneActValidation.matchesKind(object["kind"], pane.kind)
        guard let handler = AgentPaneAgents.handler(for: pane.kind) else {
            throw AgentError(code: "unsupported", message: "this pane kind has no agent path")
        }
        return try await handler.read(pane, params: object, context: context)
    }
}

/// `pane.act {pane, kind?, action, ...}` (docs/agents.md): performs one of the
/// pane kind's actions.
@MainActor
struct PaneActHandler: AgentHandler {
    let method = "pane.act"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let pane = try await AgentPaneResolver.resolve(object["pane"])
        try AgentPaneActValidation.matchesKind(object["kind"], pane.kind)
        guard let action = object["action"]?.stringValue, !action.isEmpty else {
            throw AgentError(code: "invalid_params", message: "action must be a non-empty string")
        }
        guard let handler = AgentPaneAgents.handler(for: pane.kind) else {
            throw AgentError(code: "unsupported", message: "this pane kind has no agent path")
        }
        return try await handler.act(pane, action: action, params: object, context: context)
    }
}

enum AgentPaneActValidation {
    static var kindList: String {
        AgentPaneKind.allCases.map(\.rawValue).joined(separator: ", ")
    }

    static func matchesKind(_ raw: JSONValue?, _ actual: AgentPaneKind) throws {
        guard let raw else { return }
        guard let text = raw.stringValue, let requested = AgentPaneKind(rawValue: text) else {
            throw AgentError(code: "invalid_params", message: "unknown pane kind; expected one of \(kindList)")
        }
        guard requested == actual else {
            throw AgentError(code: "invalid_params", message: "kind does not match the pane")
        }
    }

    static func optionalString(
        _ object: [String: JSONValue],
        _ name: String
    ) throws -> String? {
        guard let raw = object[name] else { return nil }
        guard let value = raw.stringValue else {
            throw AgentError(code: "invalid_params", message: "\(name) must be a string")
        }
        return value
    }

    static func optionalBool(
        _ object: [String: JSONValue],
        _ name: String
    ) throws -> Bool? {
        guard let raw = object[name] else { return nil }
        guard let value = raw.boolValue else {
            throw AgentError(code: "invalid_params", message: "\(name) must be a boolean")
        }
        return value
    }

    static func optionalLimit(
        _ object: [String: JSONValue],
        name: String = "limit"
    ) throws -> Int? {
        guard let raw = object[name] else { return nil }
        guard let value = raw.numberValue,
              value.isFinite,
              value == value.rounded(),
              value >= 0,
              value <= Double(UInt32.max)
        else {
            throw AgentError(code: "invalid_params", message: "\(name) must be a non-negative whole number")
        }
        return Int(value)
    }
}
