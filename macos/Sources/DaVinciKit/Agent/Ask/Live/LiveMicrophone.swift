import AVFoundation
import Foundation

public enum LiveMicrophoneError: Error, Equatable, Sendable {
    case permissionDenied
    case noInput
    case converter
}

/// Captures the microphone while Live mode is on and hands the provider mono
/// PCM16 chunks at the rate it expects. The tap runs on the audio thread; no
/// work happens on the main thread.
public final class LiveMicrophone: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var running = false
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var onChunk: (@Sendable (Data) -> Void)?

    public init() {}

    public func start(
        sampleRate: Double,
        onChunk: @escaping @Sendable (Data) -> Void
    ) async throws {
        guard await Self.requestPermission() else { throw LiveMicrophoneError.permissionDenied }
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ) else { throw LiveMicrophoneError.converter }
        try startEngine(target: target, onChunk: onChunk)
    }

    private static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    private func startEngine(
        target: AVAudioFormat,
        onChunk: @escaping @Sendable (Data) -> Void
    ) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw LiveMicrophoneError.noInput
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: target) else {
            throw LiveMicrophoneError.converter
        }
        lock.lock()
        self.converter = converter
        self.targetFormat = target
        self.onChunk = onChunk
        lock.unlock()
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1_024, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
        lock.lock()
        running = true
        lock.unlock()
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let converter = self.converter
        let target = self.targetFormat
        let handler = self.onChunk
        lock.unlock()
        guard let converter, let target, let handler else { return }
        let inputRate = max(buffer.format.sampleRate, 1)
        let ratio = target.sampleRate / inputRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var conversionError: NSError?
        var consumed = false
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil,
              output.frameLength > 0,
              let samples = output.int16ChannelData?[0]
        else { return }
        let data = Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
        handler(data)
    }

    public func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        onChunk = nil
        lock.unlock()
        guard wasRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    deinit {
        stop()
    }
}
