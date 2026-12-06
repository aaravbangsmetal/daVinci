import AppKit

/// A system material behind chrome.
///
/// Callers choose a role and a corner radius; the backend is private so the
/// newer system glass view can replace `NSVisualEffectView` without touching
/// any caller. It never paints a fill, rim or shadow of its own.
@MainActor
public final class GlassSurface: NSView {
    public enum Material: Equatable, Sendable {
        /// The title-bar band behind the toolbar.
        case titlebar
        /// Popovers, find bar and toasts.
        case popover
        /// Floating panels such as the command palette.
        case panel

        var visualEffect: NSVisualEffectView.Material {
            switch self {
            case .titlebar: .titlebar
            case .popover: .popover
            case .panel: .hudWindow
            }
        }
    }

    public var material: Material {
        didSet { backend.material = material.visualEffect }
    }

    /// Continuous-curve radius. Zero for a full-bleed band.
    public var cornerRadius: CGFloat = 0 {
        didSet { applyCornerRadius() }
    }

    private let backend = NSVisualEffectView()

    public init(material: Material, cornerRadius: CGFloat = 0) {
        self.material = material
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        backend.material = material.visualEffect
        backend.blendingMode = .withinWindow
        backend.state = .followsWindowActiveState
        backend.frame = bounds
        backend.autoresizingMask = [.width, .height]
        addSubview(backend)
        wantsLayer = true
        applyCornerRadius()
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Chrome behind it handles clicks; the material never takes them.
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func applyCornerRadius() {
        guard let layer else { return }
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = cornerRadius > 0
    }
}
