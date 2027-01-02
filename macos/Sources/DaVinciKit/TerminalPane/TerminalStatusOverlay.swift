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
    private let stackView = NSStackView()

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

        titleLabel.font = DesignTokens.Font.title3
        titleLabel.textColor = DesignTokens.Text.primary
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0

        detailLabel.font = DesignTokens.Font.callout
        detailLabel.textColor = DesignTokens.Text.secondary
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0
        detailLabel.cell?.wraps = true

        actionButton.bezelStyle = .rounded
        actionButton.target = self
        actionButton.action = #selector(performAction(_:))
        actionButton.isHidden = true

        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = DesignTokens.Space.m
        stackView.detachesHiddenViews = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(detailLabel)
        stackView.addArrangedSubview(actionButton)
        stackView.setCustomSpacing(DesignTokens.Space.xl, after: detailLabel)

        glassContent.addSubview(stackView)

        let preferredWidth = stackView.widthAnchor.constraint(
            equalToConstant: DesignTokens.Size.statusOverlayMaxWidth
        )
        preferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),

            stackView.centerXAnchor.constraint(equalTo: glassContent.centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: glassContent.centerYAnchor),
            stackView.leadingAnchor.constraint(
                greaterThanOrEqualTo: glassContent.leadingAnchor,
                constant: DesignTokens.Space.xxxl
            ),
            stackView.trailingAnchor.constraint(
                lessThanOrEqualTo: glassContent.trailingAnchor,
                constant: -DesignTokens.Space.xxxl
            ),
            stackView.topAnchor.constraint(
                greaterThanOrEqualTo: glassContent.topAnchor,
                constant: DesignTokens.Space.xxxl
            ),
            stackView.bottomAnchor.constraint(
                lessThanOrEqualTo: glassContent.bottomAnchor,
                constant: -DesignTokens.Space.xxxl
            ),
            stackView.widthAnchor.constraint(
                lessThanOrEqualToConstant: DesignTokens.Size.statusOverlayMaxWidth
            ),
            preferredWidth,

            titleLabel.widthAnchor.constraint(equalTo: stackView.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stackView.widthAnchor),
        ])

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

    /// The content the glass wraps, for the hierarchy checks.
    var glassContentView: NSView { glassContent }

    @objc private func performAction(_ sender: Any?) {
        onAction?()
    }
}