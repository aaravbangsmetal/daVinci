import Foundation

/// A 128-bit model ID. The daemon assigns random 128-bit IDs to windows, tabs,
/// splits and panes; the app keeps exactly those bytes so a mirror can key its
/// nodes without parsing or inventing a second identity.
public struct WorkspaceID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public var high: UInt64
    public var low: UInt64

    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    /// Accepts exactly 32 hexadecimal digits, as the wire format uses.
    public init?(_ hex: String) {
        guard hex.count == 32 else { return nil }
        let middle = hex.index(hex.startIndex, offsetBy: 16)
        guard
            let high = UInt64(hex[hex.startIndex..<middle], radix: 16),
            let low = UInt64(hex[middle...], radix: 16)
        else { return nil }
        self.high = high
        self.low = low
    }

    public static func random(using generator: inout some RandomNumberGenerator) -> WorkspaceID {
        WorkspaceID(high: generator.next(), low: generator.next())
    }

    public static func random() -> WorkspaceID {
        var generator = SystemRandomNumberGenerator()
        return random(using: &generator)
    }

    public var description: String {
        Self.hex(high) + Self.hex(low)
    }

    /// A short prefix suitable for labels. It is never used as an identity.
    public var shortPrefix: String {
        String(description.prefix(8))
    }

    public static func < (lhs: WorkspaceID, rhs: WorkspaceID) -> Bool {
        (lhs.high, lhs.low) < (rhs.high, rhs.low)
    }

    private static func hex(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }
}

/// Bounds shared with the daemon's P4.2 model. They are repeated here because
/// the app does not import the Zig model; change both only with a measurement.
public enum WorkspaceLimits {
    public static let maxSplitDepth = 32
    public static let minRatio = 0.05
    public static let maxRatio = 0.95
    public static let maxPanes = 256
    public static let minColumns = 2
    public static let maxColumns = 2_000
    public static let minRows = 1
    public static let maxRows = 1_000
}

public enum WorkspaceAxis: String, Equatable, Sendable {
    /// Side by side; the first child is on the left.
    case horizontal
    /// Stacked; the first child is on top.
    case vertical
}

public enum WorkspaceDirection: String, CaseIterable, Equatable, Sendable {
    case left
    case right
    case up
    case down

    public var axis: WorkspaceAxis {
        switch self {
        case .left, .right: .horizontal
        case .up, .down: .vertical
        }
    }

    /// True when a newly split pane becomes the split's first child.
    public var newIsFirst: Bool {
        self == .left || self == .up
    }
}

public enum WorkspacePaneKind: String, Equatable, Sendable {
    case terminal
    case browser
    case screen
}

public enum WorkspaceError: Error, Equatable, Sendable {
    case unknownPane
    case unknownSplit
    case duplicatePane
    case lastPane
    case splitTooDeep
    case tooManyPanes
    case invalidRatio
    case invalidFocus
}

/// A user intent that the app should apply through the daemon. The view keeps
/// a local mirror for drawing, but the daemon model is still authoritative.
public enum WorkspaceAction: Equatable, Sendable {
    case split(
        pane: WorkspaceID,
        direction: WorkspaceDirection,
        newPane: WorkspaceID,
        split: WorkspaceID,
        kind: WorkspacePaneKind
    )
    case close(pane: WorkspaceID)
    case focus(pane: WorkspaceID)
    case focusDirection(WorkspaceDirection)
    case setRatio(split: WorkspaceID, ratio: Double)
    case equalize
    case setZoom(Bool)
}
