import AppKit

/// A real, legible failure surface for the first pane. It sits above the
/// terminal instead of leaving an empty window when the daemon cannot be
/// reached, the pane cannot be created, or the engine does not match.
@MainActor
public final class TerminalStatusOverlay: NSView {
    public let titleLabel = NSTextField(labelWithString: "")
    public let detailLabel = NSTextField(labelWithString: "")
    public let actionButton = NSButton(title: "", target: nil, action: nil)
    public var onAction: (() -> Void)?

    private let glass: NSView
    private let glassContent: NSView

    public init() {
        let content = NSView()
        self.glassContent = content
        self.glass = GlassSurface.make(
            content: content,
            cornerRadius: DesignTokens.Radius.overlay,
            interactive: true
        )
        super.init(frame: .zero)
        addSubview(glass)

        titleLabel.font = NSFont.preferredFont(forTextStyle: .title3)
        titleLabel.alignment = .center
        detailLabel.font = NSFont.preferredFont(forTextStyle: .callout)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.cell?.wraps = true
        actionButton.bezelStyle = .rounded
        actionButton.target = self
        actionButton.action = #selector(performAction(_:))
        actionButton.isHidden = true

        glassContent.addSubview(titleLabel)
        glassContent.addSubview(detailLabel)
        glassContent.addSubview(actionButton)
        isHidden = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    public func show(title: String, detail: String, actionTitle: String? = nil) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        actionButton.title = actionTitle ?? ""
        actionButton.isHidden = actionTitle == nil
        isHidden = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        setAccessibilityValue(detail)
        setAccessibilityHelp(actionTitle)
        needsLayout = true
        needsDisplay = true
    }

    public func hide() {
        isHidden = true
        titleLabel.stringValue = ""
        detailLabel.stringValue = ""
        actionButton.isHidden = true
        setAccessibilityElement(false)
    }

    public override func layout() {
        super.layout()
        glass.frame = bounds
        let area = NSRect(origin: .zero, size: bounds.size)
        let inset = DesignTokens.Space.xxxl
        let width = min(max(0, area.width - inset * 2), 560)
        let x = (area.width - width) / 2
        titleLabel.frame = NSRect(x: x, y: area.midY + 24, width: width, height: 22)
        detailLabel.frame = NSRect(x: x, y: area.midY - 40, width: width, height: 52)
        let button = actionButton.fittingSize
        actionButton.frame = NSRect(
            x: (area.width - button.width) / 2,
            y: area.midY - 78,
            width: button.width,
            height: max(22, button.height)
        )
    }

    /// The content the glass wraps, for the hierarchy checks.
    var glassContentView: NSView { glassContent }

    @objc private func performAction(_ sender: Any?) {
        onAction?()
    }
}
