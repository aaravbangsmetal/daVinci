import Foundation

/// Gemini Live over WebSocket, written from the Gemini Live API WebSocket
/// reference. Audio is mono PCM16 at 16 kHz and frames are JPEG images. One
/// function declaration, `steps`, returns step lines for the shared parser.
public final class GeminiLiveProvider: LiveRealtimeProvider, @unchecked Sendable {
    public let kind: LiveProviderKind = .gemini
    public let events = LiveProviderEvents()
    public var audioSampleRate: Int { kind.audioSampleRate }

    private let core: GeminiCore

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
        let url = endpoint ?? Self.defaultEndpoint()
        let relay = events
        core = GeminiCore(
            apiKey: key,
            model: trimmedModel,
            endpoint: url,
            transport: transport,
            events: relay
        )
    }

    static func defaultEndpoint() -> URL {
        URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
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

    public func endAudio() async {
        await core.endAudio()
    }

    public func stop() async {
        await core.bargeIn()
    }

    public func close() async {
        await core.close()
    }
}

actor GeminiCore {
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
    private var seenCalls: Set<String> = []
    private var turnText = ""
    private var ignoringTurn = false
    private var sawOutputTranscription = false

    private static let pendingAudioLimit = 64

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
                events.dropped("the live connection closed")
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
            headers: ["x-goog-api-key": apiKey]
        )
        try await ws.connect()
        socket = ws
        ready = false
        try await send(setupMessage())
    }

    private func setupMessage() -> JSONValue {
        let resource = model.hasPrefix("models/") ? model : "models/\(model)"
        return .object([
            "setup": .object([
                "model": .string(resource),
                "generationConfig": .object([
                    "responseModalities": .array([.string("AUDIO")]),
                ]),
                "systemInstruction": .object([
                    "parts": .array([.object(["text": .string(LivePrompt.instructions)])]),
                ]),
                "tools": .array([
                    .object([
                        "functionDeclarations": .array([LivePrompt.geminiStepsDeclaration]),
                    ]),
                ]),
                "inputAudioTranscription": .object([:]),
                "outputAudioTranscription": .object([:]),
            ]),
        ])
    }

    private func send(_ message: JSONValue) async throws {
        guard let socket else { throw LiveProviderError.dropped }
        try await socket.send(message.jsonLine())
    }

    private func sendQuietly(_ message: JSONValue) async {
        guard let socket, ready else { return }
        try? await socket.send(message.jsonLine())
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
        await sendAudio(pcm)
    }

    private func sendAudio(_ pcm: Data) async {
        await sendQuietly(.object([
            "realtimeInput": .object([
                "audio": .object([
                    "mimeType": .string("audio/pcm;rate=16000"),
                    "data": .string(pcm.base64EncodedString()),
                ]),
            ]),
        ]))
    }

    func appendFrame(_ frame: Frame) async {
        guard !frame.data.isEmpty, !closed else { return }
        guard ready else {
            pendingFrame = frame
            return
        }
        await sendFrame(frame)
    }

    private func sendFrame(_ frame: Frame) async {
        await sendQuietly(.object([
            "realtimeInput": .object([
                "video": .object([
                    "mimeType": .string("image/jpeg"),
                    "data": .string(frame.data.base64EncodedString()),
                ]),
            ]),
        ]))
    }

    func endAudio() async {
        guard ready else { return }
        await sendQuietly(.object([
            "realtimeInput": .object(["audioStreamEnd": .bool(true)]),
        ]))
    }

    private func flushPending() async {
        let audio = pendingAudio
        pendingAudio.removeAll()
        for chunk in audio {
            await sendAudio(chunk)
        }
        if let frame = pendingFrame {
            pendingFrame = nil
            await sendFrame(frame)
        }
    }

    // MARK: Barge-in and close

    func bargeIn() async {
        ignoringTurn = true
        pendingAudio.removeAll()
        turnText = ""
        sawOutputTranscription = false
    }

    func close() async {
        closed = true
        ready = false
        let ws = socket
        socket = nil
        if let ws { await ws.close() }
        finish(throwing: nil)
    }

    // MARK: Server messages

    private func handle(_ text: String) async throws {
        guard let value = JSONValue.parseLine(text) else {
            throw LiveProviderError.protocolError("the live message was not JSON")
        }
        if let error = value["error"] {
            let message = error["message"]?.stringValue ?? "the live provider reported an error"
            throw LiveProviderError.modelError(message)
        }
        if value["setupComplete"] != nil {
            ready = true
            await flushPending()
            return
        }
        if let serverContent = value["serverContent"] {
            await handleServerContent(serverContent)
            return
        }
        if let toolCall = value["toolCall"] {
            await handleToolCall(toolCall)
            return
        }
        if let cancellation = value["toolCallCancellation"] {
            let ids = cancellation["ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
            for id in ids { seenCalls.insert(id) }
            events.interrupted()
            return
        }
        if value["goAway"] != nil {
            // The server is about to close; the dropped-socket path reconnects.
            return
        }
    }

    private func handleServerContent(_ content: JSONValue) async {
        if content["interrupted"]?.boolValue == true {
            turnText = ""
            sawOutputTranscription = false
            events.interrupted()
        }
        if let transcription = content["outputTranscription"]?["text"]?.stringValue, !transcription.isEmpty {
            sawOutputTranscription = true
            turnText += transcription
        } else if !sawOutputTranscription, let parts = content["modelTurn"]?["parts"]?.arrayValue {
            for part in parts {
                if let text = part["text"]?.stringValue, !text.isEmpty {
                    turnText += text
                }
            }
        }
        if content["turnComplete"]?.boolValue == true {
            ignoringTurn = false
            let caption = turnText.trimmingCharacters(in: .whitespacesAndNewlines)
            turnText = ""
            sawOutputTranscription = false
            if !caption.isEmpty {
                events.transcript(caption)
            }
        }
    }

    private func handleToolCall(_ toolCall: JSONValue) async {
        guard let calls = toolCall["functionCalls"]?.arrayValue else { return }
        var responses: [JSONValue] = []
        for call in calls {
            let callId = call["id"]?.stringValue ?? ""
            guard !callId.isEmpty, seenCalls.insert(callId).inserted else { continue }
            let name = call["name"]?.stringValue ?? ""
            let args = call["args"] ?? .object([:])
            let lines = args["lines"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if name == LivePrompt.stepsToolName, !ignoringTurn, !lines.isEmpty {
                for line in lines {
                    continuation?.yield(line)
                }
                responses.append(.object([
                    "id": .string(callId),
                    "name": .string(name),
                    "response": .object(["result": .string("received \(lines.count)")]),
                ]))
            } else {
                responses.append(.object([
                    "id": .string(callId),
                    "name": .string(name),
                    "response": .object(["result": .string(ignoringTurn ? "cancelled" : "ignored")]),
                ]))
            }
        }
        guard !responses.isEmpty else { return }
        await sendQuietly(.object([
            "toolResponse": .object(["functionResponses": .array(responses)]),
        ]))
    }
}
