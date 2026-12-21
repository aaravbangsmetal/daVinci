import CoreGraphics
import Foundation
import os

/// One changed frame ready for the model: JPEG bytes, sequence, time, the
/// changed rect in frame pixels and the pixel-to-point mapping.
public struct MacFrame: Equatable, Sendable {
    public let sequence: UInt64
    public let timestamp: TimeInterval
    public let imageData: Data
    public let pixelSize: CGSize
    public let changedRect: CGRect
    public let mapping: MacFrameMapping

    public init(
        sequence: UInt64,
        timestamp: TimeInterval,
        imageData: Data,
        pixelSize: CGSize,
        changedRect: CGRect,
        mapping: MacFrameMapping
    ) {
        self.sequence = sequence
        self.timestamp = timestamp
        self.imageData = imageData
        self.pixelSize = pixelSize
        self.changedRect = changedRect
        self.mapping = mapping
    }
}

/// Holds the newest changed frame and lets callers wait for the next one.
public final class MacFrameSource: @unchecked Sendable {
    public static let shared = MacFrameSource()

    private struct State {
        var latest: MacFrame?
        var waiters: [UUID: CheckedContinuation<MacFrame?, Never>] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func publish(_ frame: MacFrame) {
        let waiters: [CheckedContinuation<MacFrame?, Never>] = lock.withLock { state in
            if let latest = state.latest, frame.sequence <= latest.sequence {
                return []
            }
            state.latest = frame
            let pending = Array(state.waiters.values)
            state.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume(returning: frame)
        }
    }

    public var latestFrame: MacFrame? {
        lock.withLock { $0.latest }
    }

    public func reset() {
        let waiters: [CheckedContinuation<MacFrame?, Never>] = lock.withLock { state in
            state.latest = nil
            let pending = Array(state.waiters.values)
            state.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
    }

    /// Returns the newest frame newer than `sequence`, or waits for the next
    /// changed frame up to `timeout`.
    public func latestCaptured(after sequence: UInt64?, timeout: Duration) async -> MacFrame? {
        if let immediate = immediateLatest(after: sequence) {
            return immediate
        }
        return await withTaskGroup(of: MacFrame?.self) { group in
            group.addTask { await self.waitForNext(after: sequence) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func immediateLatest(after sequence: UInt64?) -> MacFrame? {
        lock.withLock { state in
            guard let latest = state.latest else { return nil }
            guard let sequence else { return latest }
            return latest.sequence > sequence ? latest : nil
        }
    }

    private func waitForNext(after sequence: UInt64?) async -> MacFrame? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<MacFrame?, Never>) in
                let resolution: (frame: MacFrame?, cancelled: Bool) = lock.withLock { state in
                    if Task.isCancelled { return (nil, true) }
                    if let latest = state.latest {
                        if sequence == nil || latest.sequence > sequence! {
                            return (latest, false)
                        }
                    }
                    state.waiters[id] = continuation
                    return (nil, false)
                }
                if resolution.cancelled {
                    continuation.resume(returning: nil)
                } else if let frame = resolution.frame {
                    continuation.resume(returning: frame)
                }
            }
        } onCancel: {
            let waiter = lock.withLock { $0.waiters.removeValue(forKey: id) }
            waiter?.resume(returning: nil)
        }
    }
}

extension MacFrameSource: FrameSource {
    /// The skeleton's `FrameSource` face over the same change-gated stream.
    public func latest(after seq: UInt64?, timeout: Duration) async -> Frame? {
        guard let frame = await latestCaptured(after: seq, timeout: timeout) else { return nil }
        return Frame(
            sequence: frame.sequence,
            timestamp: Date(timeIntervalSince1970: frame.timestamp),
            data: frame.imageData,
            pixelSize: frame.pixelSize,
            changedRect: frame.changedRect,
            mapping: frame.mapping.screenMapping,
            appName: nil
        )
    }
}
