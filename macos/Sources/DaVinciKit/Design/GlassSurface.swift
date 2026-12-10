import AppKit
import Workspace

/// The system glass on the functional layer. Callers hand in their content;
/// the surface wraps it so AppKit can apply the material to the content view
/// rather than sitting the material behind it as a sibling.
///
/// On macOS 26 and later this is `NSGlassEffectView`. Below that it is an
/// `NSVisualEffectView` with the semantic fallback material. Neither backend
/// paints a fill, rim, border or shadow of its own.
@MainActor
public enum GlassSurface {
    /// The two system glass variants. Text-heavy surfaces use `regular`.
    public enum Style: Sendable {
        case regular
        case clear
    }

    /// Tests can force the pre-26 material on a newer system.
    static var forcesFallback = false

    /// Wraps `content` in the system glass, or the semantic material below
    /// macOS 26. The returned view sizes itself; `content` is pinned to it.
    public static func make(
        content: NSView,
        cornerRadius: CGFloat,
        style: Style = .regular,
        tint: NSColor? = nil,
        interactive: Bool = false,
        cornerCurve: CALayerCornerCurve = .continuous
    ) -> NSView {
        make(
            content: content,
            cornerRadius: cornerRadius,
            style: style,
            tint: tint,
            interactive: interactive,
            behindWindow: false,
            cornerCurve: cornerCurve
        )
    }

    /// A pane card's surface. It fills its host and keeps the card's header
    /// and body together; the card paints the paper tint itself.
    ///
    /// Panes use the behind-window material on every macOS version, never the
    /// system glass. The system glass draws its specular edge on its horizontal
    /// sides only, which makes a stacked gap read wider than a side-by-side
    /// one, and it dims the paper when the window resigns key. The material is
    /// pinned active and the card tints it once, so the tone follows the
    /// system appearance rather than the window's key state.
    public static func makePane(
        content: NSView,
        cornerRadius: CGFloat,
        tint: NSColor?
    ) -> WorkspacePaneSurface {
        let fallback = NSVisualEffectView()
        fallback.material = DesignRules.paneFallbackMaterial
        fallback.blendingMode = .behindWindow
        // The pane keeps its tone when the window resigns key. Only AppKit's
        // own window chrome dims with the inactive window.
        fallback.state = .active
        fallback.wantsLayer = true
        fallback.layer?.cornerRadius = cornerRadius
        fallback.layer?.cornerCurve = .continuous
        fallback.layer?.masksToBounds = cornerRadius > 0
        fallback.setAccessibilityElement(false)
        return WorkspacePaneSurface(view: fallback, appliesTint: false, installsContent: false)
    }

    /// A glass surface that is the whole content of a floating panel, so the
    /// pre-26 material blurs the windows behind it.
    public static func makePanel(
        content: NSView,
        cornerRadius: CGFloat,
        style: Style = .regular,
        tint: NSColor? = nil,
        interactive: Bool = false,
        cornerCurve: CALayerCornerCurve = .continuous
    ) -> NSView {
        make(
            content: content,
            cornerRadius: cornerRadius,
            style: style,
            tint: tint,
            interactive: interactive,
            behindWindow: true,
            cornerCurve: cornerCurve
        )
    }

    /// Groups nearby glass shapes so the system can merge and batch them.
    /// Below macOS 26 the container is a plain view.
    public static func container(spacing: CGFloat, content: NSView) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !forcesFallback {
            let container = NSGlassEffectContainerView()
            container.spacing = spacing
            container.contentView = content
            pin(content, to: container)
            container.setAccessibilityElement(false)
            return container
        }
        #endif
        let container = NSView()
        pin(content, to: container)
        container.setAccessibilityElement(false)
        return container
    }

    private static func make(
        content: NSView,
        cornerRadius: CGFloat,
        style: Style,
        tint: NSColor?,
        interactive: Bool,
        behindWindow: Bool,
        cornerCurve: CALayerCornerCurve
    ) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !forcesFallback {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.tintColor = tint
            glass.style = style == .regular ? .regular : .clear
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = interactive
            }
            #endif
            glass.contentView = content
            pin(content, to: glass)
            glass.setAccessibilityElement(false)
            return glass
        }
        #endif

        let fallback = NSVisualEffectView()
        fallback.material = DesignRules.glassFallbackMaterial
        fallback.blendingMode = behindWindow ? .behindWindow : .withinWindow
        fallback.state = .active
        fallback.wantsLayer = true
        fallback.layer?.cornerRadius = cornerRadius
        fallback.layer?.cornerCurve = cornerCurve
        fallback.layer?.masksToBounds = cornerRadius > 0
        pin(content, to: fallback)
        fallback.setAccessibilityElement(false)
        return fallback
    }

    /// Pin the content to all four edges of the material. The material itself
    /// is sized by its caller or by the panel it fills.
    private static func pin(_ content: NSView, to host: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        if content.superview !== host {
            host.addSubview(content)
        }
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 0),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: 0),
            content.topAnchor.constraint(equalTo: host.topAnchor, constant: 0),
            content.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: 0),
        ])
    }
}

/// The one fallback value GlassSurface needs. Keeping it here means the
/// design contract owns the material even though the view is in this file.
@MainActor
private enum DesignRules {
    static var glassFallbackMaterial: NSVisualEffectView.Material {
        DesignTokens.Glass.fallbackMaterial
    }

    static var paneFallbackMaterial: NSVisualEffectView.Material {
        DesignTokens.Glass.paneFallbackMaterial
    }
}
