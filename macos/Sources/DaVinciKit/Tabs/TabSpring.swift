import Foundation

/// A damped spring for one animated value.
///
/// Every step starts from the current value and velocity, so a new target
/// redirects a running animation without a jump. That is what keeps tab
/// motion interruptible: a click during a reflow simply aims elsewhere.
public struct TabSpring: Equatable, Sendable {
    public var value: CGFloat
    public var target: CGFloat
    public var velocity: CGFloat = 0

    /// Settles in roughly a quarter second with a small, visible overshoot.
    static let stiffness: CGFloat = 520
    static let damping: CGFloat = 36

    public init(_ value: CGFloat) {
        self.value = value
        self.target = value
    }

    public var isSettled: Bool {
        abs(velocity) < 0.02 && abs(target - value) < 0.02
    }

    public mutating func snap() {
        value = target
        velocity = 0
    }

    public mutating func step(_ dt: CGFloat) {
        guard !isSettled else {
            snap()
            return
        }
        // Semi-implicit Euler in small sub-steps stays stable at 30–120 Hz.
        let steps = max(1, Int((dt / (1.0 / 240.0)).rounded(.up)))
        let h = dt / CGFloat(steps)
        for _ in 0..<steps {
            let force = -Self.stiffness * (value - target) - Self.damping * velocity
            velocity += force * h
            value += velocity * h
        }
    }
}

/// The on-screen state of one tab, which may lag its laid-out frame while a
/// spring catches up. A removed tab stays here until it has faded out.
struct TabPresentation {
    var item: TabStripItem
    var x: TabSpring
    var width: TabSpring
    /// 0 is fully gone (scaled down, transparent), 1 is fully present.
    var presence: TabSpring
    var hover: TabSpring
    var isRemoving = false

    var isSettled: Bool {
        x.isSettled && width.isSettled && presence.isSettled && hover.isSettled
    }

    mutating func step(_ dt: CGFloat) {
        x.step(dt)
        width.step(dt)
        presence.step(dt)
        hover.step(dt)
        presence.value = min(max(presence.value, 0), 1.05)
        hover.value = min(max(hover.value, 0), 1)
    }

    mutating func snap() {
        x.snap()
        width.snap()
        presence.snap()
        hover.snap()
    }
}
