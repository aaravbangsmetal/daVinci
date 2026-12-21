import Foundation
import os

/// The one place a stop is delivered. `trip()` lifts every held key and mouse
/// button and tells every listener (a running Ask/Whole-Mac session cancels
/// its steps) right away.
public final class MacStopCenter: @unchecked Sendable {
    public static let shared = MacStopCenter()

    private struct State {
        var trips = 0
        var lastReason: MacStopReason?
        var handlers: [UUID: @Sendable (MacStopReason) -> Void] = [:]
        var releasers: [UUID: @Sendable () -> Void] = [:]
        var started = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Installs the stop watcher and the release-everything handler once.
    public func start() {
        let first = lock.withLock { state -> Bool in
            guard !state.started else { return false }
            state.started = true
            return true
        }
        guard first else { return }
        addReleaser { MacEventPoster.shared.releaseAll() }
        MacStopWatcher.shared.setHandler { reason in
            MacStopCenter.shared.trip(reason)
        }
        _ = MacStopWatcher.shared.start()
    }

    @discardableResult
    public func addHandler(_ handler: @escaping @Sendable (MacStopReason) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { $0.handlers[id] = handler }
        return id
    }

    public func removeHandler(_ id: UUID) {
        lock.withLock { _ = $0.handlers.removeValue(forKey: id) }
    }

    @discardableResult
    public func addReleaser(_ releaser: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { $0.releasers[id] = releaser }
        return id
    }

    public func removeReleaser(_ id: UUID) {
        lock.withLock { _ = $0.releasers.removeValue(forKey: id) }
    }

    @discardableResult
    public func trip(_ reason: MacStopReason = .escapeTwice) -> Bool {
        let (handlers, releasers) = lock.withLock { state -> ([@Sendable (MacStopReason) -> Void], [@Sendable () -> Void]) in
            state.trips += 1
            state.lastReason = reason
            return (Array(state.handlers.values), Array(state.releasers.values))
        }
        for release in releasers { release() }
        for handler in handlers { handler(reason) }
        return true
    }

    public var tripCount: Int {
        lock.withLock { $0.trips }
    }

    public var lastReason: MacStopReason? {
        lock.withLock { $0.lastReason }
    }
}
