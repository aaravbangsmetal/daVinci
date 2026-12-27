import Foundation

enum ConfigSchemaHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(ConfigSchemaHandler())
        router.register(ConfigGetHandler())
        router.register(ConfigSetHandler())
        router.register(ConfigUndoHandler())
    }
}

/// The previous value of each setting an agent changed, newest last, so
/// `config.undo` restores it. Bounded; only non-person-only keys are pushed.
@MainActor
public final class AgentConfigUndo {
    public static let shared = AgentConfigUndo()
    private var stack: [(key: String, value: JSONValue)] = []
    private let limit = 64

    private init() {}

    func record(key: String, previous: JSONValue) {
        stack.append((key, previous))
        if stack.count > limit { stack.removeFirst(stack.count - limit) }
    }

    func pop() -> (key: String, value: JSONValue)? {
        stack.popLast()
    }

    public func reset() {
        stack.removeAll()
    }
}

enum AgentConfigAccess {
    static func fileURL() -> URL {
        ConfigFile.defaultURL()
    }

    /// Reads the file off the main thread. A missing file is the defaults; a
    /// file that does not parse falls back to the app's last good values.
    @MainActor
    static func load() async -> AppConfig {
        let url = fileURL()
        let result = await Task.detached {
            ConfigFile.load(at: url, createIfMissing: false)
        }.value
        switch result {
        case .success(let config):
            return config
        case .failure:
            return AgentWindowRegistry.shared.configuration()
        }
    }

    static func validatedCandidate(key: String, rendered: String, at url: URL? = nil) throws -> AppConfig {
        let text: String
        if key.hasPrefix("shortcut.") {
            let fileURL = url ?? Self.fileURL()
            let existing = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            text = ConfigTextPatch.applying([ConfigEdit(key: key, value: rendered)], to: existing)
        } else {
            text = "\(key) = \(rendered)\n"
        }
        do {
            return try ConfigLoader.parse(Data(text.utf8))
        } catch let error as ConfigError {
            throw AgentError(code: "invalid_params", message: error.reason)
        } catch {
            throw AgentError(code: "invalid_params", message: "the value could not be read")
        }
    }

    static func value(for key: String, in config: AppConfig) -> JSONValue? {
        if let entry = ConfigSchema.entry(for: key) {
            return entry.read(config)
        }
        if key.hasPrefix("agents.") && key.hasSuffix(".command") {
            let name = String(key.dropFirst("agents.".count).dropLast(".command".count))
            return config.agentCommands[name].map { .string($0) }
        }
        return nil
    }
}

@MainActor
private struct ConfigSchemaHandler: AgentHandler {
    let method = "config.schema"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard params.objectValue != nil else {
            throw AgentError(code: "invalid_params", message: "params must be an object")
        }
        return .object(["keys": .array(ConfigSchema.entries.map(\.json))])
    }
}

@MainActor
private struct ConfigGetHandler: AgentHandler {
    let method = "config.get"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        var keys: [String]?
        if let raw = params["keys"] {
            guard case .array(let items) = raw else {
                throw AgentError(code: "invalid_params", message: "keys must be an array of strings")
            }
            var requested: [String] = []
            for item in items {
                guard case .string(let key) = item else {
                    throw AgentError(code: "invalid_params", message: "keys must be an array of strings")
                }
                guard ConfigSchema.isKnownKey(key) else {
                    throw AgentError(code: "invalid_params", message: "unknown setting \"\(key)\"")
                }
                requested.append(key)
            }
            keys = requested
        }
        let config = await AgentConfigAccess.load()
        let all = ConfigSchema.values(for: config)
        if let keys {
            var values: [String: JSONValue] = [:]
            for key in keys {
                if let value = all[key] { values[key] = value }
            }
            return .object(["values": .object(values)])
        }
        return .object(["values": .object(all)])
    }
}

@MainActor
private struct ConfigSetHandler: AgentHandler {
    let method = "config.set"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard let key = params["key"]?.stringValue, !key.isEmpty else {
            throw AgentError(code: "invalid_params", message: "key is required")
        }
        guard ConfigSchema.isKnownKey(key) else {
            throw AgentError(code: "invalid_params", message: "unknown setting \"\(key)\"")
        }
        if ConfigSchema.entry(for: key)?.personOnly == true {
            throw AgentError(code: "denied", message: "person_only")
        }
        guard let value = params["value"] else {
            throw AgentError(code: "invalid_params", message: "value is required")
        }
        guard let rendered = ConfigSchema.render(value) else {
            throw AgentError(
                code: "invalid_params",
                message: "value must be a boolean, number or string"
            )
        }
        // Validate with the loader before touching the file, so a hostile
        // value is rejected with exactly the message a hand edit gets.
        _ = try AgentConfigAccess.validatedCandidate(key: key, rendered: rendered)

        let url = AgentConfigAccess.fileURL()
        let before = await AgentConfigAccess.load()
        let previous = AgentConfigAccess.value(for: key, in: before) ?? .null
        let edit = ConfigEdit(key: key, value: rendered)
        let writeResult = await Task.detached {
            ConfigWriter.write([edit], to: url)
        }.value
        switch writeResult {
        case .success:
            break
        case .failure(let error):
            switch error {
            case .invalid(let configError):
                throw AgentError(code: "internal", message: configError.reason)
            case .busy:
                throw AgentError(code: "internal", message: "the file kept changing")
            case .read(let configError), .write(let configError):
                throw AgentError(code: "internal", message: configError.reason)
            }
        }
        AgentWindowRegistry.shared.reloadConfiguration()
        let after = await AgentConfigAccess.load()
        let applied = AgentConfigAccess.value(for: key, in: after) ?? value
        AgentConfigUndo.shared.record(key: key, previous: previous)
        AppEndpoint.publish(
            kind: "config",
            data: .object(["key": .string(key), "by": .string(context.agentName ?? context.clientKind)])
        )
        return .object([
            "key": .string(key),
            "value": applied,
            "previous": previous,
            "applied": .bool(true),
        ])
    }
}

@MainActor
private struct ConfigUndoHandler: AgentHandler {
    let method = "config.undo"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard let entry = AgentConfigUndo.shared.pop() else {
            throw AgentError(code: "not_found", message: "nothing to undo")
        }
        guard let rendered = ConfigSchema.render(entry.value) else {
            throw AgentError(code: "internal", message: "the previous value could not be written")
        }
        _ = try AgentConfigAccess.validatedCandidate(key: entry.key, rendered: rendered)
        let url = AgentConfigAccess.fileURL()
        let edit = ConfigEdit(key: entry.key, value: rendered)
        let writeResult = await Task.detached {
            ConfigWriter.write([edit], to: url)
        }.value
        if case .failure(let error) = writeResult {
            throw AgentError(code: "internal", message: error.description)
        }
        AgentWindowRegistry.shared.reloadConfiguration()
        AppEndpoint.publish(kind: "config", data: .object(["key": .string(entry.key)]))
        return .object(["key": .string(entry.key), "value": entry.value])
    }
}
