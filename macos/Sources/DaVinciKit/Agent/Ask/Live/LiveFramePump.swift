import Foundation

/// Sends at most one changed frame a second while the person is talking.
/// `FrameSource.latest(after:)` already waits for a changed frame; this gate
/// holds the one-per-second pace and stops entirely when the person is quiet.
public final class LiveFramePump: @unchecked Sendable {
    public static let minimumInterval: TimeInterval = 1
    public static let pollInterval: Duration = .milliseconds(100)
    public static let frameTimeout: Duration = .milliseconds(250)

    private let source: any FrameSource
    private let provider: any LiveRealtimeProvider
    private let isTalking: @Sendable () -> Bool
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    public init(
        source: any FrameSource,
        provider: any LiveRealtimeProvider,
        isTalking: @escaping @Sendable () -> Bool,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.source = source
        self.provider = provider
        self.isTalking = isTalking
        self.clock = clock
    }

    /// True when a frame with `sequence` should go now: the person is talking,
    /// the frame is newer than the last one sent, and a second has passed.
    public static func shouldSend(
        sequence: UInt64,
        lastSequence: UInt64?,
        lastSentAt: Date?,
        now: Date,
        isTalking: Bool,
        minimumInterval: TimeInterval = LiveFramePump.minimumInterval
    ) -> Bool {
        guard isTalking else { return false }
        if let lastSequence, sequence <= lastSequence { return false }
        if let lastSentAt, now.timeIntervalSince(lastSentAt) < minimumInterval { return false }
        return true
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard task == nil else { return }
        let source = self.source
        let provider = self.provider
        let isTalking = self.isTalking
        let clock = self.clock
        task = Task {
            var lastSequence: UInt64?
            var lastSent: Date?
            while !Task.isCancelled {
                guard isTalking() else {
                    try? await Task.sleep(for: Self.pollInterval)
                    continue
                }
                guard let frame = await source.latest(after: lastSequence, timeout: Self.frameTimeout) else {
                    continue
                }
                let now = clock()
                guard Self.shouldSend(
                    sequence: frame.sequence,
                    lastSequence: lastSequence,
                    lastSentAt: lastSent,
                    now: now,
                    isTalking: isTalking()
                ) else { continue }
                await provider.appendFrame(frame)
                lastSequence = frame.sequence
                lastSent = now
            }
        }
    }

    public func stop() {
        lock.lock()
        let current = task
        task = nil
        lock.unlock()
        current?.cancel()
    }
}
