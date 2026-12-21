@testable import DaVinciKit
import Foundation

@MainActor
enum BrainProviderChecks {
    static func run(_ check: (String, Bool) -> Void) {
        urlPolicyChecks(check)
        recordedStreamChecks(check)
        failureChecks(check)
        modelsChecks(check)
        keychainChecks(check)
        factoryChecks(check)
    }

    // MARK: Helpers

    private final class ResultBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T?

        func set(_ newValue: T) {
            lock.lock()
            value = newValue
            lock.unlock()
        }

        func get() -> T? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private static func awaitResult<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) -> Result<T, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<Result<T, Error>>()
        Task.detached {
            do {
                box.set(.success(try await work()))
            } catch {
                box.set(.failure(error))
            }
            semaphore.signal()
        }
        semaphore.wait()
        guard let value = box.get() else { fatalError("test work did not finish") }
        return value
    }

    private static func errorDescription(_ error: Error) -> String {
        if let providerError = error as? BrainProviderError {
            return String(describing: providerError)
        }
        return String(describing: error)
    }

    private struct StreamResponse: Sendable {
        let status: Int
        let lines: [String]
        let hang: Bool
        let failAfterLines: Bool

        init(status: Int = 200, lines: [String], hang: Bool = false, failAfterLines: Bool = false) {
            self.status = status
            self.lines = lines
            self.hang = hang
            self.failAfterLines = failAfterLines
        }
    }

    private struct CapturedRequest: Sendable {
        let url: String
        let method: String
        let headers: [String: String]
        let body: JSONValue?
    }

    private final class RecordedTransport: BrainHTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var streamResponses: [StreamResponse]
        private var requestResponses: [BrainHTTPReply]
        private var streams: [CapturedRequest] = []
        private var requests: [CapturedRequest] = []

        init(streams: [StreamResponse] = [], requests: [BrainHTTPReply] = []) {
            self.streamResponses = streams
            self.requestResponses = requests
        }

        var capturedStreams: [CapturedRequest] {
            lock.lock()
            defer { lock.unlock() }
            return streams
        }

        var capturedRequests: [CapturedRequest] {
            lock.lock()
            defer { lock.unlock() }
            return requests
        }

        private func capture(_ request: URLRequest) -> CapturedRequest {
            var headers: [String: String] = [:]
            for (key, value) in request.allHTTPHeaderFields ?? [:] {
                headers[key.lowercased()] = value
            }
            let body = request.httpBody.flatMap { data in
                try? JSONDecoder().decode(JSONValue.self, from: data)
            }
            return CapturedRequest(
                url: request.url?.absoluteString ?? "",
                method: request.httpMethod ?? "GET",
                headers: headers,
                body: body
            )
        }

        func stream(_ request: URLRequest) async throws -> BrainHTTPStreamReply {
            let response = lock.withLock { () -> StreamResponse in
                streams.append(capture(request))
                return streamResponses.isEmpty
                    ? StreamResponse(status: 500, lines: [])
                    : streamResponses.removeFirst()
            }
            let lines = AsyncThrowingStream<String, Error> { continuation in
                for line in response.lines {
                    continuation.yield(line)
                }
                if response.failAfterLines {
                    continuation.finish(throwing: URLError(.networkConnectionLost))
                } else if !response.hang {
                    continuation.finish()
                }
            }
            return BrainHTTPStreamReply(statusCode: response.status, lines: lines)
        }

        func request(_ request: URLRequest) async throws -> BrainHTTPReply {
            lock.withLock {
                requests.append(capture(request))
                return requestResponses.isEmpty
                    ? BrainHTTPReply(statusCode: 500, body: Data())
                    : requestResponses.removeFirst()
            }
        }
    }

    nonisolated private static func sampleTurn() -> BrainTurn {
        let frame = Frame(
            sequence: 1,
            timestamp: Date(),
            data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01]),
            pixelSize: CGSize(width: 10, height: 10)
        )
        return BrainTurn(
            request: "split right",
            state: .object([
                "catalog": .string("Catalog text"),
                "focused_pane": .string("absent"),
            ]),
            notes: ["first turn"],
            frame: frame
        )
    }

    // MARK: URL policy

    private static func urlPolicyChecks(_ check: (String, Bool) -> Void) {
        check(
            "brain http: https is allowed anywhere with a key",
            (try? BrainURLPolicy.validate(baseURL: "https://openrouter.ai/api/v1", hasKey: true))?.host == "openrouter.ai"
        )
        check(
            "brain http: loopback http is allowed with no key",
            (try? BrainURLPolicy.validate(baseURL: "http://127.0.0.1:11434/v1", hasKey: false))?.host == "127.0.0.1"
                && (try? BrainURLPolicy.validate(baseURL: "http://localhost:8080", hasKey: false))?.host == "localhost"
        )
        check(
            "brain http: loopback http with a key is refused",
            (try? BrainURLPolicy.validate(baseURL: "http://127.0.0.1:11434/v1", hasKey: true)) == nil
        )
        check(
            "brain http: plain http off loopback is refused",
            (try? BrainURLPolicy.validate(baseURL: "http://example.com/v1", hasKey: false)) == nil
        )
        check(
            "brain http: credentials in the URL are refused",
            (try? BrainURLPolicy.validate(baseURL: "https://user:pass@example.com/v1", hasKey: true)) == nil
        )
        check(
            "brain http: compatible routes append chat completions to any base path",
            BrainURLPolicy.endpoint(
                base: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/")!,
                kind: .compatible,
                chat: true
            ).absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        )
        check(
            "brain http: local routes default to v1 chat completions",
            BrainURLPolicy.endpoint(
                base: URL(string: "http://127.0.0.1:11434")!,
                kind: .local,
                chat: true
            ).absoluteString == "http://127.0.0.1:11434/v1/chat/completions"
        )

        let guardPolicy = BrainRedirectGuard(allowedHost: "api.example.com", allowInsecure: false)
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://api.example.com/v1")!)
        let sameHost = URLRequest(url: URL(string: "https://api.example.com/other")!)
        let otherHost = URLRequest(url: URL(string: "https://evil.example.net/v1")!)
        let downgraded = URLRequest(url: URL(string: "http://api.example.com/v1")!)
        var allowed: [URLRequest?] = []
        let response = HTTPURLResponse(
            url: URL(string: "https://api.example.com/v1")!,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        guardPolicy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: sameHost) {
            allowed.append($0)
        }
        guardPolicy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: otherHost) {
            allowed.append($0)
        }
        guardPolicy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: downgraded) {
            allowed.append($0)
        }
        check(
            "brain http: redirects to another host or plain http are refused",
            allowed.count == 3 && allowed[0]?.url == sameHost.url && allowed[1] == nil && allowed[2] == nil
                && guardPolicy.consumeRefusal()
        )
        check("brain http: one refusal is consumed once", !guardPolicy.consumeRefusal())
    }

    // MARK: Recorded SSE streams

    nonisolated private static func openAIFixture() -> [String] {
        [
            "event: response.output_text.delta",
            "data: {\"type\":\"response.output_text.delta\",\"delta\":\"do \"}",
            "",
            "event: response.output_text.delta",
            "data: {\"type\":\"response.output_text.delta\",\"delta\":\"split-right\\n\"}",
            "",
            "event: response.completed",
            "data: {\"type\":\"response.completed\"}",
            "",
        ]
    }

    private static let anthropicLines = [
        "event: message_start",
        "data: {\"type\":\"message_start\"}",
        "",
        "event: content_block_delta",
        "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"do \"}}",
        "",
        "event: content_block_delta",
        "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"split-right\\n\"}}",
        "",
        "event: message_stop",
        "data: {\"type\":\"message_stop\"}",
        "",
    ]

    private static let compatibleLines = [
        "data: {\"choices\":[{\"delta\":{\"content\":\"do \"}}]}",
        "",
        "data: {\"choices\":[{\"delta\":{\"content\":\"split-right\\n\"}}]}",
        "",
        "data: [DONE]",
        "",
    ]

    private static func recordedStreamChecks(_ check: (String, Bool) -> Void) {
        // OpenAI Responses API
        let openAITransport = RecordedTransport(streams: [.init(lines: openAIFixture())])
        let openAI = awaitResult {
            let provider = try OpenAIBrain(apiKey: "sk-test", model: "model-openai", transport: openAITransport)
            var text = ""
            for try await chunk in provider.stream(sampleTurn()) { text += chunk }
            return text
        }
        check("brain http: OpenAI Responses SSE streams text", openAITransportResult(openAITransport))
        check("brain http: OpenAI Responses deltas join", (try? openAI.get()) == "do split-right\n")
        if let captured = openAITransport.capturedStreams.first {
            check(
                "brain http: OpenAI sends Responses request with bearer key and image",
                captured.url == "https://api.openai.com/v1/responses"
                    && captured.headers["authorization"] == "Bearer sk-test"
                    && captured.body?["instructions"]?.stringValue?.hasPrefix(BrainPrompt.fixedInstructions) == true
                    && captured.body?["instructions"]?.stringValue?.contains("Catalog text") == true
                    && captured.body?["input"]?.arrayValue?.first?["content"]?.arrayValue?.first?["type"]?.stringValue == "input_image"
                    && captured.body?["input"]?.arrayValue?.first?["content"]?.arrayValue?.first?["image_url"]?.stringValue?.hasPrefix("data:image/png;base64,") == true
            )
        } else {
            check("brain http: OpenAI sends Responses request with bearer key and image", false)
        }

        // Anthropic Messages API
        let anthropicTransport = RecordedTransport(streams: [.init(lines: anthropicLines)])
        let anthropic = awaitResult {
            let provider = try AnthropicBrain(apiKey: "sk-ant", model: "model-anthropic", transport: anthropicTransport)
            var text = ""
            for try await chunk in provider.stream(sampleTurn()) { text += chunk }
            return text
        }
        check("brain http: Anthropic Messages SSE streams text", (try? anthropic.get()) == "do split-right\n")
        if let captured = anthropicTransport.capturedStreams.first {
            let system = captured.body?["system"]?.arrayValue
            let content = captured.body?["messages"]?.arrayValue?.first?["content"]?.arrayValue
            check(
                "brain http: Anthropic marks the fixed prefix with cache_control and sends an image",
                captured.url == "https://api.anthropic.com/v1/messages"
                    && captured.headers["x-api-key"] == "sk-ant"
                    && captured.headers["anthropic-version"] == "2023-06-01"
                    && system?.first?["text"]?.stringValue == BrainPrompt.fixedInstructions
                    && system?.first?["cache_control"]?["type"]?.stringValue == "ephemeral"
                    && system?[safe: 1]?["text"]?.stringValue == "Catalog text"
                    && content?.last?["type"]?.stringValue == "image"
                    && content?.last?["source"]?["media_type"]?.stringValue == "image/png"
            )
        } else {
            check("brain http: Anthropic marks the fixed prefix with cache_control and sends an image", false)
        }

        // OpenAI-compatible
        let compatibleTransport = RecordedTransport(streams: [.init(lines: compatibleLines)])
        let compatible = awaitResult {
            let provider = try OpenAICompatibleBrain(
                baseURL: "https://router.example/v1",
                apiKey: "sk-router",
                model: "model-router",
                transport: compatibleTransport
            )
            var text = ""
            for try await chunk in provider.stream(sampleTurn()) { text += chunk }
            return text
        }
        check("brain http: compatible chat completions SSE streams text", (try? compatible.get()) == "do split-right\n")
        if let captured = compatibleTransport.capturedStreams.first {
            let messages = captured.body?["messages"]?.arrayValue
            let user = messages?.last?["content"]?.arrayValue
            check(
                "brain http: compatible sends system prefix, key and image_url",
                captured.url == "https://router.example/v1/chat/completions"
                    && captured.headers["authorization"] == "Bearer sk-router"
                    && messages?.first?["role"]?.stringValue == "system"
                    && messages?.first?["content"]?.stringValue == BrainPrompt.fixedInstructions
                    && user?.first?["type"]?.stringValue == "text"
                    && user?.last?["type"]?.stringValue == "image_url"
                    && user?.last?["image_url"]?["url"]?.stringValue?.hasPrefix("data:image/png;base64,") == true
            )
        } else {
            check("brain http: compatible sends system prefix, key and image_url", false)
        }

        // Local loopback, no key
        let localTransport = RecordedTransport(streams: [.init(lines: compatibleLines)])
        let local = awaitResult {
            let provider = try OpenAICompatibleBrain(
                baseURL: "http://127.0.0.1:11434",
                model: "local-model",
                kind: .local,
                transport: localTransport
            )
            var text = ""
            for try await chunk in provider.stream(BrainTurn(request: "split right")) { text += chunk }
            return text
        }
        check("brain http: local loopback chats without a key", (try? local.get()) == "do split-right\n")
        if let captured = localTransport.capturedStreams.first {
            check(
                "brain http: local sends no Authorization header",
                captured.url == "http://127.0.0.1:11434/v1/chat/completions"
                    && captured.headers["authorization"] == nil
                    && captured.body?["messages"]?.arrayValue?.last?["content"]?.stringValue?.contains("Request: split right") == true
            )
        } else {
            check("brain http: local sends no Authorization header", false)
        }
    }

    private static func openAITransportResult(_ transport: RecordedTransport) -> Bool {
        !transport.capturedStreams.isEmpty
    }

    // MARK: Failure paths

    private static func failureChecks(_ check: (String, Bool) -> Void) {
        // Cut connection: stream ends without its terminal marker.
        for (name, kind) in [("OpenAI", BrainHTTPKind.openAI), ("Anthropic", .anthropic), ("compatible", .compatible)] {
            let cutLines: [String]
            switch kind {
            case .openAI:
                cutLines = ["event: response.output_text.delta", "data: {\"type\":\"response.output_text.delta\",\"delta\":\"do \"}", ""]
            case .anthropic:
                cutLines = ["event: content_block_delta", "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"do \"}}", ""]
            default:
                cutLines = ["data: {\"choices\":[{\"delta\":{\"content\":\"do \"}}]}", ""]
            }
            let transport = RecordedTransport(streams: [.init(lines: cutLines)])
            let result = awaitResult { () -> String in
                let provider: any BrainProvider
                switch kind {
                case .openAI:
                    provider = try OpenAIBrain(apiKey: "k", model: "m", transport: transport)
                case .anthropic:
                    provider = try AnthropicBrain(apiKey: "k", model: "m", transport: transport)
                default:
                    provider = try OpenAICompatibleBrain(baseURL: "https://router.example/v1", apiKey: "k", model: "m", transport: transport)
                }
                var text = ""
                for try await chunk in provider.stream(sampleTurn()) { text += chunk }
                return text
            }
            if case .failure(let error) = result {
                check("brain http: \(name) cut connection fails with incompleteStream", errorDescription(error).contains("incompleteStream"))
            } else {
                check("brain http: \(name) cut connection fails with incompleteStream", false)
            }
        }

        // Transport error mid-stream propagates as a failure.
        let brokenTransport = RecordedTransport(streams: [.init(lines: ["data: {\"choices\":[{\"delta\":{\"content\":\"do \"}}]}", ""], failAfterLines: true)])
        let broken = awaitResult { () -> String in
            let provider = try OpenAICompatibleBrain(baseURL: "http://localhost:8080", model: "m", kind: .local, transport: brokenTransport)
            var text = ""
            for try await chunk in provider.stream(BrainTurn(request: "split right")) { text += chunk }
            return text
        }
        if case .failure = broken {
            check("brain http: a broken connection fails the stream", true)
        } else {
            check("brain http: a broken connection fails the stream", false)
        }

        // 401 on a stream and on the models endpoint.
        let unauthorizedTransport = RecordedTransport(
            streams: [.init(status: 401, lines: ["{\"error\":{\"message\":\"invalid api key\"}}"])],
            requests: [BrainHTTPReply(statusCode: 401, body: Data("{\"error\":{\"message\":\"invalid api key\"}}".utf8))]
        )
        let unauthorizedStream = awaitResult { () -> String in
            let provider = try OpenAIBrain(apiKey: "wrong", model: "m", transport: unauthorizedTransport)
            var text = ""
            for try await chunk in provider.stream(sampleTurn()) { text += chunk }
            return text
        }
        if case .failure(let error) = unauthorizedStream {
            check("brain http: a 401 on a stream throws unauthorized", errorDescription(error).contains("unauthorized"))
        } else {
            check("brain http: a 401 on a stream throws unauthorized", false)
        }
        let unauthorizedList = awaitResult { () -> [BrainModel] in
            let provider = try OpenAIBrain(apiKey: "wrong", model: "m", transport: unauthorizedTransport)
            return try await provider.models()
        }
        if case .failure(let error) = unauthorizedList {
            check("brain http: a 401 on the models endpoint throws unauthorized", errorDescription(error).contains("unauthorized"))
        } else {
            check("brain http: a 401 on the models endpoint throws unauthorized", false)
        }

        // A provider error inside the stream fails the turn.
        let modelErrorTransport = RecordedTransport(streams: [.init(lines: [
            "event: error",
            "data: {\"type\":\"error\",\"error\":{\"message\":\"overloaded\"}}",
            "",
        ])])
        let modelError = awaitResult { () -> String in
            let provider = try AnthropicBrain(apiKey: "k", model: "m", transport: modelErrorTransport)
            var text = ""
            for try await chunk in provider.stream(sampleTurn()) { text += chunk }
            return text
        }
        if case .failure(let error) = modelError {
            check("brain http: a provider error event fails with its message", errorDescription(error).contains("overloaded"))
        } else {
            check("brain http: a provider error event fails with its message", false)
        }

        // Missing model name is refused rather than filled with a default.
        let missingModel = awaitResult { () -> String in
            let provider = try OpenAIBrain(apiKey: "k", model: "", transport: RecordedTransport(streams: [.init(lines: openAIFixture())]))
            var text = ""
            for try await chunk in provider.stream(sampleTurn()) { text += chunk }
            return text
        }
        if case .failure(let error) = missingModel {
            check("brain http: a missing model is refused", errorDescription(error).contains("missingModel"))
        } else {
            check("brain http: a missing model is refused", false)
        }

        // Stop cancels an open stream.
        let hangTransport = RecordedTransport(streams: [.init(
            lines: ["data: {\"choices\":[{\"delta\":{\"content\":\"do \"}}]}", ""],
            hang: true
        )])
        let stopResult = awaitResult { () -> String in
            let provider = try OpenAICompatibleBrain(
                baseURL: "http://localhost:8080",
                model: "m",
                kind: .local,
                transport: hangTransport
            )
            let stream = provider.stream(BrainTurn(request: "split right"))
            let task = Task { () -> String in
                do {
                    var text = ""
                    for try await chunk in stream { text += chunk }
                    return text
                } catch {
                    return "error:" + String(describing: error)
                }
            }
            try? await Task.sleep(for: .milliseconds(120))
            await provider.stop()
            return await task.value
        }
        if case .success(let text) = stopResult {
            check("brain http: stop ends the open stream", text == "do " || text.contains("cancelled") || text.contains("stopped"))
        } else {
            check("brain http: stop ends the open stream", false)
        }
    }

    // MARK: Models and keychain

    private static func modelsChecks(_ check: (String, Bool) -> Void) {
        let body = Data("{\"data\":[{\"id\":\"model-a\"},{\"id\":\"model-b\",\"display_name\":\"Model B\"},{\"id\":\"model-a\"}]}".utf8)
        let transport = RecordedTransport(requests: [BrainHTTPReply(statusCode: 200, body: body)])
        let result = awaitResult { () -> [BrainModel] in
            let provider = try AnthropicBrain(apiKey: "k", model: "", transport: transport)
            return try await provider.models()
        }
        check(
            "brain http: models are listed from the provider endpoint and deduplicated",
            (try? result.get()) == [
                BrainModel(id: "model-a", displayName: "model-a"),
                BrainModel(id: "model-b", displayName: "Model B"),
            ]
        )
        if let captured = transport.capturedRequests.first {
            check(
                "brain http: models use the provider's models endpoint with its headers",
                captured.url == "https://api.anthropic.com/v1/models"
                    && captured.method == "GET"
                    && captured.headers["x-api-key"] == "k"
            )
        } else {
            check("brain http: models use the provider's models endpoint with its headers", false)
        }

        let loopback = RecordedTransport(requests: [BrainHTTPReply(statusCode: 200, body: body)])
        let localResult = awaitResult { () -> [BrainModel] in
            let provider = try OpenAICompatibleBrain(baseURL: "http://localhost:1234", model: "", kind: .local, transport: loopback)
            return try await provider.models()
        }
        check("brain http: local models come from /v1/models", (try? localResult.get())?.count == 2)
        check(
            "brain http: local models request stays on loopback without a key",
            loopback.capturedRequests.first?.url == "http://localhost:1234/v1/models"
                && loopback.capturedRequests.first?.headers["authorization"] == nil
        )
    }

    private static func keychainChecks(_ check: (String, Bool) -> Void) {
        let service = "daVinci Ask Test \(UUID().uuidString)"
        let missingKey: Bool
        do {
            missingKey = try AskKeychain.read(provider: "openai", service: service) == nil
        } catch {
            missingKey = false
        }
        check("brain keychain: a missing key reads as nil", missingKey)
        check(
            "brain keychain: an empty provider is refused",
            (try? AskKeychain.read(provider: "", service: service)) == nil
        )
        do {
            try AskKeychain.save("sk-secret-value", provider: "openai", service: service)
            let value = try AskKeychain.read(provider: "openai", service: service)
            try AskKeychain.delete(provider: "openai", service: service)
            let afterDelete = try AskKeychain.read(provider: "openai", service: service)
            check("brain keychain: a key round-trips and deletes", value == "sk-secret-value" && afterDelete == nil)
        } catch {
            check("brain keychain: a key round-trips and deletes (unavailable: \(error))", false)
        }
    }

    private static func factoryChecks(_ check: (String, Bool) -> Void) {
        let madeOpenAI = try? BrainProviderFactory.make(route: "openai", model: "m", apiKey: "k")
        let madeAnthropic = try? BrainProviderFactory.make(route: "anthropic", model: "m", apiKey: "k")
        let madeCompatible = try? BrainProviderFactory.make(
            route: "compatible",
            baseURL: "https://router.example/v1",
            model: "m",
            apiKey: "k"
        )
        let madeLocal = try? BrainProviderFactory.make(
            route: "local",
            baseURL: "http://127.0.0.1:11434",
            model: "m"
        )
        check(
            "brain factory: routes map to their providers",
            madeOpenAI is OpenAIBrain
                && madeAnthropic is AnthropicBrain
                && madeCompatible is OpenAICompatibleBrain
                && madeLocal is OpenAICompatibleBrain
        )
        check(
            "brain factory: an unknown route is refused",
            (try? BrainProviderFactory.make(route: "mystery", model: "m", apiKey: "k")) == nil
        )
        check(
            "brain factory: keychain accounts are named per provider",
            BrainProviderFactory.keychainAccount(for: "openai") == "openai"
                && BrainProviderFactory.keychainAccount(for: "anthropic") == "anthropic"
                && BrainProviderFactory.keychainAccount(for: "local") == nil
        )
        check(
            "brain factory: a key is required for hosted OpenAI",
            (try? BrainProviderFactory.make(route: "openai", model: "m", apiKey: "")) == nil
        )
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
