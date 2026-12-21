import CoreGraphics
import Foundation

/// One drawn mark around a target element or window.
public struct CompanionMark: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case point
        case circle
        case highlight
        case box
        case arrow
        case step
        case note
    }

    public var id: String
    public var kind: Kind
    public var rect: CGRect
    public var label: String?
    public var colorName: String?
    public var number: Int?

    public init(
        id: String = "",
        kind: Kind,
        rect: CGRect,
        label: String? = nil,
        colorName: String? = nil,
        number: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.rect = rect
        self.label = label
        self.colorName = colorName
        self.number = number
    }
}

/// The visible pointer and bubble that show where Ask is about to act.
/// P21.5 implements it as a click-through panel.
@MainActor
public protocol Companion {
    func move(to point: CGPoint, label: String) async
    func mark(_ mark: CompanionMark)
    func clear()
}
