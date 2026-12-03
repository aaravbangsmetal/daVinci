import AppKit

/// The two macOS accessibility display settings a terminal must honor.
///
/// Reduced motion stops smooth scrolling and other eased movement; increased
/// contrast raises terminal foreground/background separation. Reading them
/// through one value keeps the pure models testable and the app observing a
/// single change notification.
public struct AccessibilityDisplayOptions: Equatable, Sendable {
    public var reduceMotion: Bool
    public var increaseContrast: Bool

    public init(reduceMotion: Bool = false, increaseContrast: Bool = false) {
        self.reduceMotion = reduceMotion
        self.increaseContrast = increaseContrast
    }

    public static let standard = AccessibilityDisplayOptions()

    @MainActor
    public static var current: AccessibilityDisplayOptions {
        AccessibilityDisplayOptions(
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }
}

public enum AccessibilityMotion {
    /// Extra easing is decorative, so it is removed entirely, not shortened.
    public static func duration(
        _ base: TimeInterval,
        options: AccessibilityDisplayOptions
    ) -> TimeInterval {
        guard !options.reduceMotion else { return 0 }
        return max(0, base)
    }
}

/// A straight sRGB colour used to prove and apply increased contrast without
/// dragging palette types into the model. Components are clamped on init.
public struct AccessibleColor: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.alpha = Self.clamp(alpha)
    }

    public static let black = AccessibleColor(red: 0, green: 0, blue: 0)
    public static let white = AccessibleColor(red: 1, green: 1, blue: 1)

    /// WCAG relative luminance. Alpha is ignored; terminal draws these colours
    /// over an opaque background.
    public var relativeLuminance: Double {
        0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
    }

    public func contrastRatio(with other: AccessibleColor) -> Double {
        let first = max(relativeLuminance, other.relativeLuminance)
        let second = min(relativeLuminance, other.relativeLuminance)
        return (first + 0.05) / (second + 0.05)
    }

    /// Moves this colour toward black or white, whichever is farther from the
    /// background, until the minimum contrast ratio is met. An already legible
    /// colour is returned unchanged so increased contrast never tints text.
    public func enhanced(
        against background: AccessibleColor,
        minimumRatio: Double = 7
    ) -> AccessibleColor {
        guard contrastRatio(with: background) < minimumRatio else { return self }
        let target: AccessibleColor
        if background.relativeLuminance > 0.5 {
            target = AccessibleColor(red: 0, green: 0, blue: 0, alpha: alpha)
        } else {
            target = AccessibleColor(red: 1, green: 1, blue: 1, alpha: alpha)
        }
        guard target.contrastRatio(with: background) >= minimumRatio else {
            return target.contrastRatio(with: background) > contrastRatio(with: background)
                ? target
                : self
        }

        var low = 0.0
        var high = 1.0
        var best = target
        for _ in 0..<24 {
            let amount = (low + high) / 2
            let candidate = blended(toward: target, amount: amount)
            if candidate.contrastRatio(with: background) >= minimumRatio {
                best = candidate
                high = amount
            } else {
                low = amount
            }
        }
        return best
    }

    private func blended(toward target: AccessibleColor, amount: Double) -> AccessibleColor {
        AccessibleColor(
            red: red + (target.red - red) * amount,
            green: green + (target.green - green) * amount,
            blue: blue + (target.blue - blue) * amount,
            alpha: alpha
        )
    }

    private static func linear(_ component: Double) -> Double {
        component <= 0.04045
            ? component / 12.92
            : pow((component + 0.055) / 1.055, 2.4)
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

/// Watches the system display-options notification. An app creates one of
/// these on the main thread for the life of its window controller.
@MainActor
public final class AccessibilityDisplayObserver {
    public private(set) var options: AccessibilityDisplayOptions
    public var onChange: ((AccessibilityDisplayOptions) -> Void)?

    // The observer token is only touched on the main actor; it is marked
    // nonisolated so `deinit`, which Swift 6 runs off the main actor, can
    // unregister it. Reaching `NotificationCenter` from deinit is safe because
    // removing an observer does not touch `self`'s isolated state.
    nonisolated(unsafe) private let center: NotificationCenter
    nonisolated(unsafe) private var token: NSObjectProtocol?

    public init(center: NotificationCenter = .default) {
        self.center = center
        self.options = .current
    }

    deinit {
        if let token {
            center.removeObserver(token)
        }
    }

    public func start() {
        guard token == nil else { return }
        token = center.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    public func stop() {
        if let token {
            center.removeObserver(token)
        }
        token = nil
    }

    /// Re-read the system values and notify. Public so tests can drive the
    /// same path without posting a process-wide notification.
    public func refresh() {
        let next = AccessibilityDisplayOptions.current
        guard next != options else { return }
        options = next
        onChange?(next)
    }
}
