import AppKit

/// A system material behind chrome.
///
/// Callers choose a role, a style and a corner radius; the backend is private.
/// macOS 26 and later use the real `NSGlassEffectView`; macOS 14–15 fall back
/// to `NSVisualEffectView`. It never paints a fill, rim, border or shadow of
/// its own, because the system material supplies its own edge.
@MainActor
public final class GlassSurface: NSView {
    public enum Style: Equatable, Sendable {
        case regular
        case clear
    }

    /// The fallback material below macOS 26.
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
            case .popover, .panel: .popover
            }
        }
    }

    /// The only view guaranteed to be inside the glass effect.
    public var contentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let contentView { install(contentView) }
        }
    }

    /// Continuous-curve radius. Zero for a full-bleed band.
    public var cornerRadius: CGFloat {
        didSet { applyCornerRadius() }
    }

    /// Tints the glass toward this colour. Ignored by the fallback.
    public var tintColor: NSColor? {
        didSet {
            if #available(macOS 26.0, *) {
                (glassView as? NSGlassEffectView)?.tintColor = tintColor
            }
        }
    }

    public var style: Style {
        didSet {
            if #available(macOS 26.0, *) {
                (glassView as? NSGlassEffectView)?.style = style.glassStyle
            }
        }
    }

    /// Responds to interaction when set. macOS 27 and later only.
    public var effectIsInteractive: Bool = false {
        didSet {
            if #available(macOS 27.0, *) {
                (glassView as? NSGlassEffectView)?.effectIsInteractive = effectIsInteractive
            }
        }
    }

    /// Used only by the pre-26 fallback.
    public var material: Material {
        didSet { fallbackView?.material = material.visualEffect }
    }

    private let glassView: NSView?
    private let fallbackView: NSVisualEffectView?

    public init(
        cornerRadius: CGFloat = 0,
        tintColor: NSColor? = nil,
        style: Style = .regular,
        material: Material = .popover
    ) {
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor
        self.style = style
        self.material = material

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.tintColor = tintColor
            glass.style = style.glassStyle
            glass.frame = .zero
            glass.autoresizingMask = [.width, .height]
            glassView = glass
            fallbackView = nil
            super.init(frame: .zero)
            addSubview(glass)
        } else {
            let fallback = NSVisualEffectView()
            fallback.material = material.visualEffect
            fallback.blendingMode = .withinWindow
            fallback.state = .followsWindowActiveState
            fallback.frame = .zero
            fallback.autoresizingMask = [.width, .height]
            glassView = nil
            fallbackView = fallback
            super.init(frame: .zero)
            addSubview(fallback)
            wantsLayer = true
            applyCornerRadius()
        }

        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Chrome behind it handles clicks; a content view receives them.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        contentView == nil ? nil : super.hitTest(point)
    }

    private func install(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        let host: NSView
        if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
            glass.contentView = view
            host = glass
        } else if let fallbackView {
            fallbackView.addSubview(view)
            host = fallbackView
        } else {
            addSubview(view)
            host = self
        }
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
    }

    private func applyCornerRadius() {
        if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
            return
        }
        guard let fallbackView else { return }
        fallbackView.wantsLayer = true
        fallbackView.layer?.cornerRadius = cornerRadius
        fallbackView.layer?.cornerCurve = .continuous
        fallbackView.layer?.masksToBounds = cornerRadius > 0
    }
}

extension GlassSurface.Style {
    @available(macOS 26.0, *)
    var glassStyle: NSGlassEffectView.Style {
        self == .clear ? .clear : .regular
    }
}
