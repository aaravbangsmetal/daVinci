import Foundation

/// One streaming brain over HTTP. Shared driver for the three providers.
final class BrainHTTPCore: BrainModelListing, @unchecked Sendable {
    let kind: BrainHTTPKind
    let baseURL: URL
    let model: String
    let apiKey: String?
    let thinking: String
    let transport: any BrainHTTPTransport

    private let lock = NSLock()
    private var activeTask: Task<Void, Never>?

    init(
        kind: BrainHTTPKind,
        baseURL: URL,
        model: String,
        apiKey: String?,
        thinking: String,
        transport: any BrainHTTPTransport
    ) {
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.thinking = thinking
        self.transport = transport
    }

    func stop() {
        lock.lock()
        activeTask?.cancel()
        activeTask = nil
        lock.unlock()
    }

    func stream(_ turn: BrainTurn) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !model.isEmpty else { throw BrainProviderError.missingModel }
                    try await self.run(turn, continuation: continuation)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: BrainProviderError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            lock.lock()
            activeTask = task
            lock.unlock()
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func warm() async {
        _ = try? await models()
    }

    func models() async throws -> [BrainModel] {
        var request = URLRequest(url: BrainURLPolicy.endpoint(base: baseURL, kind: kind, chat: false))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        applyHeaders(to: &request)
        let reply = try await transport.request(request)
        if reply.statusCode == 401 { throw BrainProviderError.unauthorized }
        guard (200..<300).contains(reply.statusCode) else {
            let message = BrainErrorParsing.message(from: reply.body)
                ?? String(data: reply.body.prefix(300), encoding: .utf8)
                ?? "HTTP \(reply.statusCode)"
            throw BrainProviderError.http(status: reply.statusCode, message: message)
        }
        return Self.parseModels(reply.body)
    }

    private static func parseModels(_ body: Data) -> [BrainModel] {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: body),
              let items = root["data"]?.arrayValue
        else { return [] }
        var seen = Set<String>()
        var models: [BrainModel] = []
        for item in items {
            guard let id = item["id"]?.stringValue ?? item["name"]?.stringValue, !id.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }
            let display = item["display_name"]?.stringValue
                ?? item["displayName"]?.stringValue
                ?? item["name"]?.stringValue
                ?? id
            models.append(BrainModel(id: id, displayName: display))
        }
        return models
    }

    private func applyHeaders(to request: inout URLRequest) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switch kind {
        case .openAI, .compatible, .local:
            if let apiKey, !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        case .anthropic:
            if let apiKey, !apiKey.isEmpty {
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
    }

    private func makeRequest(_ turn: BrainTurn) throws -> URLRequest {
        var request = URLRequest(url: BrainURLPolicy.endpoint(base: baseURL, kind: kind, chat: true))
        request.httpMethod = "POST"
        applyHeaders(to: &request)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let fixed = BrainPrompt.fixedInstructions
        let catalog = BrainPrompt.catalog(turn)
        let perTurn = BrainPrompt.perTurn(turn)
        let image = turn.frame.flatMap(BrainPrompt.image)

        let body: JSONValue
        switch kind {
        case .openAI:
            var instructions = fixed
            if let catalog { instructions += "\n\nCatalog:\n" + catalog }
            var content: [JSONValue] = []
            if let image {
                content.append(.object([
                    "type": .string("input_image"),
                    "image_url": .string("data:\(image.mediaType);base64,\(image.data)"),
                ]))
            }
            content.append(.object(["type": .string("input_text"), "text": .string(perTurn)]))
            body = .object([
                "model": .string(model),
                "instructions": .string(instructions),
                "input": .array([.object([
                    "role": .string("user"),
                    "content": .array(content),
                ])]),
                "stream": .bool(true),
                "store": .bool(false),
            ])
        case .anthropic:
            var system: [JSONValue] = [
                .object([
                    "type": .string("text"),
                    "text": .string(fixed),
                    "cache_control": .object(["type": .string("ephemeral")]),
                ]),
            ]
            if let catalog, !catalog.isEmpty {
                system.append(.object([
                    "type": .string("text"),
                    "text": .string(catalog),
                ]))
            }
            var content: [JSONValue] = [
                .object(["type": .string("text"), "text": .string(perTurn)]),
            ]
            if let image {
                content.append(.object([
                    "type": .string("image"),
                    "source": .object([
                        "type": .string("base64"),
                        "media_type": .string(image.mediaType),
                        "data": .string(image.data),
                    ]),
                ]))
            }
            body = .object([
                "model": .string(model),
                "max_tokens": .number(1024),
                "stream": .bool(true),
                "system": .array(system),
                "messages": .array([.object([
                    "role": .string("user"),
                    "content": .array(content),
                ])]),
            ])
        case .compatible, .local:
            var messages: [JSONValue] = [
                .object(["role": .string("system"), "content": .string(fixed)]),
            ]
            if let catalog, !catalog.isEmpty {
                messages.append(.object(["role": .string("system"), "content": .string(catalog)]))
            }
            let userContent: JSONValue
            if let image {
                userContent = .array([
                    .object(["type": .string("text"), "text": .string(perTurn)]),
                    .object([
                        "type": .string("image_url"),
                        "image_url": .object(["url": .string("data:\(image.mediaType);base64,\(image.data)")]),
                    ]),
                ])
            } else {
                userContent = .string(perTurn)
            }
            messages.append(.object(["role": .string("user"), "content": userContent]))
            body = .object([
                "model": .string(model),
                "stream": .bool(true),
                "messages": .array(messages),
            ])
        }
        request.httpBody = Data(body.jsonLine().utf8)
        return request
    }

    private func run(
        _ turn: BrainTurn,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        let request = try makeRequest(turn)
        let reply = try await transport.stream(request)
        if reply.statusCode == 401 { throw BrainProviderError.unauthorized }
        guard (200..<300).contains(reply.statusCode) else {
            throw await Self.httpFailure(status: reply.statusCode, lines: reply.lines)
        }

        var parser = BrainSSEParser()
        var completed = false
        for try await line in reply.lines {
            try Task.checkCancellation()
            for event in parser.feed(line) {
                if try handle(event: event, continuation: continuation) {
                    completed = true
                }
            }
        }
        for event in parser.finish() {
            if try handle(event: event, continuation: continuation) {
                completed = true
            }
        }
        try Task.checkCancellation()
        guard completed else { throw BrainProviderError.incompleteStream }
    }

    /// Returns true when the stream's terminal event arrived.
    private func handle(
        event: (event: String, data: String),
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) throws -> Bool {
        if event.data == "[DONE]" { return true }
        guard let value = JSONValue.parseLine(event.data) else {
            guard event.data.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            return false
        }

        switch kind {
        case .openAI:
            let type = value["type"]?.stringValue ?? event.event
            switch type {
            case "response.output_text.delta":
                if let delta = value["delta"]?.stringValue, !delta.isEmpty {
                    continuation.yield(delta)
                }
            case "response.completed":
                return true
            case "response.failed", "error":
                let message = value["response"]?["error"]?["message"]?.stringValue
                    ?? value["message"]?.stringValue
                    ?? value["error"]?["message"]?.stringValue
                    ?? "the provider reported an error"
                throw BrainProviderError.modelError(message)
            default:
                break
            }
            return false
        case .anthropic:
            let type = value["type"]?.stringValue ?? event.event
            switch type {
            case "content_block_delta":
                let delta = value["delta"]
                if delta?["type"]?.stringValue == "text_delta", let text = delta?["text"]?.stringValue, !text.isEmpty {
                    continuation.yield(text)
                }
            case "message_stop":
                return true
            case "error":
                let message = value["error"]?["message"]?.stringValue
                    ?? value["message"]?.stringValue
                    ?? "the provider reported an error"
                throw BrainProviderError.modelError(message)
            default:
                break
            }
            return false
        case .compatible, .local:
            if value["error"] != nil {
                let message = value["error"]?["message"]?.stringValue
                    ?? value["error"]?.stringValue
                    ?? "the provider reported an error"
                throw BrainProviderError.modelError(message)
            }
            let choice = value["choices"]?.arrayValue?.first
            let delta = choice?["delta"]?["content"]
            if let text = delta?.stringValue, !text.isEmpty {
                continuation.yield(text)
            } else if let parts = delta?.arrayValue {
                for part in parts {
                    if let text = part["text"]?.stringValue, !text.isEmpty {
                        continuation.yield(text)
                    }
                }
            }
            if let text = choice?["text"]?.stringValue, !text.isEmpty {
                continuation.yield(text)
            }
            return false
        }
    }

    private static func httpFailure(
        status: Int,
        lines: AsyncThrowingStream<String, Error>
    ) async -> BrainProviderError {
        var body = ""
        do {
            var count = 0
            for try await line in lines {
                body += line
                count += 1
                if count >= 32 || body.utf8.count > 64 * 1024 { break }
            }
        } catch {
            // The status already tells the story; keep whatever arrived.
        }
        if status == 401 { return .unauthorized }
        let message = BrainErrorParsing.message(from: body)
            ?? (body.isEmpty ? "HTTP \(status)" : String(body.prefix(300)))
        return .http(status: status, message: message)
    }
}

public final class OpenAIBrain: BrainProvider, BrainModelListing, @unchecked Sendable {
    private let core: BrainHTTPCore

    public init(
        apiKey: String,
        baseURL: String? = nil,
        model: String,
        thinking: String = "",
        transport: (any BrainHTTPTransport)? = nil
    ) throws {
        guard !apiKey.isEmpty else { throw BrainProviderError.missingKey }
        let chosen = (baseURL?.isEmpty == false ? baseURL! : "https://api.openai.com/v1")
        let url = try BrainURLPolicy.validate(baseURL: chosen, hasKey: true)
        let wire = transport ?? URLSessionBrainTransport(allowedHost: url.host ?? "", allowInsecure: false)
        core = BrainHTTPCore(
            kind: .openAI,
            baseURL: url,
            model: model,
            apiKey: apiKey,
            thinking: thinking,
            transport: wire
        )
    }

    public func stream(_ turn: BrainTurn) -> AsyncThrowingStream<String, Error> {
        core.stream(turn)
    }

    public func stop() async {
        core.stop()
    }

    public func models() async throws -> [BrainModel] {
        try await core.models()
    }

    public func warm() async {
        await core.warm()
    }
}

public final class AnthropicBrain: BrainProvider, BrainModelListing, @unchecked Sendable {
    private let core: BrainHTTPCore

    public init(
        apiKey: String,
        baseURL: String? = nil,
        model: String,
        thinking: String = "",
        transport: (any BrainHTTPTransport)? = nil
    ) throws {
        guard !apiKey.isEmpty else { throw BrainProviderError.missingKey }
        let chosen = (baseURL?.isEmpty == false ? baseURL! : "https://api.anthropic.com/v1")
        let url = try BrainURLPolicy.validate(baseURL: chosen, hasKey: true)
        let wire = transport ?? URLSessionBrainTransport(allowedHost: url.host ?? "", allowInsecure: false)
        core = BrainHTTPCore(
            kind: .anthropic,
            baseURL: url,
            model: model,
            apiKey: apiKey,
            thinking: thinking,
            transport: wire
        )
    }

    public func stream(_ turn: BrainTurn) -> AsyncThrowingStream<String, Error> {
        core.stream(turn)
    }

    public func stop() async {
        core.stop()
    }

    public func models() async throws -> [BrainModel] {
        try await core.models()
    }

    public func warm() async {
        await core.warm()
    }
}

/// Any OpenAI-compatible server: a router at any `https://` base URL with a
/// key, or a local server on loopback with no key.
public final class OpenAICompatibleBrain: BrainProvider, BrainModelListing, @unchecked Sendable {
    private let core: BrainHTTPCore

    public init(
        baseURL: String,
        apiKey: String? = nil,
        model: String,
        thinking: String = "",
        kind: BrainHTTPKind = .compatible,
        transport: (any BrainHTTPTransport)? = nil
    ) throws {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKey = !(key ?? "").isEmpty
        guard !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BrainProviderError.invalidURL
        }
        let url = try BrainURLPolicy.validate(baseURL: baseURL, hasKey: hasKey)
        let host = url.host ?? ""
        if kind == .local {
            guard BrainURLPolicy.isLoopback(host) else {
                throw BrainProviderError.insecureURL("a local server must be on loopback")
            }
        } else if !BrainURLPolicy.isLoopback(host) && !hasKey {
            throw BrainProviderError.missingKey
        }
        let wire = transport ?? URLSessionBrainTransport(
            allowedHost: host,
            allowInsecure: url.scheme?.lowercased() == "http"
        )
        core = BrainHTTPCore(
            kind: kind == .local || !hasKey ? .local : .compatible,
            baseURL: url,
            model: model,
            apiKey: hasKey ? key : nil,
            thinking: thinking,
            transport: wire
        )
    }

    public func stream(_ turn: BrainTurn) -> AsyncThrowingStream<String, Error> {
        core.stream(turn)
    }

    public func stop() async {
        core.stop()
    }

    public func models() async throws -> [BrainModel] {
        try await core.models()
    }

    public func warm() async {
        await core.warm()
    }
}

/// Builds the provider for `ask.brain` and lists its models for Settings.
public enum BrainProviderFactory {
    public static func kind(for route: String) -> BrainHTTPKind? {
        switch normalize(route) {
        case "openai":
            return .openAI
        case "anthropic":
            return .anthropic
        case "compatible", "openai-compatible", "router", "openrouter":
            return .compatible
        case "local", "local-server":
            return .local
        default:
            return nil
        }
    }

    /// Keychain account for a route's key, or nil for routes without one.
    public static func keychainAccount(for route: String) -> String? {
        switch normalize(route) {
        case "openai": return "openai"
        case "anthropic": return "anthropic"
        case "compatible", "openai-compatible", "router", "openrouter": return "compatible"
        default: return nil
        }
    }

    public static func make(
        route: String,
        baseURL: String = "",
        model: String,
        thinking: String = "",
        apiKey: String? = nil
    ) throws -> any BrainProvider {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch normalize(route) {
        case "openai", "openai-key":
            return try OpenAIBrain(
                apiKey: key,
                baseURL: baseURL.isEmpty ? nil : baseURL,
                model: model,
                thinking: thinking
            )
        case "anthropic":
            return try AnthropicBrain(
                apiKey: key,
                baseURL: baseURL.isEmpty ? nil : baseURL,
                model: model,
                thinking: thinking
            )
        case "compatible", "openai-compatible", "router", "openrouter":
            return try OpenAICompatibleBrain(
                baseURL: baseURL,
                apiKey: key.isEmpty ? nil : key,
                model: model,
                thinking: thinking,
                kind: .compatible
            )
        case "local", "local-server":
            return try OpenAICompatibleBrain(
                baseURL: baseURL,
                apiKey: nil,
                model: model,
                thinking: thinking,
                kind: .local
            )
        default:
            throw BrainProviderError.invalidURL
        }
    }

    public static func listModels(
        route: String,
        baseURL: String = "",
        apiKey: String? = nil
    ) async throws -> [BrainModel] {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let listing: any BrainModelListing
        switch normalize(route) {
        case "openai", "openai-key":
            listing = try OpenAIBrain(apiKey: key, baseURL: baseURL.isEmpty ? nil : baseURL, model: "")
        case "anthropic":
            listing = try AnthropicBrain(apiKey: key, baseURL: baseURL.isEmpty ? nil : baseURL, model: "")
        case "compatible", "openai-compatible", "router", "openrouter":
            listing = try OpenAICompatibleBrain(
                baseURL: baseURL,
                apiKey: key.isEmpty ? nil : key,
                model: "",
                kind: .compatible
            )
        case "local", "local-server":
            listing = try OpenAICompatibleBrain(baseURL: baseURL, apiKey: nil, model: "", kind: .local)
        default:
            throw BrainProviderError.invalidURL
        }
        return try await listing.models()
    }

    private static func normalize(_ route: String) -> String {
        route.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
