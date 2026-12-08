import AppKit

/// The quiet toast that shows a close and its remaining undo time.
///
/// It is non-interactive: clicks pass through to the terminal underneath and
/// Command-Z is handled by `UndoCloseCoordinator`. The view only renders the
/// model this layer already tested.
@MainActor
public final class UndoToastView: NSView {
    public static let height: CGFloat = DesignTokens.Height.toast
    public static let horizontalInset: CGFloat = 24

    public let messageLabel: NSTextField
    public let detailLabel: NSTextField
    public private(set) var toast: UndoToast?
    private let glass: NSView
    private let glassContent: NSView

    public init() {
        messageLabel = NSTextField(labelWithString: "")
        detailLabel = NSTextField(labelWithString: "")
        let content = NSView()
        self.glassContent = content
        self.glass = GlassSurface.make(
            content: content,
            cornerRadius: DesignTokens.Radius.overlay
        )
        super.init(frame: .zero)

        wantsLayer = true
        addSubview(glass)

        messageLabel.font = NSFont.preferredFont(forTextStyle: .callout)
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.font = .monospacedDigitSystemFont(
            ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize,
            weight: .regular
        )
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .right
        detailLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        glassContent.addSubview(messageLabel)
        glassContent.addSubview(detailLabel)
        apply(nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    /// The content the glass wraps, for the hierarchy checks.
    var glassContentView: NSView { glassContent }

    /// Render a toast, or hide the view when there is nothing to undo.
    public func apply(_ newToast: UndoToast?) {
        toast = newToast
        guard let newToast else {
            OverlayTransition.disappear(self, offset: -10)
            isHidden = true
            messageLabel.stringValue = ""
            detailLabel.stringValue = ""
            setAccessibilityElement(false)
            setAccessibilityLabel(nil)
            setAccessibilityValue(nil)
            return
        }

        let wasHidden = isHidden
        isHidden = false
        if wasHidden {
            OverlayTransition.appear(self, offset: -10)
        }
        messageLabel.stringValue = newToast.message
        detailLabel.stringValue = newToast.detail
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(newToast.message)
        setAccessibilityValue(newToast.detail)
        setAccessibilityHelp("Press Command-Z to undo.")
        needsLayout = true
        needsDisplay = true
    }

    /// Place the toast centered at the bottom of `container`.
    public func install(over container: NSView) {
        if superview !== container {
            removeFromSuperview()
            container.addSubview(self, positioned: .above, relativeTo: nil)
        }
        autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        frame = frameForSuperview(bounds: container.bounds)
    }

    public func frameForSuperview(bounds: NSRect) -> NSRect {
        let width = min(max(260, bounds.width - 2 * Self.horizontalInset), 400)
        return NSRect(
            x: bounds.midX - width / 2,
            y: bounds.minY + 18,
            width: width,
            height: Self.height
        )
    }

    /// The toast is an indicator, not a control.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func layout() {
        super.layout()
        glass.frame = bounds
        let inset: CGFloat = 16
        let detailWidth = ceil(detailLabel.intrinsicContentSize.width)
        detailLabel.frame = NSRect(
            x: bounds.width - inset - detailWidth,
            y: (bounds.height - 15) / 2,
            width: detailWidth,
            height: 15
        )
        messageLabel.frame = NSRect(
            x: inset,
            y: (bounds.height - 16) / 2,
            width: max(0, detailLabel.frame.minX - inset - 10),
            height: 16
        )
    }
}
