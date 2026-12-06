import AppKit

/// Fade and slide for pane overlays. Callers change their real state at once
/// (hidden, removed) so the model stays synchronous; the departure is played
/// on a snapshot that removes itself.
@MainActor
enum OverlayTransition {
    static let duration: TimeInterval = 0.22

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private static var timing: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
    }

    /// Fade `view` in, sliding `offset` points along y (in its superview's
    /// coordinates) into its current frame.
    static func appear(_ view: NSView, offset: CGFloat) {
        guard view.window != nil, !reduceMotion else {
            view.alphaValue = 1
            return
        }
        let target = view.frame
        view.alphaValue = 0
        view.setFrameOrigin(NSPoint(x: target.minX, y: target.minY + offset))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = timing
            view.animator().alphaValue = 1
            view.animator().setFrameOrigin(target.origin)
        }
    }

    /// Play a departure for a view that is about to be hidden or removed.
    /// Call before changing the view's state.
    static func disappear(_ view: NSView, offset: CGFloat) {
        guard let container = view.superview, view.window != nil, !view.isHidden,
              view.alphaValue > 0, !reduceMotion, view.bounds.width > 0, view.bounds.height > 0,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        let ghost = GhostView(frame: view.frame)
        ghost.image = image
        ghost.imageScaling = .scaleAxesIndependently
        container.addSubview(ghost, positioned: .above, relativeTo: view)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration * 0.8
            context.timingFunction = timing
            ghost.animator().alphaValue = 0
            ghost.animator().setFrameOrigin(NSPoint(x: ghost.frame.minX, y: ghost.frame.minY + offset))
        }, completionHandler: {
            MainActor.assumeIsolated { ghost.removeFromSuperview() }
        })
    }

    /// Round a glass view with a continuous corner and a hairline edge.
    static func styleGlass(_ view: NSVisualEffectView, radius: CGFloat) {
        view.material = .popover
        view.blendingMode = .withinWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 0.5
        view.layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

private final class GhostView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
