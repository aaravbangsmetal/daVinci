import AppKit

/// A real, legible failure surface for the first pane. It sits above the
/// terminal instead of leaving an empty window when the daemon cannot be
/// reached, the pane cannot be created, or the engine does not match.
@MainActor
public final class TerminalStatusOverlay: NSView {
    public let titleLabel = NSTextField(labelWithString: "")
    public let detailLabel = NSTextField(wrappingLabelWithString: "")
    public let actionButton = NSButton(title: "", target: nil, action: nil)
    public var onAction: (() -> Void)?

    private let glass: NSView
    private let glassContent: NSView
    private let stack = NSStackView()

    public init() {
        let content = NSView()
        self.glassContent = content
        self.glass = GlassSurface.make(
            content: content,
            cornerRadius: DesignTokens.Radius.overlay,
            interactive: true
        )
        super.init(frame: .zero)

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        titleLabel.font = NSFont.preferredFont(forTextStyle: .title3)
        titleLabel.alignment = .center

        detailLabel.font = NSFont.preferredFont(forTextStyle: .callout)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.preferredMaxLayoutWidth =
            DesignTokens.Size.statusOverlayMaxWidth

        actionButton.bezelStyle = .rounded
        actionButton.target = self
        actionButton.action = #selector(performAction(_:))

        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = DesignTokens.Space.l
        stack.detachesHiddenViews = true

        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(detailLabel)
        stack.addArrangedSubview(actionButton)

        actionButton.isHidden = true

        stack.translatesAutoresizingMaskIntoConstraints = false
        glassContent.addSubview(stack)

        let inset = DesignTokens.Space.xxxl

        let preferredWidth = stack.widthAnchor.constraint(
            equalToConstant: DesignTokens.Size.statusOverlayMaxWidth
        )
        preferredWidth.priority = .defaultLow

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(
                equalTo: glassContent.centerXAnchor
            ),
            stack.centerYAnchor.constraint(
                equalTo: glassContent.centerYAnchor
            ),
            stack.widthAnchor.constraint(
                lessThanOrEqualTo: glassContent.widthAnchor,
                constant: -inset * 2
            ),
            stack.widthAnchor.constraint(
                lessThanOrEqualToConstant:
                    DesignTokens.Size.statusOverlayMaxWidth
            ),
            detailLabel.widthAnchor.constraint(
                equalTo: stack.widthAnchor
            ),
            titleLabel.widthAnchor.constraint(
                equalTo: stack.widthAnchor
            ),
            preferredWidth,
        ])

        isHidden = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    public func show(
        title: String,
        detail: String,
        actionTitle: String? = nil
    ) {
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

    /// The content the glass wraps, for the hierarchy checks.
    var glassContentView: NSView {
        glassContent
    }

    @objc private func performAction(_ sender: Any?) {
        onAction?()
    }
}