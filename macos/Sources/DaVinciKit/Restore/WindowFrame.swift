import Foundation

/// A rectangle in screen coordinates. AppKit's global coordinate space has its
/// origin at the bottom-left of the main display, so a saved frame can be
/// compared across launches without involving a view hierarchy.
public struct RestoreRect: Equatable, Sendable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func intersection(_ other: RestoreRect) -> RestoreRect {
        let left = max(minX, other.minX)
        let right = min(maxX, other.maxX)
        let bottom = max(minY, other.minY)
        let top = min(maxY, other.maxY)
        return RestoreRect(
            x: left,
            y: bottom,
            width: max(0, right - left),
            height: max(0, top - bottom)
        )
    }

    public func isFinite() -> Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite
    }
}

/// A daemon model window ID. The app does not parse it; it only keeps the
/// string so a saved frame can be matched to the window the daemon restores.
public struct RestoreWindowID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

extension RestoreWindowID: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard !value.isEmpty else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "window ID is empty"
            )
        }
        self.rawValue = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct RestorePaneID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

extension RestorePaneID: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard !value.isEmpty else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "pane ID is empty"
            )
        }
        self.rawValue = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One display the app can place a window on. `id` is stable for the life of
/// the display arrangement; it is not a Space identifier, because macOS does
/// not expose Spaces as addressable objects.
public struct RestoreScreen: Equatable, Sendable {
    public let id: String
    public let frame: RestoreRect
    public let visibleFrame: RestoreRect

    public init(id: String, frame: RestoreRect, visibleFrame: RestoreRect) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// The frame the app remembers for one daemon window. Window frames are view
/// state, so they live with the app rather than in the daemon's saved layout.
public struct SavedWindowFrame: Equatable, Sendable, Codable {
    public var windowID: RestoreWindowID
    public var frame: RestoreRect
    public var screenID: String
    public var isFullScreen: Bool

    public init(
        windowID: RestoreWindowID,
        frame: RestoreRect,
        screenID: String,
        isFullScreen: Bool
    ) {
        self.windowID = windowID
        self.frame = frame
        self.screenID = screenID
        self.isFullScreen = isFullScreen
    }

    public func isFinite() -> Bool {
        frame.isFinite() && !screenID.isEmpty
    }
}

/// Maps saved frames onto the displays that exist now.
///
/// A frame that still fits its display is preserved exactly. A frame whose
/// display is gone, or that would sit off the usable area, is clamped so a
/// grabbable part of it stays visible. macOS decides which Space shows the
/// window; the app only restores the display affinity it can observe.
public enum WindowFrameRestorer {
    /// How much of a window must remain on screen. A title bar is wider than
    /// this, so the window can always be found and dragged back.
    public static let minimumVisibleWidth: Double = 80
    public static let minimumVisibleHeight: Double = 40
    public static let minimumWidth: Double = 320
    public static let minimumHeight: Double = 200
    public static let cascadeStep: Double = 24

    public static func place(
        _ saved: SavedWindowFrame,
        screens: [RestoreScreen],
        fallbackScreenID: String? = nil
    ) -> SavedWindowFrame {
        guard !screens.isEmpty else { return saved }

        let exact = screens.first { $0.id == saved.screenID }
        let fallback = fallbackScreenID.flatMap { id in screens.first { $0.id == id } }
        let target = exact ?? fallback ?? screens[0]

        if saved.isFullScreen, exact != nil {
            return SavedWindowFrame(
                windowID: saved.windowID,
                frame: exact!.frame,
                screenID: exact!.id,
                isFullScreen: true
            )
        }

        // A frame whose display disappeared should land fully on the fallback,
        // while a frame on a display that still exists may keep an edge just
        // off screen because the user put it there.
        let frame = exact == nil
            ? fit(saved.frame, into: target.visibleFrame)
            : clamp(saved.frame, into: target.visibleFrame)

        return SavedWindowFrame(
            windowID: saved.windowID,
            frame: frame,
            screenID: target.id,
            isFullScreen: false
        )
    }

    /// Move and shrink a frame until it fits entirely in `visible`.
    public static func fit(_ frame: RestoreRect, into visible: RestoreRect) -> RestoreRect {
        guard !visible.isEmpty else { return frame }
        let width = min(frame.width > 0 ? frame.width : minimumWidth, visible.width)
        let height = min(frame.height > 0 ? frame.height : minimumHeight, visible.height)
        let x = min(max(frame.x, visible.minX), visible.maxX - width)
        let y = min(max(frame.y, visible.minY), visible.maxY - height)
        return RestoreRect(x: x, y: y, width: width, height: height)
    }

    /// Place every saved frame, preserving order. Only frames that would land
    /// on top of each other move, and then only by a cascade step, so an
    /// ordinary restore keeps exact positions.
    public static func placeAll(
        _ saved: [SavedWindowFrame],
        screens: [RestoreScreen],
        fallbackScreenID: String? = nil
    ) -> [SavedWindowFrame] {
        var occupied: [String: [RestoreRect]] = [:]
        return saved.map { frame in
            var placed = place(frame, screens: screens, fallbackScreenID: fallbackScreenID)
            let target = screens.first { $0.id == placed.screenID }?.visibleFrame
            guard let target else { return placed }
            var attempts = 0
            while attempts < 32,
                  occupied[placed.screenID, default: []].contains(where: {
                      $0.x == placed.frame.x && $0.y == placed.frame.y
                  })
            {
                placed.frame.x += cascadeStep
                placed.frame.y -= cascadeStep
                placed.frame = clamp(placed.frame, into: target)
                attempts += 1
            }
            occupied[placed.screenID, default: []].append(placed.frame)
            return placed
        }
    }

    public static func clamp(_ frame: RestoreRect, into visible: RestoreRect) -> RestoreRect {
        guard !visible.isEmpty else { return frame }

        var width = min(frame.width > 0 ? frame.width : minimumWidth, visible.width)
        var height = min(frame.height > 0 ? frame.height : minimumHeight, visible.height)
        if width <= 0 { width = min(minimumWidth, visible.width) }
        if height <= 0 { height = min(minimumHeight, visible.height) }

        let marginX = min(minimumVisibleWidth, width, visible.width)
        let marginY = min(minimumVisibleHeight, height, visible.height)

        var x = frame.x
        x = min(x, visible.maxX - marginX)
        x = max(x, visible.minX + marginX - width)

        // Keep the top edge (where the title bar lives) in the usable area.
        var y = frame.y
        y = min(y, visible.maxY - marginY)
        y = max(y, visible.minY + marginY - height)

        return RestoreRect(x: x, y: y, width: width, height: height)
    }
}
