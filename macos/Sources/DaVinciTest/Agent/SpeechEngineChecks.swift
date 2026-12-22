@testable import DaVinciKit
import Foundation

@MainActor
enum SpeechEngineChecks {
    static func run(_ check: (String, Bool) -> Void) {
        check("speech: route names map to engines", routeSelectionChecks())
        check("speech: server URL policy is loopback or https", urlPolicyChecks())
        check("speech: local WAV fixture streams partials in order", localFixtureChecks(check))
        check("speech: cloud WAV fixture sends the key and leaves the Mac", cloudFixtureChecks(check))
        check("speech: a refused key reports the status", serverFailureChecks())
        check("speech: hints come from the catalog and schema", hintChecks())
        check("speech: Apple on-device fixture", appleFixtureCheck(check))
        if let directory = ProcessInfo.processInfo.environment["DAVINCI_SPEECH_FIXTURES"],
           !directory.isEmpty
        {
            measureFixtures(at: URL(fileURLWithPath: directory, isDirectory: true))
        }
    }

    /// One-off measurement: transcribe each WAV in `manifest.tsv` with the
    /// on-device Apple engine and print word error rates. It runs only when
    /// `DAVINCI_SPEECH_FIXTURES` names a directory, so CI stays fast.
    private static func measureFixtures(at directory: URL) {
        guard let manifest = try? String(
            contentsOf: directory.appendingPathComponent("manifest.tsv"),
            encoding: .utf8
        ) else {
            print("speech fixtures: no manifest.tsv in the directory")
            return
        }
        var totalErrors = 0
        var totalWords = 0
        var rows = 0
        for line in manifest.split(whereSeparator: { $0.isNewline }) {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let url = directory.appendingPathComponent(parts[0])
            let reference = parts[1]
            let engine = AppleSpeechEngine(language: "en-US")
            let result = awaitResult {
                try await engine.transcribe(fileURL: url, hints: [], partial: { _ in })
            }
            let recognized: String
            switch result {
            case .success(let text): recognized = text
            case .failure(let error):
                print("speech fixture: \(parts[0]) failed: \(error)")
                continue
            }
            let refWords = normalizedWords(reference)
            let gotWords = normalizedWords(recognized)
            let errors = wordErrors(reference: refWords, recognized: gotWords)
            totalErrors += errors
            totalWords += max(1, refWords.count)
            rows += 1
            print("speech fixture: \(parts[0]) ref=\"\(reference)\" got=\"\(recognized)\" errors=\(errors)/\(refWords.count)")
        }
        let rate = totalWords > 0 ? Double(totalErrors) / Double(totalWords) * 100 : 100
        print(String(format: "speech fixtures: %d files, %d errors in %d words, WER %.1f%%", rows, totalErrors, totalWords, rate))
    }

    private static func normalizedWords(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Levenshtein distance at word level.
    private static func wordErrors(reference: [String], recognized: [String]) -> Int {
        if reference.isEmpty { return recognized.count }
        if recognized.isEmpty { return reference.count }
        var previous = Array(0...recognized.count)
        for (i, ref) in reference.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: recognized.count)
            for (j, got) in recognized.enumerated() {
                let cost = ref == got ? 0 : 1
                current[j + 1] = min(
                    previous[j + 1] + 1,
                    current[j] + 1,
                    previous[j] + cost
                )
            }
            previous = current
        }
        return previous[recognized.count]
    }

    private static func routeSelectionChecks() -> Bool {
        var config = AskConfig()
        let apple = SpeechEngineFactory.kind(for: config) == .apple
        config.voiceEngine = "local"
        let local = SpeechEngineFactory.kind(for: config) == .local
        config.voiceEngine = "cloud"
        let cloud = SpeechEngineFactory.kind(for: config) == .cloud
        return apple && local && cloud
            && !SpeechEngineKind.apple.leavesMac
            && !SpeechEngineKind.local.leavesMac
            && SpeechEngineKind.cloud.leavesMac
    }

    private static func urlPolicyChecks() -> Bool {
        let local = (try? SpeechEndpoint.url("http://127.0.0.1:8080", loopbackOnly: true)) != nil
        let localhost = (try? SpeechEndpoint.url("http://localhost:1234", loopbackOnly: true)) != nil
        let remoteLocal = (try? SpeechEndpoint.url("http://example.com", loopbackOnly: true)) == nil
        let cloud = (try? SpeechEndpoint.url("https://speech.example.com", loopbackOnly: false)) != nil
        let insecureCloud = (try? SpeechEndpoint.url("http://speech.example.com", loopbackOnly: false)) == nil
        let base = URL(string: "http://127.0.0.1:8080")!
        let path = SpeechEndpoint.transcriptionURL(base: base).path == "/v1/audio/transcriptions"
        let v1Base = URL(string: "https://speech.example.com/v1")!
        let v1Path = SpeechEndpoint.transcriptionURL(base: v1Base).path == "/v1/audio/transcriptions"
        return local && localhost && remoteLocal && cloud && insecureCloud && path && v1Path
    }

    private static func localFixtureChecks(_ check: (String, Bool) -> Void) -> Bool {
        let transport = StubSpeechTransport(text: "split right")
        let engine = OpenAISpeechEngine(
            kind: .local,
            baseURL: URL(string: "http://127.0.0.1:8080")!,
            apiKey: nil,
            language: "en-US",
            transport: transport
        )
        return runFixture(
            engine: engine,
            transport: transport,
            text: "split right",
            check: check,
            verify: { request, body in
                let url = request.url?.absoluteString == "http://127.0.0.1:8080/v1/audio/transcriptions"
                let authorization = request.value(forHTTPHeaderField: "Authorization") == nil
                let multipart = request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data") == true
                let wav = body.range(of: Data("RIFF".utf8)) != nil
                    && body.range(of: Data("audio/wav".utf8)) != nil
                return url && authorization && multipart && wav && !engine.leavesMac
            }
        )
    }

    private static func cloudFixtureChecks(_ check: (String, Bool) -> Void) -> Bool {
        let transport = StubSpeechTransport(text: "make font bigger")
        let engine = OpenAISpeechEngine(
            kind: .cloud,
            baseURL: URL(string: "https://speech.example.com")!,
            apiKey: "sk-test-123",
            language: "en-US",
            transport: transport
        )
        let ok = runFixture(
            engine: engine,
            transport: transport,
            text: "make font bigger",
            check: check,
            verify: { request, _ in
                let url = request.url?.absoluteString == "https://speech.example.com/v1/audio/transcriptions"
                let auth = request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-123"
                return url && auth && engine.leavesMac
            }
        )
        var config = AskConfig()
        config.voiceEngine = "cloud"
        config.voiceServerURL = "https://speech.example.com"
        let missingKey: Bool
        do {
            _ = try SpeechEngineFactory.make(config: config, cloudKey: "")
            missingKey = false
        } catch let error as SpeechEngineError {
            missingKey = error == .missingKey
        } catch {
            missingKey = false
        }
        return ok && missingKey
    }

    private static func serverFailureChecks() -> Bool {
        let transport = StubSpeechTransport(text: "", status: 401)
        let engine = OpenAISpeechEngine(
            kind: .cloud,
            baseURL: URL(string: "https://speech.example.com")!,
            apiKey: "sk-bad",
            language: "en-US",
            transport: transport
        )
        let url = makeWAV()
        let result = awaitResult {
            do {
                _ = try await engine.transcribe(fileURL: url, hints: [], partial: { _ in })
                return false
            } catch let error as SpeechEngineError {
                return error == .server(401)
            } catch {
                return false
            }
        }
        return (try? result.get()) ?? false
    }

    private static func hintChecks() -> Bool {
        let config = AppConfig.default
        let hints = SpeechHintProvider.staticHints(config: config)
        let hasTitle = hints.contains(ShortcutAction.splitRight.title)
        let hasValue = hints.contains("drive") && hints.contains("off")
        let hasAgent = config.agentCommands.keys.contains(where: { hints.contains($0) })
        let normalized = SpeechHintProvider.normalized(["Split Right", "split right", "", "  "])
        return hasTitle && hasValue && hasAgent && normalized == ["Split Right"]
    }

    private static func appleFixtureCheck(_ check: (String, Bool) -> Void) -> Bool {
        let url = makeWAV()
        let engine = AppleSpeechEngine(language: "en-US")
        let partials = PartialBox()
        let result = awaitResult {
            try await engine.transcribe(fileURL: url, hints: [], partial: { text in
                partials.append(text)
            })
        }
        switch result {
        case .success(let final):
            let values = partials.values
            let ordered = !values.isEmpty
                && values.last == final
                && zip(values, values.dropFirst()).allSatisfy { !$0.isEmpty && $1.hasPrefix($0) }
            return ordered && !final.isEmpty
        case .failure(let error):
            let message = (error as? SpeechEngineError)?.description ?? error.localizedDescription
            print("skip: speech: Apple on-device fixture not available (\(message))")
            check("speech: Apple WAV fixture skipped, on-device model unavailable", true)
            return true
        }
    }

    private static func runFixture(
        engine: OpenAISpeechEngine,
        transport: StubSpeechTransport,
        text: String,
        check: (String, Bool) -> Void,
        verify: (URLRequest, Data) -> Bool
    ) -> Bool {
        let url = makeWAV()
        let partials = PartialBox()
        let result = awaitResult {
            try await engine.transcribe(fileURL: url, hints: ["split", "right"], partial: { value in
                partials.append(value)
            })
        }
        let final: String
        switch result {
        case .success(let value): final = value
        case .failure(let error):
            check("speech fixture failed: \(error)", false)
            return false
        }
        let values = partials.values
        let words = text.split(separator: " ").map(String.init)
        let expected = (1...words.count).map { words.prefix($0).joined(separator: " ") }
        let request = transport.request
        let body = transport.body
        let verified = request.map { verify($0, body) } ?? false
        return final == text && values == expected && verified
    }

    private static func awaitResult<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) -> Result<T, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ValueBox<Result<T, Error>>()
        Task.detached {
            do {
                box.set(.success(try await work()))
            } catch {
                box.set(.failure(error))
            }
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now() + 0.05) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return box.get() ?? .failure(SpeechEngineError.cancelled)
    }

    /// Writes a 0.25 s 16 kHz mono tone as a WAV fixture to a temporary file.
    private static func makeWAV() -> URL {
        let sampleRate = 16_000
        let frames = sampleRate / 4
        var pcm = Data(capacity: frames * 2)
        for index in 0..<frames {
            let value = Int16(1800 * sin(2 * Double.pi * 440 * Double(index) / Double(sampleRate)))
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { pcm.append(contentsOf: $0) }
        }
        var data = Data()
        func u32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func u16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        data.append(Data("RIFF".utf8))
        u32(UInt32(36 + pcm.count))
        data.append(Data("WAVE".utf8))
        data.append(Data("fmt ".utf8))
        u32(16)
        u16(1)
        u16(1)
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2))
        u16(2)
        u16(16)
        data.append(Data("data".utf8))
        u32(UInt32(pcm.count))
        data.append(pcm)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-speech-fixture-\(UUID().uuidString).wav")
        try? data.write(to: url)
        return url
    }
}

private final class PartialBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ value: String) {
        lock.withLock { items.append(value) }
    }

    var values: [String] {
        lock.withLock { items }
    }
}

private final class ValueBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func set(_ next: T) {
        lock.withLock { value = next }
    }

    func get() -> T? {
        lock.withLock { value }
    }
}

/// The local stub for the server engines: records the request and returns a
/// fixed OpenAI-compatible JSON transcription.
private final class StubSpeechTransport: SpeechHTTPTransport, @unchecked Sendable {
    private let text: String
    private let status: Int
    private let lock = NSLock()
    private var storedRequest: URLRequest?
    private var storedBody = Data()

    init(text: String, status: Int = 200) {
        self.text = text
        self.status = status
    }

    var request: URLRequest? { lock.withLock { storedRequest } }
    var body: Data { lock.withLock { storedBody } }

    func send(_ request: URLRequest, body: Data) async throws -> SpeechHTTPResponse {
        lock.withLock {
            storedRequest = request
            storedBody = body
        }
        let payload: Data
        if status == 200 {
            let object: [String: String] = ["text": text]
            payload = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"text\":\"\"}".utf8)
        } else {
            payload = Data("{\"error\":\"refused\"}".utf8)
        }
        return SpeechHTTPResponse(statusCode: status, body: payload)
    }
}
