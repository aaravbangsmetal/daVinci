import AVFoundation
import Foundation

/// The response a speech HTTP transport returns.
public struct SpeechHTTPResponse: Sendable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

/// The one network door for speech engines. The local engine reaches only
/// loopback and the cloud engine only `https://`; tests inject a stub so no
/// network or key is needed.
public protocol SpeechHTTPTransport: Sendable {
    func send(_ request: URLRequest, body: Data) async throws -> SpeechHTTPResponse
}

/// The production transport: one reused session that refuses redirects, so a
/// request can never leave the host the person allowed.
public final class URLSessionSpeechTransport: SpeechHTTPTransport, @unchecked Sendable {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest, body: Data) async throws -> SpeechHTTPResponse {
        let (data, response) = try await session.upload(for: request, from: body)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return SpeechHTTPResponse(statusCode: status, body: data)
    }
}

/// Speech through any OpenAI-compatible `/v1/audio/transcriptions` endpoint.
/// The local engine accepts loopback only and sends no key; the cloud engine
/// requires `https://` and sends the person's key in the Authorization header.
public final class OpenAISpeechEngine: SpeechEngine, SpeechEngineLevelReporting,
    SpeechEnginePreparing, SpeechFileRecognizing, @unchecked Sendable
{
    /// The transcription endpoint requires a model field, and the config
    /// schema has no speech model key yet. The server's own default is used
    /// when it ignores the field; a follow-up adds a discoverable model.
    static let transcriptionModel = "whisper-1"

    public let kind: SpeechEngineKind
    public let baseURL: URL
    public let leavesMac: Bool
    private let apiKey: String?
    private let language: String
    private let transport: any SpeechHTTPTransport

    public var onLevel: (@Sendable (Float) -> Void)?

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var captured = Data()
    private var partialHandler: (@Sendable (String) -> Void)?
    private var isCapturing = false

    public init(
        kind: SpeechEngineKind,
        baseURL: URL,
        apiKey: String?,
        language: String,
        transport: any SpeechHTTPTransport = URLSessionSpeechTransport()
    ) {
        self.kind = kind
        self.baseURL = baseURL
        self.leavesMac = kind.leavesMac
        self.apiKey = apiKey
        self.language = language
        self.transport = transport
    }

    public func prepare(progress: (@Sendable (Double) -> Void)?) async throws {
        progress?(1)
    }

    public func start(
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hardware = input.outputFormat(forBus: 0)
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: hardware, to: target) else {
            throw SpeechEngineError.encoding
        }
        lock.withLock {
            self.engine = engine
            captured.removeAll(keepingCapacity: true)
            partialHandler = partial
            isCapturing = true
        }
        let level = onLevel
        input.installTap(onBus: 0, bufferSize: 4096, format: hardware) { [weak self] buffer, _ in
            if let level { level(SpeechAudio.level(buffer)) }
            guard let self else { return }
            let frames = AVAudioFrameCount(
                Double(buffer.frameLength) * target.sampleRate / max(1, hardware.sampleRate)
            ) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames) else {
                return
            }
            var consumed = false
            var conversionError: NSError?
            let block: AVAudioConverterInputBlock = { _, status in
                if consumed {
                    status.pointee = .endOfStream
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            converter.convert(to: converted, error: &conversionError, withInputFrom: block)
            guard conversionError == nil, converted.frameLength > 0,
                  let samples = converted.int16ChannelData
            else { return }
            let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
            let chunk = Data(bytes: samples[0], count: byteCount)
            self.lock.withLock {
                guard self.isCapturing else { return }
                self.captured.append(chunk)
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            lock.withLock { self.engine = nil; isCapturing = false }
            throw SpeechEngineError.audio(error.localizedDescription)
        }
    }

    public func finish() async throws -> String {
        let state = lock.withLock {
            () -> (AVAudioEngine?, Data, (@Sendable (String) -> Void)?) in
            let value = (engine, captured, partialHandler)
            engine = nil
            captured = Data()
            partialHandler = nil
            isCapturing = false
            return value
        }
        state.0?.stop()
        state.0?.inputNode.removeTap(onBus: 0)
        guard !state.1.isEmpty else { throw SpeechEngineError.emptyTranscript }
        return try await upload(wav: Self.wav(pcm: state.1), partial: state.2 ?? { _ in })
    }

    public func cancel() {
        let engine = lock.withLock { () -> AVAudioEngine? in
            let value = self.engine
            self.engine = nil
            self.captured = Data()
            self.partialHandler = nil
            self.isCapturing = false
            return value
        }
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
    }

    public func transcribe(
        fileURL: URL,
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw SpeechEngineError.audio(error.localizedDescription)
        }
        guard !data.isEmpty else { throw SpeechEngineError.encoding }
        return try await upload(wav: data, partial: partial)
    }

    private func upload(wav: Data, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: SpeechEndpoint.transcriptionURL(base: baseURL))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let body = Self.multipart(boundary: boundary, wav: wav, language: language)
        let response: SpeechHTTPResponse
        do {
            response = try await transport.send(request, body: body)
        } catch {
            throw SpeechEngineError.serverUnavailable
        }
        guard (200..<300).contains(response.statusCode) else {
            throw SpeechEngineError.server(response.statusCode)
        }
        let text = try Self.text(from: response.body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw SpeechEngineError.emptyTranscript }
        Self.emitPartials(text, to: partial)
        return text
    }

    static func text(from body: Data) throws -> String {
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let text = object["text"] as? String
        {
            return text
        }
        if let text = String(data: body, encoding: .utf8), !text.hasPrefix("{") {
            return text
        }
        throw SpeechEngineError.server(200)
    }

    /// Emits growing word prefixes so the capsule and the Ask session receive
    /// the same ordered partial stream every engine produces.
    static func emitPartials(_ text: String, to partial: @escaping @Sendable (String) -> Void) {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return }
        for count in 1...words.count {
            partial(words.prefix(count).joined(separator: " "))
        }
    }

    static func multipart(boundary: String, wav: Data, language: String) -> Data {
        var data = Data()
        func field(_ name: String, _ value: String) {
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            data.append(Data("\(value)\r\n".utf8))
        }
        field("model", transcriptionModel)
        field("response_format", "json")
        if !language.isEmpty { field("language", language) }
        data.append(Data("--\(boundary)\r\n".utf8))
        data.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        data.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        data.append(wav)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return data
    }

    /// Wraps 16 kHz mono signed 16-bit PCM in a RIFF/WAVE container.
    static func wav(pcm: Data, sampleRate: Int = 16_000) -> Data {
        var data = Data(capacity: 44 + pcm.count)
        func little(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func little16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        data.append(Data("RIFF".utf8))
        little(UInt32(36 + pcm.count))
        data.append(Data("WAVE".utf8))
        data.append(Data("fmt ".utf8))
        little(16)
        little16(1)
        little16(1)
        little(UInt32(sampleRate))
        little(UInt32(sampleRate * 2))
        little16(2)
        little16(16)
        data.append(Data("data".utf8))
        little(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
