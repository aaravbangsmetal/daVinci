import CoreGraphics
import Foundation

/// Where an answer card or mark attaches.
public enum SurfaceAnchor: Equatable, Sendable {
    case pointer
    case element(Int)
    case pane(String)
    case point(CGPoint)
    case rect(CGRect)
    case window
}

/// A change to an existing answer card or mark. P21.7 applies it; P20.1 and
/// the step executor produce it.
public struct SurfaceChange: Equatable, Sendable {
    public var size: String?
    public var color: String?
    public var anchor: SurfaceAnchor?

    public init(
        size: String? = nil,
        color: String? = nil,
        anchor: SurfaceAnchor? = nil
    ) {
        self.size = size
        self.color = color
        self.anchor = anchor
    }
}

/// Every answer card, mark and confirmation the app shows. P21.7 implements
/// it; P20.1, P20.2 and the show steps call it.
@MainActor
public protocol AskSurfaces {
    func show(_ step: Step, anchor: SurfaceAnchor) -> String
    func edit(_ id: String, _ change: SurfaceChange)
    func erase(_ id: String)
    func clear()
    func surfaceUnderPointer() -> String?
    func newest() -> String?
    var colorNames: [String] { get }
}

/// The one live surface owner. P21.7 registers its implementation at launch.
@MainActor
public enum AskSurfaceRegistry {
    public static var current: (any AskSurfaces)? = AnswersAndMarksController.shared
}
