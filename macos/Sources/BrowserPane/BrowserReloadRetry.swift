import Foundation

/// Exponential backoff for a loopback page whose server is temporarily down.
///
/// Retrying is deliberately bounded: a stopped development server comes back
/// in seconds, and a pane must not keep a hot loop going for a URL that stays
/// unreachable. The delay is capped so the cost stays low while the pane is
/// visible.
public struct BrowserReloadPolicy: Equatable, Sendable {
    public static let standard = BrowserReloadPolicy()

    public let initialDelay: TimeInterval
    public let maximumDelay: TimeInterval
    public let multiplier: Double

    public init(
        initialDelay: TimeInterval = 0.5,
        maximumDelay: TimeInterval = 15,
        multiplier: Double = 2
    ) {
        self.initialDelay = max(0, initialDelay)
        self.maximumDelay = max(self.initialDelay, maximumDelay)
        self.multiplier = max(1, multiplier)
    }

    /// Delay before retry number `attempt`, counted from zero.
    public func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return initialDelay }
        var delay = initialDelay
        for _ in 0..<attempt {
            delay *= multiplier
            if delay >= maximumDelay {
                return maximumDelay
            }
        }
        return min(delay, maximumDelay)
    }
}

/// A cancellable one-shot timer for retrying a loopback load.
@MainActor
public protocol BrowserReloadTimer: AnyObject {
    func cancel()
}

/// Schedules delayed retries. The controller takes this as a seam so the app
/// test runner can fire retries deterministically instead of waiting on the
/// wall clock.
@MainActor
public protocol BrowserReloadScheduling: AnyObject {
    @discardableResult
    func schedule(
        after delay: TimeInterval,
        fire: @escaping @MainActor () -> Void
    ) -> BrowserReloadTimer
}

/// The production scheduler: one main-run-loop timer per pending retry.
@MainActor
public final class RunLoopReloadScheduler: BrowserReloadScheduling {
    public init() {}

    @discardableResult
    public func schedule(
        after delay: TimeInterval,
        fire: @escaping @MainActor () -> Void
    ) -> BrowserReloadTimer {
        RunLoopReloadTimer(delay: delay, fire: fire)
    }
}

@MainActor
private final class RunLoopReloadTimer: BrowserReloadTimer {
    private var timer: Timer?

    init(delay: TimeInterval, fire: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: max(0, delay), repeats: false) { _ in
            MainActor.assumeIsolated {
                fire()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}
