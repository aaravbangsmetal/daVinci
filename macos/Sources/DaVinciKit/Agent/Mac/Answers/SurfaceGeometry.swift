import AppKit
import CoreGraphics
import Foundation

/// Resolves show-step targets and surface anchors to AppKit screen rectangles.
/// All coordinates are global AppKit screen points.
@MainActor
enum SurfaceGeometry {
    static func element(_ index: Int, in elements: [Element]) -> Element? {
        elements.first { $0.index == index }
    }

    static func point(for target: StepTarget, elements: [Element]) -> CGPoint {
        switch target {
        case .point(let point): return point
        case .element(let index):
            if let element = element(index, in: elements) {
                return CGPoint(x: element.frame.midX, y: element.frame.midY)
            }
            return NSEvent.mouseLocation
        }
    }

    static func rect(for target: StepTarget, elements: [Element]) -> CGRect {
        switch target {
        case .point(let point): return CGRect(origin: point, size: .zero)
        case .element(let index):
            return element(index, in: elements)?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        }
    }

    static func anchorRect(
        _ anchor: SurfaceAnchor,
        elements: [Element],
        windowFrame: CGRect?,
        paneFrame: ((String) -> CGRect?)?
    ) -> CGRect {
        switch anchor {
        case .pointer:
            return CGRect(origin: NSEvent.mouseLocation, size: .zero)
        case .element(let index):
            return element(index, in: elements)?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        case .pane(let id):
            if let frame = paneFrame?(id) { return frame }
            if let windowFrame { return windowFrame }
            return NSScreen.main?.visibleFrame ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        case .point(let point):
            return CGRect(origin: point, size: .zero)
        case .rect(let rect):
            return rect
        case .window:
            if let windowFrame { return windowFrame }
            return NSScreen.main?.visibleFrame ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        }
    }

    static func anchorPoint(for target: StepTarget?, elements: [Element]) -> CGPoint {
        guard let target else { return NSEvent.mouseLocation }
        return point(for: target, elements: elements)
    }

    /// The mark rectangle for a show step, in screen coordinates.
    static func markRect(
        kind: CompanionMark.Kind,
        target: StepTarget,
        size: CGSize?,
        radius: Double?,
        elements: [Element]
    ) -> CGRect {
        switch kind {
        case .point:
            return rect(for: target, elements: elements)
        case .circle:
            let center = point(for: target, elements: elements)
            let r = radius ?? Double(DesignTokens.Companion.pointRingRadius)
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        case .highlight, .box:
            if let size {
                switch target {
                case .point(let p):
                    return CGRect(origin: p, size: size)
                case .element(let index):
                    let frame = element(index, in: elements)?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
                    return CGRect(origin: frame.origin, size: size)
                }
            }
            switch target {
            case .element(let index):
                return element(index, in: elements)?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
            case .point(let p):
                return CGRect(origin: p, size: .zero)
            }
        case .step:
            var box = rect(for: target, elements: elements)
            if box.width <= 0 || box.height <= 0 {
                let center = point(for: target, elements: elements)
                let r = DesignTokens.Companion.stepBadgeRadius
                box = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            } else {
                box = box.insetBy(dx: -DesignTokens.Space.xs, dy: -DesignTokens.Space.xs)
            }
            return box
        case .note:
            switch target {
            case .element(let index):
                return element(index, in: elements)?.frame ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
            case .point(let p):
                return CGRect(x: p.x - DesignTokens.Companion.pointRadius, y: p.y - DesignTokens.Companion.pointRadius,
                              width: DesignTokens.Companion.pointRadius * 2, height: DesignTokens.Companion.pointRadius * 2)
            }
        case .arrow:
            return rect(for: target, elements: elements)
        }
    }
}
