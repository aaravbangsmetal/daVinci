import Foundation

/// What the pacing layer wants the caller to do after a state change.
///
/// `presentNow` is the idle fast path: a frame that arrives while the display
/// link is paused must be drawn without waiting for the next vsync. When the
/// link is already running the latest state is kept behind `hasPendingFrame`
/// and drawn on the next tick, so a burst of output never builds a frame
/// queue.
public enum TerminalFrameAction: Equatable, Sendable {
    case presentNow
    case waitForDisplayLink
    case none
}

/// Decides when a terminal frame is drawn. The state machine is deliberately
/// free of AppKit and Metal so every rule is testable without a window.
///
/// The link runs only while there is work: a pending frame, an animation, or
/// the tail of a burst. Once a tick finds neither pending damage nor an
/// animation it stops, which is what makes an idle, occluded or sleeping view
/// produce zero recurring frames.
public struct TerminalFramePacer: Equatable, Sendable {
    public private(set) var isVisible: Bool
    public private(set) var isAsleep: Bool
    public private(set) var isSynchronized: Bool
    public private(set) var isAnimating: Bool
    public private(set) var isDisplayLinkRunning: Bool
    public private(set) var hasPendingFrame: Bool
    /// Increments for every `requestFrame`. A completion that carries an older
    /// generation must not clear damage that arrived while it was presenting.
    public private(set) var pendingGeneration: UInt64
    public private(set) var presentedFrames: UInt64
    public private(set) var displayLinkTicks: UInt64

    public init(
        isVisible: Bool = true,
        isAsleep: Bool = false,
        isSynchronized: Bool = false,
        isAnimating: Bool = false
    ) {
        self.isVisible = isVisible
        self.isAsleep = isAsleep
        self.isSynchronized = isSynchronized
        self.isAnimating = isAnimating
        self.isDisplayLinkRunning = false
        self.hasPendingFrame = false
        self.pendingGeneration = 0
        self.presentedFrames = 0
        self.displayLinkTicks = 0
    }

    /// True when a display pass is allowed at all. An occluded, hidden or
    /// sleeping view keeps its pending flag but never touches the GPU.
    public var canPresent: Bool {
        isVisible && !isAsleep && !isSynchronized
    }

    /// True only when the link is paused and there is no work left. This is
    /// the state that must emit no frames indefinitely.
    public var isIdle: Bool {
        canPresent && !hasPendingFrame && !isAnimating && !isDisplayLinkRunning
    }

    /// Record new damage. The first request after an idle period starts the
    /// link and asks for an immediate present; later requests during the same
    /// burst coalesce into the existing pending frame.
    public mutating func requestFrame() -> TerminalFrameAction {
        hasPendingFrame = true
        pendingGeneration &+= 1
        guard canPresent else {
            isDisplayLinkRunning = false
            return .none
        }
        guard !isDisplayLinkRunning else { return .waitForDisplayLink }
        isDisplayLinkRunning = true
        return .presentNow
    }

    /// The display link fired. An empty tick stops the link, which bounds the
    /// tail of a burst to one extra tick after the last present.
    public mutating func displayLinkFired() -> TerminalFrameAction {
        displayLinkTicks &+= 1
        guard isDisplayLinkRunning else { return .none }
        guard canPresent else {
            isDisplayLinkRunning = false
            return .none
        }
        if hasPendingFrame || isAnimating {
            return .presentNow
        }
        isDisplayLinkRunning = false
        return .none
    }

    /// Finish a successful present. `generation` is the value observed before
    /// drawing; newer damage keeps the pending flag set so the next tick draws
    /// the latest state instead of losing it.
    public mutating func didPresent(consuming generation: UInt64) {
        presentedFrames &+= 1
        if generation == pendingGeneration {
            hasPendingFrame = false
        }
    }

    /// A present could not happen, for example because no drawable was free.
    /// The pending frame stays set and the next tick retries it.
    public mutating func didSkipPresent() {
        // The pending flag intentionally survives.
    }

    public mutating func setVisible(_ visible: Bool) -> TerminalFrameAction {
        guard isVisible != visible else { return .none }
        isVisible = visible
        return activityChanged()
    }

    public mutating func setAsleep(_ asleep: Bool) -> TerminalFrameAction {
        guard isAsleep != asleep else { return .none }
        isAsleep = asleep
        return activityChanged()
    }

    public mutating func setSynchronized(_ synchronized: Bool) -> TerminalFrameAction {
        guard isSynchronized != synchronized else { return .none }
        isSynchronized = synchronized
        return activityChanged()
    }

    public mutating func setAnimating(_ animating: Bool) -> TerminalFrameAction {
        guard isAnimating != animating else { return .none }
        isAnimating = animating
        if !canPresent {
            isDisplayLinkRunning = false
            return .none
        }
        if animating {
            guard !isDisplayLinkRunning else { return .waitForDisplayLink }
            isDisplayLinkRunning = true
            return .presentNow
        }
        // Disabling the last animation does not draw once more. The link is
        // released now if nothing else needs it, otherwise the next empty tick
        // stops it.
        if !hasPendingFrame {
            isDisplayLinkRunning = false
        }
        return .none
    }

    /// Shared resume rule: becoming drawable again presents any damage at
    /// once instead of waiting for the next tick.
    private mutating func activityChanged() -> TerminalFrameAction {
        guard canPresent else {
            isDisplayLinkRunning = false
            return .none
        }
        guard hasPendingFrame || isAnimating else { return .none }
        guard !isDisplayLinkRunning else { return .waitForDisplayLink }
        isDisplayLinkRunning = true
        return .presentNow
    }
}

/// The seam to a real vsync source. Tests and the benchmark substitute their
/// own link so pacing can be exercised without a window or display.
@MainActor
public protocol TerminalDisplayLink: AnyObject {
    var isRunning: Bool { get }
    func start()
    func stop()
    /// Release any run-loop or display resources. The default only stops the
    /// link; a real display link also invalidates so it cannot hold a target.
    func invalidate()
}

public extension TerminalDisplayLink {
    func invalidate() {
        stop()
    }
}

/// Drives a `TerminalFramePacer` from a display link and a present closure.
/// The closure returns `false` when it could not present (for example no
/// drawable was free); the pending frame then survives to the next tick.
@MainActor
public final class TerminalPacingDriver {
    public typealias Present = @MainActor () -> Bool

    public private(set) var pacer: TerminalFramePacer
    public private(set) var presentAttempts: UInt64 = 0
    public private(set) var presentSuccesses: UInt64 = 0
    public private(set) var presentSkips: UInt64 = 0

    private let link: any TerminalDisplayLink
    private let present: Present

    public init(
        link: any TerminalDisplayLink,
        pacer: TerminalFramePacer = TerminalFramePacer(),
        present: @escaping Present
    ) {
        self.link = link
        self.pacer = pacer
        self.present = present
        syncLink()
    }

    public var isDisplayLinkRunning: Bool { link.isRunning }

    @discardableResult
    public func requestFrame() -> TerminalFrameAction {
        let action = pacer.requestFrame()
        apply(action)
        return action
    }

    @discardableResult
    public func displayLinkFired() -> TerminalFrameAction {
        let action = pacer.displayLinkFired()
        apply(action)
        return action
    }

    @discardableResult
    public func setVisible(_ visible: Bool) -> TerminalFrameAction {
        let action = pacer.setVisible(visible)
        apply(action)
        return action
    }

    @discardableResult
    public func setAsleep(_ asleep: Bool) -> TerminalFrameAction {
        let action = pacer.setAsleep(asleep)
        apply(action)
        return action
    }

    @discardableResult
    public func setSynchronized(_ synchronized: Bool) -> TerminalFrameAction {
        let action = pacer.setSynchronized(synchronized)
        apply(action)
        return action
    }

    @discardableResult
    public func setAnimating(_ animating: Bool) -> TerminalFrameAction {
        let action = pacer.setAnimating(animating)
        apply(action)
        return action
    }

    private func apply(_ action: TerminalFrameAction) {
        switch action {
        case .presentNow:
            presentNow()
        case .waitForDisplayLink:
            break
        case .none:
            break
        }
        syncLink()
    }

    private func presentNow() {
        let generation = pacer.pendingGeneration
        presentAttempts &+= 1
        if present() {
            presentSuccesses &+= 1
            pacer.didPresent(consuming: generation)
        } else {
            presentSkips &+= 1
            pacer.didSkipPresent()
        }
    }

    /// After a present the pacer deliberately keeps the link alive for one
    /// more tick so trailing damage in the same refresh is coalesced. The
    /// empty tick then stops it.
    private func syncLink() {
        if pacer.isDisplayLinkRunning {
            if !link.isRunning { link.start() }
        } else if link.isRunning {
            link.stop()
        }
    }
}
