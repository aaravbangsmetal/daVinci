import AppKit
import ChromeMetrics

/// AppKit overlay that reports a stopped web content process in one pane.
///
/// It fills the pane because the dead web view has nothing left to show, and
/// its only action is Reload. The pane keeps its URL, so a reload returns to
/// the same page.
@MainActor
public final class BrowserPaneFailureOverlay: NSView {
    public private(set) var failure: BrowserPaneFailure = .none
    public var onReload: (() -> Void)?

    public let titleLabel: NSTextField
    public let detailLabel: NSTextField
    public let reloadButton: NSButton

    private let surface = NSVisualEffectView()

    public init() {
        titleLabel = NSTextField(labelWithString: "")
        detailLabel = NSTextField(labelWithString: "")
        reloadButton = NSButton(title: "", target: nil, action: nil)
        super.init(frame: .zero)

        surface.material = .contentBackground
        surface.blendingMode = .withinWindow
        surface.state = .followsWindowActiveState
        surface.autoresizingMask = [.width, .height]
        surface.frame = bounds
        addSubview(surface)

        titleLabel.font = NSFont.preferredFont(forTextStyle: .title3)
        titleLabel.alignment = .center
        detailLabel.font = NSFont.preferredFont(forTextStyle: .callout)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.cell?.wraps = true

        reloadButton.bezelStyle = .rounded
        reloadButton.target = self
        reloadButton.action = #selector(performReload(_:))

        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(reloadButton)

        apply(.none)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    public func apply(_ failure: BrowserPaneFailure) {
        self.failure = failure
        isHidden = !failure.isVisible

        titleLabel.stringValue = failure.title
        detailLabel.stringValue = failure.detail

        if let actionTitle = failure.actionTitle {
            reloadButton.isHidden = false
            reloadButton.title = actionTitle
            reloadButton.keyEquivalent = "\r"
            reloadButton.setAccessibilityLabel(actionTitle)
            reloadButton.setAccessibilityHelp(failure.accessibilityHelp)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(failure.title)
            setAccessibilityValue(failure.detail)
            setAccessibilityHelp(failure.accessibilityHelp)
        } else {
            reloadButton.isHidden = true
            reloadButton.title = ""
            reloadButton.keyEquivalent = ""
            reloadButton.setAccessibilityLabel(nil)
            reloadButton.setAccessibilityHelp(nil)
            setAccessibilityElement(false)
            setAccessibilityLabel(nil)
            setAccessibilityValue(nil)
            setAccessibilityHelp(nil)
        }

        needsLayout = true
        needsDisplay = true
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let superview {
            frame = superview.bounds
        }
    }

    public override func layout() {
        super.layout()

        let inset = ChromeMetrics.Browser.failureInset
        let contentWidth = min(max(0, bounds.width - 2 * inset), ChromeMetrics.Browser.failureMaxWidth)
        let contentX = (bounds.width - contentWidth) / 2
        let buttonSize = reloadButton.fittingSize

        titleLabel.frame = NSRect(
            x: contentX,
            y: bounds.midY + ChromeMetrics.Browser.failureTitleOffsetY,
            width: contentWidth,
            height: ChromeMetrics.Browser.failureTitleHeight
        )
        detailLabel.frame = NSRect(
            x: contentX,
            y: bounds.midY - ChromeMetrics.Browser.failureDetailOffsetY,
            width: contentWidth,
            height: ChromeMetrics.Browser.failureDetailHeight
        )
        reloadButton.frame = NSRect(
            x: (bounds.width - buttonSize.width) / 2,
            y: bounds.midY - ChromeMetrics.Browser.failureButtonOffsetY,
            width: buttonSize.width,
            height: max(ChromeMetrics.Browser.failureButtonMinHeight, buttonSize.height)
        )
    }

    @objc private func performReload(_ sender: Any?) {
        onReload?()
    }
}
