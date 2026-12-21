import AVFoundation
import Foundation
import Speech

/// Apple's on-device speech-to-text. On macOS 26 and later it uses
/// `SpeechAnalyzer` with `SpeechTranscriber`; on macOS 14–25 it uses
/// `SFSpeechRecognizer` with on-device recognition required. Audio stays on
/// this Mac either way. Capture opens only between `start` and `finish`.
public final class AppleSpeechEngine: SpeechEngine, SpeechEngineLevelReporting,
    SpeechEnginePreparing, SpeechFileRecognizing, @unchecked Sendable
{
    public let language: String
    public var leavesMac: Bool { false }
    public var onLevel: (@Sendable (Float) -> Void)?

    private let lock = NSLock()
    private var session: (any AppleSpeechSession)?

    public init(language: String = "") {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = trimmed.isEmpty ? Locale.current.identifier : trimmed
    }

    public func start(
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws {
        let next = makeSession()
        lock.withLock { session = next }
        let level: @Sendable (Float) -> Void = { [weak self] value in self?.onLevel?(value) }
        do {
            try await next.start(hints: hints, partial: partial, level: level)
        } catch {
            lock.withLock { if session === next { session = nil } }
            next.cancel()
            throw error
        }
    }

    public func finish() async throws -> String {
        guard let active = lock.withLock({ session }) else { return "" }
        lock.withLock { if session === active { session = nil } }
        return try await active.finish()
    }

    public func cancel() {
        let active = lock.withLock { () -> (any AppleSpeechSession)? in
            let current = session
            session = nil
            return current
        }
        active?.cancel()
    }

    /// Installs the on-device language asset through the system. This is
    /// what the welcome card shows progress for on first use.
    public func prepare(progress: (@Sendable (Double) -> Void)?) async throws {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let locale = Locale(identifier: language)
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                throw SpeechEngineError.unsupportedLanguage
            }
            let transcriber = SpeechTranscriber(
                locale: supported,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: []
            )
            try await AnalyzerSpeechSession.installAsset(for: transcriber, progress: progress)
            return
        }
        #endif
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.supportsOnDeviceRecognition
        else { throw SpeechEngineError.unsupportedLanguage }
        progress?(1)
    }

    public func transcribe(
        fileURL: URL,
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return try await AnalyzerSpeechSession.transcribe(
                fileURL: fileURL,
                language: language,
                partial: partial
            )
        }
        #endif
        return try await LegacySpeechSession.transcribe(
            fileURL: fileURL,
            language: language,
            hints: hints,
            partial: partial
        )
    }

    private func makeSession() -> any AppleSpeechSession {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return AnalyzerSpeechSession(language: language)
        }
        #endif
        return LegacySpeechSession(language: language)
    }
}

/// One live recognition session. Both Apple backends expose the same three
/// calls so the engine holds either without leaking availability checks.
protocol AppleSpeechSession: AnyObject, Sendable {
    func start(
        hints: [String],
        partial: @escaping @Sendable (String) -> Void,
        level: @escaping @Sendable (Float) -> Void
    ) async throws
    func finish() async throws -> String
    func cancel()
}

/// Collects finalized and volatile results in one place, shared by the file
/// and live paths.
final class SpeechResultCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var finalized = ""
    private var volatile = ""
    private var failure: Error?

    func accept(_ text: String, isFinal: Bool) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if isFinal {
            if finalized.isEmpty {
                finalized = trimmed
            } else if trimmed == finalized || finalized.hasSuffix(trimmed) {
                // Some backends repeat the last final result.
            } else if trimmed.hasPrefix(finalized) {
                finalized = trimmed
            } else {
                finalized += " " + trimmed
            }
            volatile = ""
            return finalized
        }
        volatile = trimmed
        return finalized.isEmpty ? trimmed : finalized + " " + trimmed
    }

    func fail(_ error: Error) {
        lock.withLock { if failure == nil { failure = error } }
    }

    var error: Error? { lock.withLock { failure } }

    /// The best complete answer: finalized text, then any trailing volatile
    /// words the recognizer never marked final.
    var transcript: String {
        lock.withLock {
            if finalized.isEmpty { return volatile }
            if volatile.isEmpty { return finalized }
            if volatile.hasPrefix(finalized) { return volatile }
            return finalized + " " + volatile
        }
    }
}

/// Root-mean-square level of one audio buffer, scaled to the meter's 0…1
/// range. Silence maps to zero.
enum SpeechAudio {
    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        var sum: Float = 0
        for channel in 0..<channels {
            let samples = data[channel]
            for frame in 0..<frames {
                let sample = samples[frame]
                sum += sample * sample
            }
        }
        let mean = sum / Float(max(1, frames * channels))
        let rms = sqrtf(mean)
        return min(1, max(0, rms * 8))
    }
}

// MARK: - macOS 14–25

final class LegacySpeechSession: AppleSpeechSession, @unchecked Sendable {
    private let language: String
    private let lock = NSLock()
    private let collector = SpeechResultCollector()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var partial: (@Sendable (String) -> Void)?
    private var done = false

    init(language: String) {
        self.language = language
    }

    func start(
        hints: [String],
        partial: @escaping @Sendable (String) -> Void,
        level: @escaping @Sendable (Float) -> Void
    ) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.isAvailable
        else { throw SpeechEngineError.unsupportedLanguage }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        guard recognizer.supportsOnDeviceRecognition else {
            throw SpeechEngineError.unsupportedLanguage
        }
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = hints

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            level(SpeechAudio.level(buffer))
            self?.request?.append(buffer)
        }
        self.partial = partial
        self.engine = engine
        self.request = request
        self.recognizer = recognizer

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                if let combined = self.collector.accept(text, isFinal: result.isFinal) {
                    if result.isFinal {
                        self.lock.withLock { self.done = true }
                    } else {
                        partial(combined)
                    }
                }
            }
            if let error {
                self.collector.fail(SpeechEngineError.audio(error.localizedDescription))
                self.lock.withLock { self.done = true }
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stopAudio()
            throw SpeechEngineError.audio(error.localizedDescription)
        }
    }

    func finish() async throws -> String {
        let started = lock.withLock { request != nil || engine != nil }
        guard started else { throw SpeechEngineError.emptyTranscript }
        stopAudio()
        request?.endAudio()
        for _ in 0..<250 {
            let finished = lock.withLock { done }
            if finished { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        if let error = collector.error {
            if collector.transcript.isEmpty { throw error }
        }
        let text = collector.transcript
        guard !text.isEmpty else { throw SpeechEngineError.emptyTranscript }
        return text
    }

    func cancel() {
        task?.cancel()
        task = nil
        stopAudio()
        request?.endAudio()
        request = nil
        lock.withLock { done = true }
    }

    private func stopAudio() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
    }

    static func transcribe(
        fileURL: URL,
        language: String,
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition
        else { throw SpeechEngineError.unsupportedLanguage }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = hints

        let state = FileRecognitionState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.setContinuation(continuation)
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result {
                        let text = result.bestTranscription.formattedString
                        if result.isFinal {
                            partial(text)
                            state.finish(result: text)
                        } else {
                            partial(text)
                        }
                    } else if let error {
                        state.finish(error: SpeechEngineError.audio(error.localizedDescription))
                    }
                }
                state.setTask(task)
            }
        } onCancel: {
            state.cancel()
        }
    }
}

/// Resumes one file-recognition continuation exactly once.
private final class FileRecognitionState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var pending: Result<String, Error>?
    private var task: SFSpeechRecognitionTask?
    private var resumed = false

    func setContinuation(_ continuation: CheckedContinuation<String, Error>) {
        lock.lock()
        if let pending {
            self.pending = nil
            lock.unlock()
            resume(pending, continuation)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func setTask(_ task: SFSpeechRecognitionTask) {
        lock.lock()
        self.task = task
        let alreadyDone = resumed
        lock.unlock()
        if alreadyDone { task.cancel() }
    }

    func finish(result: String) {
        complete(result.isEmpty ? .failure(SpeechEngineError.emptyTranscript) : .success(result))
    }

    func finish(error: Error) {
        complete(.failure(error))
    }

    func cancel() {
        lock.lock()
        task?.cancel()
        lock.unlock()
        complete(.failure(SpeechEngineError.cancelled))
    }

    private func complete(_ result: Result<String, Error>) {
        lock.lock()
        if resumed {
            lock.unlock()
            return
        }
        resumed = true
        if let continuation {
            self.continuation = nil
            lock.unlock()
            resume(result, continuation)
        } else {
            pending = result
            lock.unlock()
        }
    }

    private func resume(_ result: Result<String, Error>, _ continuation: CheckedContinuation<String, Error>) {
        switch result {
        case .success(let text): continuation.resume(returning: text)
        case .failure(let error): continuation.resume(throwing: error)
        }
    }
}

// MARK: - macOS 26 and later

#if compiler(>=6.2)
@available(macOS 26.0, *)
final class AnalyzerSpeechSession: AppleSpeechSession, @unchecked Sendable {
    private let language: String
    private let lock = NSLock()
    private let collector = SpeechResultCollector()
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultTask: Task<Void, Never>?
    private var engine: AVAudioEngine?

    init(language: String) {
        self.language = language
    }

    static func installAsset(
        for transcriber: SpeechTranscriber,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
        else {
            progress?(1)
            return
        }
        let observation = Task {
            while !Task.isCancelled, !request.progress.isFinished {
                progress?(max(0, min(1, request.progress.fractionCompleted)))
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { observation.cancel() }
        try await request.downloadAndInstall()
        progress?(1)
    }

    func start(
        hints: [String],
        partial: @escaping @Sendable (String) -> Void,
        level: @escaping @Sendable (Float) -> Void
    ) async throws {
        let locale = Locale(identifier: language)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw SpeechEngineError.unsupportedLanguage
        }
        let transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        try await Self.installAsset(for: transcriber, progress: nil)

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        if !hints.isEmpty {
            context.contextualStrings[.general] = hints
        }
        try? await analyzer.setContext(context)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])

        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        let collector = self.collector
        let results = Task {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if let combined = collector.accept(text, isFinal: result.isFinal) {
                        if !result.isFinal { partial(combined) }
                    }
                }
            } catch {
                collector.fail(error)
            }
        }
        self.lock.withLock {
            self.analyzer = analyzer
            self.continuation = input
            self.resultTask = results
        }

        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hardware = inputNode.outputFormat(forBus: 0)
        let target = format ?? hardware
        let converter: AVAudioConverter? = hardware.sampleRate == target.sampleRate
            && hardware.channelCount == target.channelCount
            ? nil
            : AVAudioConverter(from: hardware, to: target)
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: hardware) { buffer, _ in
            level(SpeechAudio.level(buffer))
            guard let converter else {
                input.yield(AnalyzerInput(buffer: buffer))
                return
            }
            let capacity = AVAudioFrameCount(
                Double(buffer.frameLength) * target.sampleRate / max(1, hardware.sampleRate)
            ) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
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
            guard conversionError == nil, converted.frameLength > 0 else { return }
            input.yield(AnalyzerInput(buffer: converted))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stopAudio()
            input.finish()
            throw SpeechEngineError.audio(error.localizedDescription)
        }
        self.lock.withLock { self.engine = engine }
    }

    func finish() async throws -> String {
        stopAudio()
        let (analyzer, input, results) = lock.withLock {
            () -> (SpeechAnalyzer?, AsyncStream<AnalyzerInput>.Continuation?, Task<Void, Never>?) in
            let value = (self.analyzer, self.continuation, self.resultTask)
            self.analyzer = nil
            self.continuation = nil
            self.resultTask = nil
            return value
        }
        guard analyzer != nil || input != nil || results != nil else {
            throw SpeechEngineError.emptyTranscript
        }
        input?.finish()
        if let analyzer {
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                if collector.transcript.isEmpty { collector.fail(error) }
            }
        }
        _ = await results?.result
        if let error = collector.error, collector.transcript.isEmpty { throw error }
        let text = collector.transcript
        guard !text.isEmpty else { throw SpeechEngineError.emptyTranscript }
        return text
    }

    func cancel() {
        stopAudio()
        let (analyzer, input, results) = lock.withLock {
            () -> (SpeechAnalyzer?, AsyncStream<AnalyzerInput>.Continuation?, Task<Void, Never>?) in
            let value = (self.analyzer, self.continuation, self.resultTask)
            self.analyzer = nil
            self.continuation = nil
            self.resultTask = nil
            return value
        }
        input?.finish()
        results?.cancel()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private func stopAudio() {
        let engine = lock.withLock { () -> AVAudioEngine? in
            let value = self.engine
            self.engine = nil
            return value
        }
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
    }

    static func transcribe(
        fileURL: URL,
        language: String,
        partial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let locale = Locale(identifier: language)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw SpeechEngineError.unsupportedLanguage
        }
        let transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        try await installAsset(for: transcriber, progress: nil)
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: fileURL)
        } catch {
            throw SpeechEngineError.audio(error.localizedDescription)
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = SpeechResultCollector()
        let results = Task {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if let combined = collector.accept(text, isFinal: result.isFinal) {
                        if !result.isFinal { partial(combined) }
                    }
                }
            } catch {
                collector.fail(error)
            }
        }
        do {
            _ = try await analyzer.analyzeSequence(from: file)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            if collector.transcript.isEmpty { collector.fail(error) }
        }
        _ = await results.result
        if let error = collector.error, collector.transcript.isEmpty { throw error }
        let text = collector.transcript
        guard !text.isEmpty else { throw SpeechEngineError.emptyTranscript }
        partial(text)
        return text
    }
}
#endif
