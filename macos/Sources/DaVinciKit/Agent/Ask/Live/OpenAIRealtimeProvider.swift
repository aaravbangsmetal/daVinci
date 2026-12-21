import Foundation

/// OpenAI Realtime over WebSocket, written from OpenAI's Realtime WebSocket
/// and client/server event documentation. Audio is mono PCM16 at 24 kHz; one
/// function tool, `steps`, returns step lines for the shared parser.
public final class OpenAIRealtimeProvider: LiveRealtimeProvider, @unchecked Sendable {
    public let kind: LiveProviderKind = .openAI
    public let events = LiveProviderEvents()
    public var audioSampleRate: Int { kind.audioSampleRate }

    private let core: OpenAICore

    public init(
        apiKey: String,
        model: String,
        endpoint: URL? = nil,
        transport: any LiveWebSocketTransport = URLSessionLiveTransport()
    ) throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LiveProviderError.missingKey }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { throw LiveProviderError.missingModel }
        let url: URL
        if let endpoint {
            url = endpoint
        } else {
            url = try Self.realtimeURL(model: trimmedModel)
        }
        let relay = events
        core = OpenAICore(
            apiKey: key,
            model: trimmedModel,
            endpoint: url,
            transport: transport,
            events: relay
        )
    }

    static func realtimeURL(model: String) throws -> URL {
        var components = URLComponents(string: "wss://api.openai.com/v1/realtime")
        components?.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let url = components?.url else { throw LiveProviderError.invalidURL }
        return url
    }

    public func stream(_ turn: BrainTurn) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { await self.core.run(continuation: continuation) }
            continuation.onTermination = { @Sendable termination in
                if case .cancelled = termination {
                    task.cancel()
                }
            }
        }
    }

    public func appendAudio(_ pcm: Data) async {
        await core.appendAudio(pcm)
    }

    public func appendFrame(_ frame: Frame) async {
        await core.appendFrame(frame)
    }

    public func endAudio() async {}

    public func stop() async {
        await core.bargeIn()
    }

    public func close() async {
        await core.close()
    }
}

actor OpenAICore {
    private let apiKey: String
    private let model: String
    private let endpoint: URL
    private let transport: any LiveWebSocketTransport
    private let events: LiveProviderEvents

    private var socket: (any LiveWebSocket)?
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var continuationFinished = false
    private var ready = false
    private var closed = false
    private var pendingAudio: [Data] = []
    private var pendingFrame: Frame?
    private var activeResponseId: String?
    private var cancelledResponses: Set<String> = []
    private var seenCalls: Set<String> = []
    private var pendingToolResults: [String: String] = [:]
    private var transcript = ""

    /// Keep at most one second of queued audio (roughly 46 chunks of 20 ms at
    /// 24 kHz) while the session setup is acknowledged; older audio is stale.
    private static let pendingAudioLimit = 48

    init(
        apiKey: String,
        model: String,
        endpoint: URL,
        transport: any LiveWebSocketTransport,
        events: LiveProviderEvents
    ) {
        self.apiKey = apiKey
        self.model = model
        self.endpoint = endpoint
        self.transport = transport
        self.events = events
    }

    // MARK: Stream

    func run(continuation: AsyncThrowingStream<String, Error>.Continuation) async {
        self.continuation = continuation
        continuationFinished = false
        do {
            try await ensureConnected()
            while !Task.isCancelled {
                guard let socket else { throw LiveProviderError.dropped }
                guard let text = try await socket.receive() else { break }
                try Task.checkCancellation()
                try await handle(text)
            }
            finish(throwing: closed ? nil : LiveProviderError.dropped)
        } catch is CancellationError {
            finish(throwing: nil)
        } catch let error as LiveProviderError {
            finish(throwing: closed ? nil : error)
        } catch {
            finish(throwing: closed ? nil : LiveProviderError.dropped)
        }
        socket = nil
        ready = false
    }

    private func finish(throwing error: Error?) {
        guard !continuationFinished, let continuation else { return }
        continuationFinished = true
        if let error {
            if let providerError = error as? LiveProviderError, providerError == .dropped {
                events.dropped("the realtime connection closed")
            }
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
        self.continuation = nil
    }

    private func ensureConnected() async throws {
        guard socket == nil else { return }
        let ws = transport.open(
            url: endpoint,
            headers: ["Authorization": "Bearer \(apiKey)"]
        )
        try await ws.connect()
        socket = ws
        ready = false
        try await send(sessionUpdate())
    }

    private func sessionUpdate() -> JSONValue {
        .object([
            "type": .string("session.update"),
            "session": .object([
                "type": .string("realtime"),
                "model": .string(model),
                "instructions": .string(LivePrompt.instructions),
                "output_modalities": .array([.string("audio")]),
                "audio": .object([
                    "input": .object([
                        "format": .object([
                            "type": .string("audio/pcm"),
                            "rate": .number(24_000),
                        ]),
                        "turn_detection": .object(["type": .string("semantic_vad")]),
                    ]),
                    "output": .object([
                        "format": .object([
                            "type": .string("audio/pcm"),
                            "rate": .number(24_000),
                        ]),
                        "voice": .string("marin"),
                    ]),
                ]),
                "tools": .array([LivePrompt.openAIStepsTool]),
                "tool_choice": .string("auto"),
            ]),
        ])
    }

    private func send(_ event: JSONValue) async throws {
        guard let socket else { throw LiveProviderError.dropped }
        try await socket.send(event.jsonLine())
    }

    private func sendQuietly(_ event: JSONValue) async {
        guard let socket, ready else { return }
        try? await socket.send(event.jsonLine())
    }

    // MARK: Input

    func appendAudio(_ pcm: Data) async {
        guard !pcm.isEmpty, !closed else { return }
        guard ready else {
            pendingAudio.append(pcm)
            if pendingAudio.count > Self.pendingAudioLimit {
                pendingAudio.removeFirst(pendingAudio.count - Self.pendingAudioLimit)
            }
            return
        }
        await sendQuietly(.object([
            "type": .string("input_audio_buffer.append"),
            "audio": .string(pcm.base64EncodedString()),
        ]))
    }

    func appendFrame(_ frame: Frame) async {
        guard !frame.data.isEmpty, !closed else { return }
        guard ready else {
            pendingFrame = frame
            return
        }
        await sendImage(frame)
    }

    private func sendImage(_ frame: Frame) async {
        let dataURL = "data:image/jpeg;base64,\(frame.data.base64EncodedString())"
        await sendQuietly(.object([
            "type": .string("conversation.item.create"),
            "item": .object([
                "type": .string("message"),
                "role": .string("user"),
                "content": .array([
                    .object([
                        "type": .string("input_image"),
                        "image_url": .string(dataURL),
                    ]),
                ]),
            ]),
        ]))
    }

    private func flushPending() async {
        let audio = pendingAudio
        pendingAudio.removeAll()
        for chunk in audio {
            await sendQuietly(.object([
                "type": .string("input_audio_buffer.append"),
                "audio": .string(chunk.base64EncodedString()),
            ]))
        }
        if let frame = pendingFrame {
            pendingFrame = nil
            await sendImage(frame)
        }
    }

    // MARK: Barge-in and close

    func bargeIn() async {
        let responseId = activeResponseId
        if let responseId {
            cancelledResponses.insert(responseId)
        }
        activeResponseId = nil
        pendingToolResults.removeAll()
        pendingAudio.removeAll()
        transcript = ""
        if responseId != nil, ready {
            await sendQuietly(.object(["type": .string("response.cancel")]))
        }
        if ready {
            await sendQuietly(.object(["type": .string("input_audio_buffer.clear")]))
        }
    }

    func close() async {
        closed = true
        ready = false
        let ws = socket
        socket = nil
        if let ws { await ws.close() }
        finish(throwing: nil)
    }

    // MARK: Server events

    private func handle(_ text: String) async throws {
        guard let value = JSONValue.parseLine(text), let type = value["type"]?.stringValue else {
            throw LiveProviderError.protocolError("the realtime event was not JSON")
        }
        switch type {
        case "session.created", "session.updated":
            ready = true
            await flushPending()

        case "input_audio_buffer.speech_started":
            events.speechStarted()

        case "response.created":
            if let id = value["response"]?["id"]?.stringValue {
                activeResponseId = id
                cancelledResponses.remove(id)
            }

        case "response.output_audio_transcript.delta":
            if let delta = value["delta"]?.stringValue, !delta.isEmpty {
                transcript += delta
            }

        case "response.output_audio_transcript.done":
            let full = value["transcript"]?.stringValue ?? transcript
            transcript = ""
            if !full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                events.transcript(full)
            }

        case "response.output_item.done":
            if let item = value["item"] {
                let responseId = value["response_id"]?.stringValue ?? activeResponseId
                try await handleFunctionCall(item: item, responseId: responseId)
            }

        case "response.done":
            let response = value["response"]
            let responseId = response?["id"]?.stringValue
            if let responseId {
                if activeResponseId == responseId { activeResponseId = nil }
                cancelledResponses.remove(responseId)
            }
            if !transcript.isEmpty {
                let full = transcript
                transcript = ""
                if !full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    events.transcript(full)
                }
            }
            if let items = response?["output"]?.arrayValue {
                for item in items {
                    try await handleFunctionCall(item: item, responseId: responseId)
                }
            }
            if let status = response?["status"]?.stringValue, status == "failed" {
                let message = response?["status_details"]?["error"]?["message"]?.stringValue
                    ?? "the realtime response failed"
                throw LiveProviderError.modelError(message)
            }
            await flushToolResults()

        case "error":
            let message = value["error"]?["message"]?.stringValue
                ?? "the realtime provider reported an error"
            throw LiveProviderError.modelError(message)

        default:
            break
        }
    }

    private func handleFunctionCall(item: JSONValue, responseId: String?) async throws {
        guard item["type"]?.stringValue == "function_call" else { return }
        let callId = item["call_id"]?.stringValue ?? item["id"]?.stringValue ?? ""
        guard !callId.isEmpty else { return }
        guard seenCalls.insert(callId).inserted else { return }
        if let responseId, cancelledResponses.contains(responseId) { return }
        guard item["name"]?.stringValue == LivePrompt.stepsToolName else { return }
        let arguments = item["arguments"]?.stringValue ?? ""
        guard let parsed = JSONValue.parseLine(arguments),
              let rawLines = parsed["lines"]?.arrayValue
        else { return }
        let lines = rawLines.compactMap(\.stringValue)
        guard !lines.isEmpty else { return }
        for line in lines {
            continuation?.yield(line)
        }
        pendingToolResults[callId] = "received \(lines.count)"
    }

    private func flushToolResults() async {
        guard !pendingToolResults.isEmpty else { return }
        let results = pendingToolResults
        pendingToolResults.removeAll()
        for (callId, output) in results.sorted(by: { $0.key < $1.key }) {
            await sendQuietly(.object([
                "type": .string("conversation.item.create"),
                "item": .object([
                    "type": .string("function_call_output"),
                    "call_id": .string(callId),
                    "output": .string(output),
                ]),
            ]))
        }
        await sendQuietly(.object(["type": .string("response.create")]))
    }
}
