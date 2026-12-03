import AppKit
import QuartzCore

/// The production vsync source. `NSView.displayLink` ties the callback to the
/// display that currently shows the view, so a window moved between displays
/// keeps its cadence. The link is created once and paused rather than
/// invalidated, so waking from idle does not rebuild it.
@MainActor
public final class ViewDisplayLink: TerminalDisplayLink {
    private let link: CADisplayLink
    private let target: DisplayLinkTarget
    private var added = false

    public init(view: NSView, handler: @escaping @MainActor () -> Void) {
        let target = DisplayLinkTarget(handler: handler)
        self.target = target
        self.link = view.displayLink(target: target, selector: #selector(DisplayLinkTarget.fire(_:)))
    }

    public var isRunning: Bool {
        added && !link.isPaused
    }

    public func start() {
        guard !isRunning else { return }
        if !added {
            link.add(to: .main, forMode: .common)
            added = true
        }
        link.isPaused = false
    }

    public func stop() {
        guard link.isPaused == false else { return }
        link.isPaused = true
    }

    /// Stop and release the target. Call when the hosting view goes away.
    public func invalidate() {
        link.invalidate()
        added = false
    }
}

/// CADisplayLink retains its target, so the target must not retain the link.
/// It only forwards the tick; the owning link keeps the strong reference.
@MainActor
private final class DisplayLinkTarget: NSObject {
    private let handler: @MainActor () -> Void

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    @objc func fire(_ link: CADisplayLink) {
        handler()
    }
}

/// A run-loop timer that stands in for a display link in tests and in the
/// benchmark, where a virtual 120 Hz clock is needed on a 60 Hz panel.
/// Production drawing uses `ViewDisplayLink`.
@MainActor
public final class TimerDisplayLink: TerminalDisplayLink {
    private let interval: TimeInterval
    private let target: TimerTarget
    private var timer: Timer?

    public init(interval: TimeInterval, handler: @escaping @MainActor () -> Void) {
        self.interval = max(1.0 / 240.0, interval)
        self.target = TimerTarget(handler: handler)
    }

    public var isRunning: Bool { timer != nil }

    public func start() {
        guard timer == nil else { return }
        let timer = Timer(
            timeInterval: interval,
            target: target,
            selector: #selector(TimerTarget.fire(_:)),
            userInfo: nil,
            repeats: true
        )
        timer.tolerance = min(interval * 0.05, 0.001)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }
}

@MainActor
private final class TimerTarget: NSObject {
    private let handler: @MainActor () -> Void

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    @objc func fire(_ timer: Timer) {
        handler()
    }
}
