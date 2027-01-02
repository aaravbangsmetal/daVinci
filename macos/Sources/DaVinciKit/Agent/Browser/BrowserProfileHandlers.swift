import Foundation

enum BrowserProfileHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(BrowserProfileListHandler())
        router.register(BrowserProfileCreateHandler())
        router.register(BrowserProfileRenameHandler())
        router.register(BrowserProfileRemoveHandler())
    }
}

@MainActor
enum BrowserProfileAccess {
    /// The store that the handlers and the consent prompt use. Checks swap it
    /// for a store on a temporary file, so they never touch the person's own.
    static var store: BrowserProfileStore = .shared

    static func id(_ raw: JSONValue?) throws -> UUID {
        guard let text = raw?.stringValue, let id = UUID(uuidString: text) else {
            throw AgentError(code: "invalid_params", message: "id must be a browser profile ID")
        }
        return id
    }

    static func name(_ raw: JSONValue?) throws -> String {
        guard let text = raw?.stringValue else {
            throw AgentError(code: "invalid_params", message: "name is required")
        }
        return text
    }

    static func profileJSON(_ profile: BrowserProfile) -> JSONValue {
        .object([
            "id": .string(profile.id.uuidString),
            "name": .string(profile.name),
        ])
    }

    /// Store failures name the problem, never a path or a WebKit message.
    static func agentError(_ error: Error) -> AgentError {
        switch error as? BrowserProfileError {
        case .invalidName:
            AgentError(
                code: "invalid_params",
                message: "name must be 1 to \(BrowserProfileStore.maxNameBytes) bytes without control, invisible or line-break characters"
            )
        case .duplicateName:
            AgentError(code: "invalid_params", message: "a browser profile with that name exists")
        case .limitReached:
            AgentError(
                code: "invalid_params",
                message: "at most \(BrowserProfileStore.maxProfiles) browser profiles are allowed"
            )
        case .notFound:
            AgentError(code: "not_found", message: "no browser profile with that id")
        case .unreadable:
            AgentError(code: "internal", message: "the browser profile list could not be read")
        case .saveFailed:
            AgentError(code: "internal", message: "the browser profile list could not be saved")
        case .dataRemovalFailed:
            AgentError(
                code: "internal",
                message: "the website data could not be removed; a pane may still use the profile"
            )
        case nil:
            AgentError(code: "internal", message: "the handler failed")
        }
    }
}

@MainActor
private struct BrowserProfileListHandler: AgentHandler {
    let method = "browser.profile.list"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        _ = try AgentPaneTabAccess.object(params)
        do {
            let profiles = try await BrowserProfileAccess.store.list()
            return .object(["profiles": .array(profiles.map(BrowserProfileAccess.profileJSON))])
        } catch {
            throw BrowserProfileAccess.agentError(error)
        }
    }
}

@MainActor
private struct BrowserProfileCreateHandler: AgentHandler {
    let method = "browser.profile.create"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let name = try BrowserProfileAccess.name(object["name"])
        do {
            return BrowserProfileAccess.profileJSON(
                try await BrowserProfileAccess.store.create(name: name)
            )
        } catch {
            throw BrowserProfileAccess.agentError(error)
        }
    }
}

@MainActor
private struct BrowserProfileRenameHandler: AgentHandler {
    let method = "browser.profile.rename"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let id = try BrowserProfileAccess.id(object["id"])
        let name = try BrowserProfileAccess.name(object["name"])
        do {
            return BrowserProfileAccess.profileJSON(
                try await BrowserProfileAccess.store.rename(id, to: name)
            )
        } catch {
            throw BrowserProfileAccess.agentError(error)
        }
    }
}

/// Deleting website data cannot be undone, so `AgentConsentGate` asks the
/// person before this runs.
@MainActor
private struct BrowserProfileRemoveHandler: AgentHandler {
    let method = "browser.profile.remove"
    let effect: AgentEffect = .needsPerson

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let id = try BrowserProfileAccess.id(object["id"])
        do {
            try await BrowserProfileAccess.store.remove(id)
        } catch {
            throw BrowserProfileAccess.agentError(error)
        }
        return .object(["id": .string(id.uuidString), "removed": .bool(true)])
    }
}
