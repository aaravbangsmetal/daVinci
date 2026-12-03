import Foundation

/// Bounded page zoom shared by the pane controls and the workspace commands.
///
/// Keeping the arithmetic here means the buttons, menu commands and restored
/// panes all clamp to the same range and step.
public enum BrowserZoom {
    public static let minimum: Double = 0.5
    public static let maximum: Double = 3.0
    public static let step: Double = 1.25

    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, minimum), maximum)
    }

    public static func increased(_ value: Double) -> Double {
        clamped(value * step)
    }

    public static func decreased(_ value: Double) -> Double {
        clamped(value / step)
    }

    public static func percent(_ value: Double) -> Int {
        Int((clamped(value) * 100).rounded())
    }
}
