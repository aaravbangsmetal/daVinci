import CoreGraphics
@testable import DaVinciKit
import Foundation
import os

@MainActor
enum LiveModeChecks {
    static func run(_ check: (String, Bool) -> Void) {
        openAIRecordedSession(check)
        geminiRecordedSession(check)
        pipelineChecks(check)
        frameGateChecks(check)
        modelCatalogChecks(check)
        settingsChecks(check)
    }

    // MARK: - Recorded OpenAI Realtime session

    private static let openAISession = #"""
    {"type":"session.created","event_id":"e1","session":{"id":"sess_1","type":"realtime","model":"gpt-realtime-2.1"}}
    {"type":"session.updated","event_id":"e2","session":{"id":"sess_1","type":"realtime"}}
    {"type":"input_audio_buffer.speech_started","event_id":"e3","audio_start_ms":0,"item_id":"item_0"}
    {"type":"response.created","event_id":"e4","response":{"id":"resp_1"}}
    {"type":"response.output_audio_transcript.delta","event_id":"e5","delta":"Done, "}
    {"type":"response.output_audio_transcript.done","event_id":"e6","transcript":"Done, split."}
    {"type":"response.output_item.done","event_id":"e7","response_id":"resp_1","item":{"type":"function_call","id":"item_1","call_id":"call_1","name":"steps","arguments":"{\"lines\":[\"do split-right\",\"say \\\"split\\\"\"]}"}}
    {"type":"response.done","event_id":"e8","response":{"id":"resp_1","status":"completed","output":[{"type":"function_call","id":"item_1","call_id":"call_1","name":"steps","arguments":"{\"lines\":[\"do split-right\",\"say \\\"split\\\"\"]}"}]}}
    {"type":"response.created","event_id":"e9","response":{"id":"resp_2"}}
    """#

    private static let openAICancelledTail = #"""
    {"type":"response.output_item.done","event_id":"e10","response_id":"resp_2","item":{"type":"function_call","id":"item_2","call_id":"call_2","name":"steps","arguments":"{\"lines\":[\"do close-pane\"]}"}}
    {"type":"response.done","event_id":"e11","response":{"id":"resp_2","status":"cancelled","output":[]}}
    """#

    private static func openAIRecordedSession(_ check: (String, Bool) -> Void) {
        let transport = FakeTransport()
        guard let provider = try? OpenAIRealtimeProvider(
            apiKey: "test-key",
            model: "gpt-realtime-2.1",
            transport: transport
        ) else {
            check("live openai: connects to Realtime with bearer auth and a steps tool", false)
            return
        }
        let lines = Box<[String]>([])
        let errorBox = Box<String?>(nil)
        let done = Box<Bool>(false)
        let speech = Box<Int>(0)
        let transcripts = Box<[String]>([])
        let dropped = Box<String?>(nil)
        provider.events.onSpeechStarted { speech.update { $0 += 1 } }
        provider.events.onTranscript { text in transcripts.update { $0.append(text) } }
        provider.events.onDropped { reason in dropped.set(reason) }

        let stream = provider.stream(BrainTurn(request: ""))
        let consumer = Task { @MainActor in
            do {
                for try await line in stream { lines.update { $0.append(line) } }
                done.set(true)
            } catch {
                errorBox.set(String(describing: error))
                done.set(true)
            }
        }
        defer { consumer.cancel() }

        let connected = waitUntil {
            transport.socket != nil && transport.sentStrings.contains { $0.contains("session.update") }
        }
        let socket = transport.socket
        let sessionUpdate = transport.sentObjects.first { $0["type"]?.stringValue == "session.update" }
        let session = sessionUpdate?["session"]
        let tools = session?["tools"]?.arrayValue
        let audioRate = session?["audio"]?["input"]?["format"]?["rate"]?.numberValue
        check(
            "live openai: connects to Realtime with bearer auth and a steps tool",
            connected
                && socket?.url.absoluteString == "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1"
                && socket?.headers["Authorization"] == "Bearer test-key"
                && audioRate == 24_000
                && tools?.first?["name"]?.stringValue == "steps"
                && tools?.first?["type"]?.stringValue == "function"
        )

        for line in openAISession.split(separator: "\n").map(String.init) {
            socket?.push(line)
        }
        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let frame = Frame(sequence: 1, data: Data([0xFF, 0xD8, 0xFF, 0xE0]), pixelSize: CGSize(width: 64, height: 32))
        Task {
            await provider.appendAudio(pcm)
            await provider.appendFrame(frame)
        }
        let streamed = waitUntil {
            lines.value.count == 2
                && transcripts.value == ["Done, split."]
                && transport.sentObjects.contains { $0["item"]?["type"]?.stringValue == "function_call_output" }
                && transport.sentObjects.contains { $0["type"]?.stringValue == "response.create" }
        }
        let sent = transport.sentObjects
        let append = sent.first { $0["type"]?.stringValue == "input_audio_buffer.append" }
        let image = sent.first { $0["type"]?.stringValue == "conversation.item.create" && $0["item"]?["content"]?.arrayValue?.first?["type"]?.stringValue == "input_image" }
        let imageURL = image?["item"]?["content"]?.arrayValue?.first?["image_url"]?.stringValue
        let toolOutput = sent.first { $0["item"]?["type"]?.stringValue == "function_call_output" }
        check(
            "live openai: audio is PCM16 base64 and frames go as input_image data URLs",
            streamed
                && append?["audio"]?.stringValue == pcm.base64EncodedString()
                && imageURL == "data:image/jpeg;base64,\(frame.data.base64EncodedString())"
        )
        check(
            "live openai: a steps call becomes two step lines and a function_call_output",
            lines.value == ["do split-right", "say \"split\""]
                && toolOutput?["item"]?["call_id"]?.stringValue == "call_1"
                && sent.filter { $0["type"]?.stringValue == "response.create" }.count >= 1
                && speech.value == 1
        )

        Task { await provider.stop() }
        let cancelled = waitUntil {
            let types = transport.sentObjects.compactMap { $0["type"]?.stringValue }
            return types.contains("response.cancel") && types.contains("input_audio_buffer.clear")
        }
        check(
            "live openai: barge-in sends response.cancel and clears the input buffer",
            cancelled
        )
        for line in openAICancelledTail.split(separator: "\n").map(String.init) {
            socket?.push(line)
        }
        socket?.push(#"{"type":"response.output_item.done","event_id":"e12","response_id":"resp_3","item":{"type":"function_call","id":"item_1","call_id":"call_1","name":"steps","arguments":"{\"lines\":[\"do split-right\"]}"}}"#)
        pump(0.15)
        check(
            "live openai: lines from a cancelled response and a repeated call_id never run",
            lines.value == ["do split-right", "say \"split\""]
                && !transport.sentObjects.contains { $0["item"]?["call_id"]?.stringValue == "call_2" }
        )

        socket?.drop()
        let droppedDone = waitUntil { done.value }
        check(
            "live openai: a dropped socket ends the stream with dropped and reports it",
            droppedDone
                && errorBox.value?.contains("dropped") == true
                && dropped.value != nil
        )
    }

    // MARK: - Recorded Gemini Live session

    private static let geminiSession = #"""
    {"setupComplete":{}}
    {"serverContent":{"outputTranscription":{"text":"Done, "},"turnComplete":false}}
    {"serverContent":{"outputTranscription":{"text":"split."},"turnComplete":true}}
    {"toolCall":{"functionCalls":[{"id":"call_1","name":"steps","args":{"lines":["do split-right","say \"split\""]}}]}}
    """#

    private static let geminiAfterBargeIn = #"""
    {"serverContent":{"interrupted":true}}
    {"toolCall":{"functionCalls":[{"id":"call_2","name":"steps","args":{"lines":["do close-pane"]}}]}}
    {"toolCallCancellation":{"ids":["call_3"]}}
    """#

    private static func geminiRecordedSession(_ check: (String, Bool) -> Void) {
        let transport = FakeTransport()
        guard let provider = try? GeminiLiveProvider(
            apiKey: "gemini-key",
            model: "gemini-live-1",
            transport: transport
        ) else {
            check("live gemini: connects with the key header and a steps declaration", false)
            return
        }
        let lines = Box<[String]>([])
        let errorBox = Box<String?>(nil)
        let done = Box<Bool>(false)
        let transcripts = Box<[String]>([])
        let interrupted = Box<Int>(0)
        provider.events.onTranscript { text in transcripts.update { $0.append(text) } }
        provider.events.onInterrupted { interrupted.update { $0 += 1 } }

        let stream = provider.stream(BrainTurn(request: ""))
        let consumer = Task { @MainActor in
            do {
                for try await line in stream { lines.update { $0.append(line) } }
                done.set(true)
            } catch {
                errorBox.set(String(describing: error))
                done.set(true)
            }
        }
        defer { consumer.cancel() }

        let connected = waitUntil {
            transport.socket != nil && transport.sentStrings.contains { $0.contains("setup") }
        }
        let socket = transport.socket
        let setup = transport.sentObjects.first { $0["setup"] != nil }?["setup"]
        let declaration = setup?["tools"]?.arrayValue?.first?["functionDeclarations"]?.arrayValue?.first
        check(
            "live gemini: connects with the key header and a steps declaration",
            connected
                && socket?.headers["x-goog-api-key"] == "gemini-key"
                && socket?.url.absoluteString.contains("BidiGenerateContent") == true
                && setup?["model"]?.stringValue == "models/gemini-live-1"
                && declaration?["name"]?.stringValue == "steps"
                && setup?["systemInstruction"] != nil
        )

        for line in geminiSession.split(separator: "\n").map(String.init) {
            socket?.push(line)
        }
        let pcm = Data([0x10, 0x20, 0x30, 0x40])
        let frame = Frame(sequence: 2, data: Data([0xFF, 0xD8, 0xFF, 0xE0]), pixelSize: CGSize(width: 32, height: 32))
        Task {
            await provider.appendAudio(pcm)
            await provider.appendFrame(frame)
        }
        let streamed = waitUntil {
            lines.value.count == 2 && transcripts.value == ["Done, split."]
        }
        let sent = transport.sentObjects
        let audio = sent.first { $0["realtimeInput"]?["audio"] != nil }?["realtimeInput"]?["audio"]
        let video = sent.first { $0["realtimeInput"]?["video"] != nil }?["realtimeInput"]?["video"]
        let response = sent.first { $0["toolResponse"] != nil }?["toolResponse"]?["functionResponses"]?.arrayValue?.first
        check(
            "live gemini: audio is 16 kHz PCM16 and frames go as image/jpeg",
            streamed
                && audio?["mimeType"]?.stringValue == "audio/pcm;rate=16000"
                && audio?["data"]?.stringValue == pcm.base64EncodedString()
                && video?["mimeType"]?.stringValue == "image/jpeg"
                && video?["data"]?.stringValue == frame.data.base64EncodedString()
        )
        check(
            "live gemini: a steps call becomes two step lines and a toolResponse",
            lines.value == ["do split-right", "say \"split\""]
                && response?["id"]?.stringValue == "call_1"
                && response?["response"]?["result"]?.stringValue == "received 2"
        )

        _ = awaitResult {
            await provider.stop()
            return true
        }
        for line in geminiAfterBargeIn.split(separator: "\n").map(String.init) {
            socket?.push(line)
        }
        let cancelled = waitUntil {
            transport.sentObjects.contains {
                $0["toolResponse"]?["functionResponses"]?.arrayValue?.first?["id"]?.stringValue == "call_2"
            }
        }
        socket?.push(#"{"toolCall":{"functionCalls":[{"id":"call_1","name":"steps","args":{"lines":["do split-right"]}}]}}"#)
        pump(0.15)
        let cancelledResponse = transport.sentObjects
            .compactMap { $0["toolResponse"]?["functionResponses"]?.arrayValue?.first }
            .first { $0["id"]?.stringValue == "call_2" }
        let callOneResponses = transport.sentObjects
            .filter { object in
                object["toolResponse"]?["functionResponses"]?.arrayValue?.contains {
                    $0["id"]?.stringValue == "call_1"
                } == true
            }
            .count
        check(
            "live gemini: barge-in drops the interrupted turn and ignores a repeated call_id",
            cancelled
                && lines.value == ["do split-right", "say \"split\""]
                && cancelledResponse?["response"]?["result"]?.stringValue == "cancelled"
                && callOneResponses == 1
                && interrupted.value == 2
        )

        Task { await provider.endAudio() }
        let endedAudio = waitUntil {
            transport.sentObjects.contains { $0["realtimeInput"]?["audioStreamEnd"]?.boolValue == true }
        }
        check("live gemini: releasing the talk key sends audioStreamEnd", endedAudio)

        socket?.drop()
        let droppedDone = waitUntil { done.value }
        check(
            "live gemini: a dropped socket ends the stream with dropped",
            droppedDone && errorBox.value?.contains("dropped") == true
        )
    }

    // MARK: - Pipeline

    private static func pipelineChecks(_ check: (String, Bool) -> Void) {
        let executor = FakeExecutor()
        let surfaces = FakeSurfaces()
        let calls = Box<[(String, [String: JSONValue])]>([])
        let pipeline = LiveStepPipeline(
            executor: executor,
            surfaces: surfaces,
            companion: nil,
            router: { method, params in
                calls.update { $0.append((method, params.objectValue ?? [:])) }
                return .object([:])
            },
            confirm: { _ in true }
        )
        pipeline.configure(context: GateContext(personRequest: nil, driveEnabled: false, elements: []))
        pipeline.enqueue(lines: ["do split-right", "say \"hi\"", "run \"rm -rf /\"", "press #1"])
        let ran = waitUntil { pipeline.outcomes.count == 4 }
        let outcomes = pipeline.outcomes
        check(
            "live pipeline: the parser, gate, router and executor run each line in order",
            ran
                && outcomes.count == 4
                && outcomes[0].0 == .doAction(id: "split-right", pane: nil)
                && outcomes[0].1.status == .ok
                && outcomes[1].0 == .say("hi")
                && surfaces.shown == [.say("hi")]
                && outcomes[2].1.status == .denied
                && executor.steps == [.press(element: 1)]
                && calls.value.first?.0 == "actions.invoke"
                && calls.value.first?.1["action"] == .string("split-right")
        )

        let slow = FakeExecutor()
        let entered = Box<Bool>(false)
        let release = Box<Bool>(false)
        slow.onRun = { step in
            guard step == .click(CGPoint(x: 1, y: 2)) else { return }
            entered.set(true)
            while !release.value {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        let slowPipeline = LiveStepPipeline(
            executor: slow,
            surfaces: FakeSurfaces(),
            companion: nil,
            router: { _, _ in .object([:]) },
            confirm: { _ in true }
        )
        slowPipeline.configure(context: GateContext())
        slowPipeline.enqueue(lines: ["click 1 2", "click 3 4"])
        let started = waitUntil { entered.value }
        slowPipeline.bargeIn()
        release.set(true)
        pump(0.15)
        check(
            "live pipeline: barge-in stops the queue, releases held input, and runs no later step",
            started && slow.steps == [.click(CGPoint(x: 1, y: 2))] && slow.releasedCount == 1
        )

        let confirmations = Box<Int>(0)
        let deniedExecutor = FakeExecutor()
        let deniedPipeline = LiveStepPipeline(
            executor: deniedExecutor,
            surfaces: FakeSurfaces(),
            companion: nil,
            router: { _, _ in .object([:]) },
            confirm: { _ in
                confirmations.update { $0 += 1 }
                return false
            }
        )
        deniedPipeline.configure(context: GateContext())
        deniedPipeline.enqueue(lines: ["key cmd+q"])
        let denied = waitUntil { deniedPipeline.outcomes.count == 1 }
        check(
            "live pipeline: a gate confirmation that the person denies never reaches the executor",
            denied
                && confirmations.value == 1
                && deniedExecutor.steps.isEmpty
                && deniedPipeline.outcomes.first?.1.status == .denied
        )
    }

    // MARK: - Frame gate

    private static func frameGateChecks(_ check: (String, Bool) -> Void) {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let first = LiveFramePump.shouldSend(
            sequence: 1, lastSequence: nil, lastSentAt: nil, now: t0, isTalking: true
        )
        let tooSoon = LiveFramePump.shouldSend(
            sequence: 2, lastSequence: 1, lastSentAt: t0,
            now: t0.addingTimeInterval(0.5), isTalking: true
        )
        let unchanged = LiveFramePump.shouldSend(
            sequence: 1, lastSequence: 1, lastSentAt: t0,
            now: t0.addingTimeInterval(2), isTalking: true
        )
        let next = LiveFramePump.shouldSend(
            sequence: 2, lastSequence: 1, lastSentAt: t0,
            now: t0.addingTimeInterval(1.0), isTalking: true
        )
        let quiet = LiveFramePump.shouldSend(
            sequence: 2, lastSequence: 1, lastSentAt: t0,
            now: t0.addingTimeInterval(2), isTalking: false
        )
        check(
            "live frames: at most one a second, only a changed frame, and only while talking",
            first && !tooSoon && !unchanged && next && !quiet
        )
    }

    // MARK: - Model catalog

    private static func modelCatalogChecks(_ check: (String, Bool) -> Void) {
        let openAI = Data(#"{"data":[{"id":"gpt-realtime-2.1"},{"id":"gpt-realtime-1.5"},{"id":"gpt-4o-mini"}]}"#.utf8)
        let openAIModels = LiveModelCatalog.parseOpenAIModels(openAI)
        check(
            "live models: OpenAI lists only the provider's realtime models",
            openAIModels.map(\.id) == ["gpt-realtime-1.5", "gpt-realtime-2.1"]
        )
        let gemini = Data(#"{"models":[{"name":"models/gemini-live-1","displayName":"Gemini Live","supportedGenerationMethods":["generateContent","bidiGenerateContent"]},{"name":"models/gemini-flash","supportedGenerationMethods":["generateContent"]}]}"#.utf8)
        let geminiModels = LiveModelCatalog.parseGeminiModels(gemini)
        check(
            "live models: Gemini lists only models that support BidiGenerateContent",
            geminiModels.map(\.id) == ["gemini-live-1"] && geminiModels.first?.displayName == "Gemini Live"
        )
        let unauthorized = FakeTransport(httpReply: BrainHTTPReply(statusCode: 401))
        let result = awaitResult {
            try await LiveModelCatalog.listModels(kind: .openAI, apiKey: "bad", transport: unauthorized)
        }
        var rejectedKey = false
        if case .failure(let error) = result, let live = error as? LiveProviderError, live == .unauthorized {
            rejectedKey = true
        }
        check("live models: a 401 from the provider reports unauthorized", rejectedKey)
    }

    // MARK: - Settings

    private static func settingsChecks(_ check: (String, Bool) -> Void) {
        var config = AppConfig.default
        config.ask.liveEnabled = true
        config.ask.liveProvider = "gemini"
        config.ask.liveModel = "gemini-live-1"
        let settings = LiveSettings(config: config)
        check(
            "live settings: config maps to enabled, provider and model",
            settings.enabled
                && settings.provider == .gemini
                && settings.model == "gemini-live-1"
                && LiveProviderKind.openAI.keychainAccount == "live.openai"
                && LiveProviderKind.gemini.keychainAccount == "live.gemini"
                && LiveProviderKind.openAI.keychainAccount != LiveProviderKind.gemini.keychainAccount
        )
        let keys = ["ask.live.enabled", "ask.live.provider", "ask.live.model"]
        check(
            "live settings: all three config keys are person-only",
            keys.allSatisfy { ConfigSchema.entry(for: $0)?.personOnly == true }
        )
        let unknown = LiveProviderKind(configValue: "something-else")
        check("live settings: an unknown provider is not accepted", unknown == nil)
    }

    // MARK: - Helpers

    private static func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            pump(0.01)
        }
        return condition()
    }

    private static func awaitResult<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) -> Result<T, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        let box = Box<Result<T, Error>?>(nil)
        Task.detached {
            do {
                box.set(.success(try await work()))
            } catch {
                box.set(.failure(error))
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        return box.value ?? .failure(LiveProviderError.dropped)
    }

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: T

        init(_ value: T) {
            stored = value
        }

        var value: T {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func set(_ value: T) {
            lock.lock()
            stored = value
            lock.unlock()
        }

        func update(_ body: (inout T) -> Void) {
            lock.lock()
            body(&stored)
            lock.unlock()
        }
    }

    private final class FakeSocket: LiveWebSocket, @unchecked Sendable {
        let url: URL
        let headers: [String: String]
        private let lock = NSLock()
        private var sent: [String] = []
        private var incoming: [String] = []
        private var waiter: CheckedContinuation<String?, Error>?
        private var closed = false

        init(url: URL, headers: [String: String]) {
            self.url = url
            self.headers = headers
        }

        func connect() async throws {}

        func send(_ text: String) async throws {
            record(text)
        }

        private func record(_ text: String) {
            lock.lock()
            sent.append(text)
            lock.unlock()
        }

        private enum Ready {
            case message(String)
            case closed
            case wait
        }

        private func takeReady() -> Ready {
            lock.lock()
            defer { lock.unlock() }
            if !incoming.isEmpty {
                return .message(incoming.removeFirst())
            }
            return closed ? .closed : .wait
        }

        private func register(_ continuation: CheckedContinuation<String?, Error>) {
            lock.lock()
            if !incoming.isEmpty {
                let next = incoming.removeFirst()
                lock.unlock()
                continuation.resume(returning: next)
                return
            }
            if closed {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            waiter = continuation
            lock.unlock()
        }

        func receive() async throws -> String? {
            switch takeReady() {
            case .message(let text): return text
            case .closed: return nil
            case .wait: break
            }
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
                register(continuation)
            }
        }

        func close() async {
            drop()
        }

        func push(_ text: String) {
            lock.lock()
            if let waiting = waiter {
                waiter = nil
                lock.unlock()
                waiting.resume(returning: text)
                return
            }
            incoming.append(text)
            lock.unlock()
        }

        func drop() {
            lock.lock()
            closed = true
            if let waiting = waiter {
                waiter = nil
                lock.unlock()
                waiting.resume(returning: nil)
                return
            }
            lock.unlock()
        }

        var sentStrings: [String] {
            lock.lock()
            defer { lock.unlock() }
            return sent
        }
    }

    private final class FakeTransport: LiveWebSocketTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var sockets: [FakeSocket] = []
        private let reply: BrainHTTPReply?

        init(httpReply: BrainHTTPReply? = nil) {
            reply = httpReply
        }

        func open(url: URL, headers: [String: String]) -> any LiveWebSocket {
            let socket = FakeSocket(url: url, headers: headers)
            lock.lock()
            sockets.append(socket)
            lock.unlock()
            return socket
        }

        func httpGet(_ request: URLRequest) async throws -> BrainHTTPReply {
            if let reply { return reply }
            throw LiveProviderError.transport("no HTTP fixture")
        }

        var socket: FakeSocket? {
            lock.lock()
            defer { lock.unlock() }
            return sockets.last
        }

        var sentStrings: [String] {
            socket?.sentStrings ?? []
        }

        var sentObjects: [JSONValue] {
            sentStrings.compactMap { JSONValue.parseLine($0) }
        }
    }

    private final class FakeExecutor: StepExecutor, @unchecked Sendable {
        private struct State {
            var ran: [Step] = []
            var releases = 0
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        var onRun: (@Sendable (Step) async -> Void)?

        func run(_ step: Step, mapping: FrameMapping) async -> StepOutcome {
            state.withLock { $0.ran.append(step) }
            if let onRun { await onRun(step) }
            return StepOutcome(status: .ok, detail: "ran")
        }

        func releaseAll() {
            state.withLock { $0.releases += 1 }
        }

        var steps: [Step] {
            state.withLock { $0.ran }
        }

        var releasedCount: Int {
            state.withLock { $0.releases }
        }
    }

    @MainActor
    private final class FakeSurfaces: AskSurfaces {
        private(set) var shown: [Step] = []

        func show(_ step: Step, anchor: SurfaceAnchor) -> String {
            shown.append(step)
            return "surface-\(shown.count)"
        }

        func edit(_ id: String, _ change: SurfaceChange) {}
        func erase(_ id: String) {}
        func clear() {}
        func surfaceUnderPointer() -> String? { nil }
        func newest() -> String? { nil }
        var colorNames: [String] { SurfaceColorNames.names }
    }
}
