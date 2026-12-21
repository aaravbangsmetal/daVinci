import CoreGraphics
import Foundation

/// The one live Ask session: follows `ask.live.*`, connects the chosen
/// realtime provider, streams the microphone and changed frames, runs tool
/// calls through `LiveStepPipeline`, and tears it all down on barge-in, a
/// dropped socket, or turning Live off.
@MainActor
public final class LiveModeController {
    public static let shared = LiveModeController()

    /// Reconnect pace after a dropped socket, so a flapping network cannot
    /// spin the controller.
    public static let reconnectDelay: Duration = .seconds(1)

    public private(set) var state: LiveModeState = .off
    public private(set) var settings = LiveSettings()
    public var onStateChange: ((LiveModeState) -> Void)?

    private var generation: UInt64 = 0
    private var settingsVersion: UInt64 = 0
    private var provider: (any LiveRealtimeProvider)?
    private var pipeline: LiveStepPipeline?
    private var streamTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var microphone: LiveMicrophone?
    private var framePump: LiveFramePump?
    private var capture: MacCaptureStream?
    private var stopToken: UUID?
    private var talkMonitor: LiveTalkKeyMonitor?
    private var driveEnabled = false
    private let talking = LiveTalkingState()

    public init() {}

    public func apply(_ config: AppConfig) {
        driveEnabled = config.ask.wholeMac == .drive
        apply(LiveSettings(config: config))
    }

    public func apply(_ next: LiveSettings) {
        settingsVersion &+= 1
        let previous = settings
        settings = next
        if let pipeline {
            pipeline.configure(
                context: GateContext(driveEnabled: driveEnabled),
                mapping: pipeline.mapping
            )
        }
        guard next.enabled else {
            teardown()
            setState(.off)
            return
        }
        guard let kind = next.provider else {
            teardown()
            setState(.needsProvider)
            return
        }
        guard !next.model.isEmpty else {
            teardown()
            setState(.needsModel)
            return
        }
        if provider != nil,
           previous.provider == kind,
           previous.model == next.model,
           previous.talkKey == next.talkKey
        {
            return
        }
        teardown()
        restart(kind: kind, model: next.model, talkKey: next.talkKey)
    }

    /// The talk key or Esc twice interrupts the model turn and clears every
    /// queued step.
    public func bargeIn() {
        pipeline?.bargeIn()
        if let provider {
            Task { await provider.stop() }
        }
    }

    public func stop() {
        settingsVersion &+= 1
        settings = LiveSettings()
        teardown()
        setState(.off)
    }

    // MARK: Session lifecycle

    private func restart(kind: LiveProviderKind, model: String, talkKey: String) {
        generation &+= 1
        let currentGeneration = generation
        setState(.connecting)
        guard let key = LiveKeyStore.key(for: kind), !key.isEmpty else {
            setState(.needsKey)
            return
        }
        let next: any LiveRealtimeProvider
        do {
            switch kind {
            case .openAI:
                next = try OpenAIRealtimeProvider(apiKey: key, model: model)
            case .gemini:
                next = try GeminiLiveProvider(apiKey: key, model: model)
            }
        } catch {
            setState(.failed(Self.describe(error)))
            return
        }
        start(provider: next, talkKey: talkKey, generation: currentGeneration)
    }

    private func start(
        provider: any LiveRealtimeProvider,
        talkKey: String,
        generation currentGeneration: UInt64
    ) {
        self.provider = provider
        let pipeline = LiveStepPipeline(
            executor: MacHands.executor,
            surfaces: AskSurfaceRegistry.current,
            companion: AnswersAndMarksController.shared.companion
        )
        pipeline.configure(context: GateContext(driveEnabled: driveEnabled))
        self.pipeline = pipeline

        provider.events.onTranscript { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.pipeline?.caption(text)
            }
        }
        provider.events.onSpeechStarted { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.handleServerInterrupt()
            }
        }
        provider.events.onInterrupted { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.handleServerInterrupt()
            }
        }
        provider.events.onDropped { [weak self] reason in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.handleDrop(reason: reason)
            }
        }

        streamTask = Task { @MainActor [weak self, provider] in
            let stream = provider.stream(BrainTurn(request: ""))
            do {
                for try await line in stream {
                    guard !Task.isCancelled else { return }
                    guard let self, self.generation == currentGeneration else { return }
                    self.pipeline?.enqueue(line: line)
                }
                guard let self, self.generation == currentGeneration else { return }
                self.handleDrop(reason: "the realtime connection closed")
            } catch {
                guard let self, self.generation == currentGeneration else { return }
                self.handleDrop(reason: Self.describe(error))
            }
        }

        startMicrophone(provider: provider)
        startFrames(provider: provider)
        startCapture()

        MacStopCenter.shared.start()
        stopToken = StopSwitch.shared.addHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.bargeIn()
            }
        }
        talkMonitor = LiveTalkKeyMonitor(
            talkKey: talkKey,
            onPress: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.talkKeyDown()
                }
            },
            onRelease: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.talkKeyUp()
                }
            }
        )
        setState(.live)
    }

    private func startMicrophone(provider: any LiveRealtimeProvider) {
        let mic = LiveMicrophone()
        microphone = mic
        let rate = Double(provider.audioSampleRate)
        let talking = self.talking
        Task { @MainActor [weak self] in
            do {
                try await mic.start(sampleRate: rate) { [provider, talking] chunk in
                    talking.setAudible(chunk.contains { $0 != 0 })
                    Task {
                        await provider.appendAudio(chunk)
                    }
                }
            } catch {
                guard let self, self.provider != nil else { return }
                self.setState(.failed("Microphone unavailable: \(Self.describe(error))"))
            }
        }
    }

    private func startFrames(provider: any LiveRealtimeProvider) {
        let talking = self.talking
        let pump = LiveFramePump(
            source: MacHands.frames,
            provider: provider,
            isTalking: { talking.isTalking }
        )
        framePump = pump
        pump.start()
    }

    private func startCapture() {
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        guard CGPreflightScreenCaptureAccess() else { return }
        let stream = MacCaptureStream(source: MacHands.frames)
        capture = stream
        Task.detached {
            try? await stream.start(mode: .wholeDisplay)
        }
    }

    private func talkKeyDown() {
        bargeIn()
        talking.setExplicit(true)
    }

    private func talkKeyUp() {
        talking.setExplicit(false)
        if let provider {
            Task { await provider.endAudio() }
        }
    }

    private func handleServerInterrupt() {
        pipeline?.bargeIn()
    }

    private func handleDrop(reason: String) {
        guard settings.enabled, provider != nil else { return }
        let kind = settings.provider
        let model = settings.model
        let talkKey = settings.talkKey
        let version = settingsVersion
        setState(.failed(reason))
        teardown()
        guard let kind else { return }
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.reconnectDelay)
            guard !Task.isCancelled, let self,
                  self.settings.enabled,
                  self.settings.provider == kind,
                  self.settings.model == model,
                  self.settingsVersion == version
            else { return }
            self.restart(kind: kind, model: model, talkKey: talkKey)
        }
    }

    private func teardown() {
        generation &+= 1
        streamTask?.cancel()
        streamTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        framePump?.stop()
        framePump = nil
        microphone?.stop()
        microphone = nil
        let captureStream = capture
        capture = nil
        if let captureStream {
            Task.detached { await captureStream.stop() }
        }
        talkMonitor?.stop()
        talkMonitor = nil
        if let stopToken {
            StopSwitch.shared.removeHandler(stopToken)
            self.stopToken = nil
        }
        talking.setExplicit(false)
        talking.setAudible(false)
        let old = provider
        provider = nil
        pipeline = nil
        if let old {
            Task.detached { await old.close() }
        }
    }

    private func setState(_ next: LiveModeState) {
        state = next
        onStateChange?(next)
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? LiveProviderError {
            switch error {
            case .missingKey: return "Add an API key in Settings."
            case .missingModel: return "Choose a model in Settings."
            case .invalidURL: return "The provider address is not valid."
            case .unauthorized: return "The provider rejected the API key."
            case .dropped: return "The realtime connection closed."
            case .cancelled: return "The turn was cancelled."
            case .protocolError(let message): return message
            case .modelError(let message): return message
            case .transport(let message): return message
            }
        }
        if let error = error as? LiveMicrophoneError {
            switch error {
            case .permissionDenied: return "Allow the microphone in System Settings."
            case .noInput: return "No microphone is available."
            case .converter: return "The microphone format is not supported."
            }
        }
        return "Live mode could not start."
    }
}

/// The talking flag is read from the frame pump's off-main loop and written on
/// the main actor and the audio thread.
private final class LiveTalkingState: @unchecked Sendable {
    private let lock = NSLock()
    private var explicit = false
    private var audible = false

    var isTalking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return explicit || audible
    }

    func setExplicit(_ value: Bool) {
        lock.lock()
        explicit = value
        lock.unlock()
    }

    func setAudible(_ value: Bool) {
        lock.lock()
        audible = value
        lock.unlock()
    }
}
