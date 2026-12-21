import CoreGraphics
import Foundation

/// Outcome of attempting to handle a request through the instant command path.
public enum InstantExecutionResult: Equatable, Sendable {
    case applied(InstantMatch)
    case unmatched
    case unavailable(InstantMatch, reason: String)
}

/// Applies matched instant commands locally without calling a brain provider.
///
/// Surface commands act on `surfaceUnderPointer()`, falling back to `newest()`.
/// Action, config, and step handlers are injectable so the corpus and unit
/// checks can exercise the complete path without side effects.
@MainActor
public final class InstantCommandExecutor {
    public static let shared = InstantCommandExecutor()

    /// Size ladder used by "bigger" and "smaller" surface commands.
    public static let surfaceSizeOrder = ["small", "regular", "large", "xlarge"]
    /// Distance in points that "move it <direction>" shifts a surface.
    public static let surfaceMoveDistance: CGFloat = 120

    public var matcher: InstantCommandMatcher
    public var surfacesProvider: @MainActor () -> (any AskSurfaces)?
    public var performAction: @MainActor (ShortcutAction) -> Bool
    public var applySetting: @MainActor (String, String) -> Bool
    public var performStep: @MainActor (Step) -> Bool
    public var copySurface: @MainActor (String) -> Bool
    public var insertSurface: @MainActor (String) -> Bool
    public var surfaceFrameProvider: @MainActor (String) -> CGRect?

    private var trackedSurfaceSizes: [String: String] = [:]

    public init(
        matcher: InstantCommandMatcher? = nil,
        surfacesProvider: @escaping @MainActor () -> (any AskSurfaces)? = { AskSurfaceRegistry.current },
        performAction: @escaping @MainActor (ShortcutAction) -> Bool = { action in
            NotificationCenter.default.post(name: .davinciShortcutAction, object: action)
            return true
        },
        applySetting: @escaping @MainActor (String, String) -> Bool = { _, _ in false },
        performStep: @escaping @MainActor (Step) -> Bool = { _ in false },
        copySurface: @escaping @MainActor (String) -> Bool = { _ in false },
        insertSurface: @escaping @MainActor (String) -> Bool = { _ in false },
        surfaceFrameProvider: @escaping @MainActor (String) -> CGRect? = { id in
            AnswersAndMarksController.shared.list().first(where: { $0.id == id })?.frame
        }
    ) {
        self.surfacesProvider = surfacesProvider
        self.matcher = matcher ?? InstantCommandMatcher(
            colorNames: surfacesProvider()?.colorNames ?? SurfaceColorNames.names
        )
        self.performAction = performAction
        self.applySetting = applySetting
        self.performStep = performStep
        self.copySurface = copySurface
        self.insertSurface = insertSurface
        self.surfaceFrameProvider = surfaceFrameProvider
    }

    /// Rebuild the matcher table from the live `AskSurfaces.colorNames`.
    public func rebuildTable() {
        let colors = surfacesProvider()?.colorNames ?? SurfaceColorNames.names
        matcher = InstantCommandMatcher(colorNames: colors)
    }

    /// Try to match and apply `raw` immediately.
    @discardableResult
    public func tryRun(_ raw: String) -> InstantExecutionResult {
        guard let matched = matcher.match(raw) else {
            return .unmatched
        }
        return apply(matched)
    }

    /// Apply a previously matched command.
    @discardableResult
    public func apply(_ matched: InstantMatch) -> InstantExecutionResult {
        switch matched.command {
        case .action(let action):
            return performAction(action)
                ? .applied(matched)
                : .unavailable(matched, reason: "action handler unavailable")

        case .setting(let key, let value):
            return applySetting(key, value)
                ? .applied(matched)
                : .unavailable(matched, reason: "config handler unavailable")

        case .step(let step):
            return performStep(step)
                ? .applied(matched)
                : .unavailable(matched, reason: "step executor unavailable")

        case .surface(let command):
            return applySurface(command, match: matched)
        }
    }

    private func applySurface(
        _ command: SurfaceCommand,
        match: InstantMatch
    ) -> InstantExecutionResult {
        guard let surfaces = surfacesProvider() else {
            return .unavailable(match, reason: "no Ask surfaces controller")
        }

        if case .clearAll = command {
            surfaces.clear()
            trackedSurfaceSizes.removeAll()
            return .applied(match)
        }

        guard let targetID = surfaces.surfaceUnderPointer() ?? surfaces.newest() else {
            return .unavailable(match, reason: "no active Ask surface")
        }

        switch command {
        case .clearAll:
            surfaces.clear()
            trackedSurfaceSizes.removeAll()
            return .applied(match)

        case .close:
            surfaces.erase(targetID)
            trackedSurfaceSizes.removeValue(forKey: targetID)
            return .applied(match)

        case .pin:
            _ = surfaces.show(.pin(id: targetID), anchor: .pointer)
            return .applied(match)

        case .copy:
            return copySurface(targetID)
                ? .applied(match)
                : .unavailable(match, reason: "copy not available for surface")

        case .insert:
            return insertSurface(targetID)
                ? .applied(match)
                : .unavailable(match, reason: "insert not available for surface")

        case .color(let name):
            guard surfaces.colorNames.contains(name) else {
                return .unavailable(match, reason: "unknown surface colour")
            }
            surfaces.edit(targetID, SurfaceChange(color: name))
            return .applied(match)

        case .resize(let bigger):
            let current = trackedSurfaceSizes[targetID] ?? "regular"
            let next = Self.steppedSize(from: current, bigger: bigger)
            trackedSurfaceSizes[targetID] = next
            surfaces.edit(targetID, SurfaceChange(size: next))
            return .applied(match)

        case .move(let direction):
            let origin = surfaceFrameProvider(targetID)?.origin ?? .zero
            let nextOrigin = Self.nudgedPoint(origin, direction: direction)
            surfaces.edit(targetID, SurfaceChange(anchor: .point(nextOrigin)))
            return .applied(match)
        }
    }

    public static func steppedSize(from current: String, bigger: Bool) -> String {
        let index = surfaceSizeOrder.firstIndex(of: current.lowercased()) ?? 1
        let nextIndex = bigger
            ? min(surfaceSizeOrder.count - 1, index + 1)
            : max(0, index - 1)
        return surfaceSizeOrder[nextIndex]
    }

    public static func nudgedPoint(_ origin: CGPoint, direction: SurfaceDirection) -> CGPoint {
        let delta = surfaceMoveDistance
        switch direction {
        case .left: return CGPoint(x: origin.x - delta, y: origin.y)
        case .right: return CGPoint(x: origin.x + delta, y: origin.y)
        case .up: return CGPoint(x: origin.x, y: origin.y + delta)
        case .down: return CGPoint(x: origin.x, y: origin.y - delta)
        }
    }
}
