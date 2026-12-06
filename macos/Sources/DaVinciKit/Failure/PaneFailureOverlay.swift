import AppKit

/// AppKit view that reports a terminal pane failure without discarding what
/// the pane already drew.
///
/// An exited program gets a bottom banner, so its final output stays readable
/// above the banner. A lost daemon has no live screen at all, so the view
/// fills the pane with the explanation and the restore action.
@MainActor
public final class PaneFailureOverlay: NSView {
    public static let bannerHeight: CGFloat = 56

    public private(set) var state: PaneFailureState = .running
    public var onAction: ((PaneFailureAction) -> Void)?

    public let titleLabel: NSTextField
    public let detailLabel: NSTextField
    public let actionButton: NSButton
    private let glass = NSVisualEffectView()
    private let symbol = NSImageView()

    public init() {
        titleLabel = NSTextField(labelWithString: "")
        detailLabel = NSTextField(labelWithString: "")
        actionButton = NSButton(title: "", target: nil, action: nil)
        super.init(frame: .zero)

        wantsLayer = true
        OverlayTransition.styleGlass(glass, radius: 12)
        addSubview(glass)
        symbol.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        symbol.contentTintColor = .secondaryLabelColor
        symbol.setAccessibilityElement(false)
        addSubview(symbol)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        actionButton.bezelStyle = .rounded
        actionButton.target = self
        actionButton.action = #selector(performAction(_:))

        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(actionButton)

        apply(.running)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    /// Apply a state and update both the visible text and VoiceOver.
    public func apply(_ state: PaneFailureState) {
        let wasVisible = !isHidden
        let previousPresentation = self.state.presentation
        if wasVisible && !state.presentation.isVisible {
            OverlayTransition.disappear(self, offset: -8)
        }
        self.state = state
        isHidden = !state.presentation.isVisible

        titleLabel.stringValue = state.title
        detailLabel.stringValue = state.detail

        if let action = state.action {
            actionButton.isHidden = false
            actionButton.title = action.title
            actionButton.keyEquivalent = action == .restart ? "\r" : ""
            actionButton.setAccessibilityLabel(action.title)
            actionButton.setAccessibilityHelp(action.accessibilityHelp)
        } else {
            actionButton.isHidden = true
            actionButton.title = ""
            actionButton.keyEquivalent = ""
            actionButton.setAccessibilityLabel(nil)
            actionButton.setAccessibilityHelp(nil)
        }

        switch state.presentation {
        case .none:
            titleLabel.isHidden = true
            detailLabel.isHidden = true
            setAccessibilityElement(false)
            setAccessibilityLabel(nil)
            setAccessibilityValue(nil)
            setAccessibilityHelp(nil)
        case .banner, .fullPane:
            titleLabel.isHidden = false
            detailLabel.isHidden = false
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(state.accessibilityLabel)
            setAccessibilityValue(state.accessibilityValue)
            setAccessibilityHelp(state.accessibilityHelp)
            titleLabel.setAccessibilityLabel(state.title)
            detailLabel.setAccessibilityLabel(state.detail)
        }

        detailLabel.usesSingleLineMode = state.presentation != .fullPane
        detailLabel.cell?.wraps = state.presentation == .fullPane
        detailLabel.alignment = state.presentation == .fullPane ? .center : .left
        titleLabel.alignment = state.presentation == .fullPane ? .center : .left

        updateResizing()
        needsLayout = true
        needsDisplay = true
        if state.presentation.isVisible && (!wasVisible || previousPresentation != state.presentation) {
            layoutSubtreeIfNeeded()
            OverlayTransition.appear(self, offset: state.presentation == .banner ? -8 : 0)
        }
    }

    /// Frame this overlay should occupy inside a container of `bounds`.
    public func frameForSuperview(bounds: NSRect) -> NSRect {
        switch state.presentation {
        case .none:
            return .zero
        case .banner:
            return NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: Self.bannerHeight)
        case .fullPane:
            return bounds
        }
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let superview {
            frame = frameForSuperview(bounds: superview.bounds)
        }
    }

    public override func layout() {
        super.layout()

        let inset: CGFloat = 14
        let buttonSize = actionButton.fittingSize

        switch state.presentation {
        case .none:
            break
        case .banner:
            // A floating glass strip, so the pane's last output stays in view.
            glass.isHidden = false
            symbol.isHidden = true
            glass.layer?.cornerRadius = 12
            glass.layer?.borderWidth = 0.5
            glass.frame = bounds.insetBy(dx: 8, dy: 6)
            let buttonHeight = max(22, buttonSize.height)
            actionButton.frame = NSRect(
                x: bounds.width - buttonSize.width - inset,
                y: (bounds.height - buttonHeight) / 2,
                width: buttonSize.width,
                height: buttonHeight
            )
            actionButton.frame.origin.x -= 8
            let textX = inset + 8
            let textWidth = max(0, actionButton.frame.minX - textX - 10)
            titleLabel.frame = NSRect(x: textX, y: bounds.height / 2, width: textWidth, height: 17)
            detailLabel.frame = NSRect(x: textX, y: bounds.height / 2 - 17, width: textWidth, height: 15)
        case .fullPane:
            glass.isHidden = false
            glass.layer?.cornerRadius = 0
            glass.layer?.borderWidth = 0
            glass.frame = bounds
            symbol.isHidden = false
            symbol.image = NSImage(systemSymbolName: "bolt.horizontal.circle", accessibilityDescription: nil)
            symbol.frame = NSRect(x: bounds.midX - 18, y: bounds.midY + 46, width: 36, height: 36)
            let contentWidth = min(max(0, bounds.width - 2 * inset), 520)
            let contentX = (bounds.width - contentWidth) / 2
            titleLabel.frame = NSRect(x: contentX, y: bounds.midY + 18, width: contentWidth, height: 20)
            detailLabel.frame = NSRect(x: contentX, y: bounds.midY - 34, width: contentWidth, height: 44)
            actionButton.frame = NSRect(
                x: (bounds.width - buttonSize.width) / 2,
                y: bounds.midY - 78,
                width: buttonSize.width,
                height: max(22, buttonSize.height)
            )
        }
    }

    private func updateResizing() {
        switch state.presentation {
        case .none:
            break
        case .banner:
            autoresizingMask = [.width, .maxYMargin]
        case .fullPane:
            autoresizingMask = [.width, .height]
        }
        if let superview {
            frame = frameForSuperview(bounds: superview.bounds)
        }
        needsLayout = true
    }

    @objc private func performAction(_ sender: Any?) {
        guard let action = state.action else { return }
        onAction?(action)
    }
}
