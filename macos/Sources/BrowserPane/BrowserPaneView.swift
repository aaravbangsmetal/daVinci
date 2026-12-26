import AppKit
import ChromeMetrics

/// Commands the toolbar and find bar send to the pane controller.
public enum BrowserPaneAction: Equatable, Sendable {
    case back
    case forward
    case reload
    case submitAddress(String)
    case find
    case findNext(String)
    case findPrevious(String)
    case closeFind
    case zoomIn
    case zoomOut
    case zoomReset
    case inspector
    case openExternal
    case dismissLimits
    case revealDownloads
}

/// What the controls should show for the current page.
public struct BrowserPaneUIState: Equatable, Sendable {
    public var addressText: String
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var isLoading: Bool
    public var zoomPercent: Int
    public var findVisible: Bool
    public var isInspectable: Bool
    public var hasAddress: Bool
    public var limitsVisible: Bool
    public var limitsText: String
    public var downloadsVisible: Bool
    public var downloadsDestination: String
    public var downloadsSummary: String?

    public init(
        addressText: String = "",
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        isLoading: Bool = false,
        zoomPercent: Int = 100,
        findVisible: Bool = false,
        isInspectable: Bool = true,
        hasAddress: Bool = false,
        limitsVisible: Bool = false,
        limitsText: String = BrowserLimitations.detail,
        downloadsVisible: Bool = false,
        downloadsDestination: String = "",
        downloadsSummary: String? = nil
    ) {
        self.addressText = addressText
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.isLoading = isLoading
        self.zoomPercent = zoomPercent
        self.findVisible = findVisible
        self.isInspectable = isInspectable
        self.hasAddress = hasAddress
        self.limitsVisible = limitsVisible
        self.limitsText = limitsText
        self.downloadsVisible = downloadsVisible
        self.downloadsDestination = downloadsDestination
        self.downloadsSummary = downloadsSummary
    }
}

/// AppKit view for a browser pane: toolbar, address, find bar and page host.
///
/// The view knows nothing about WebKit. It sends named actions and displays
/// the state the controller gives it, so it can host any `BrowserPage`.
@MainActor
public final class BrowserPaneView: NSView, NSTextFieldDelegate {
    public var onAction: ((BrowserPaneAction) -> Void)?

    public let backButton: NSButton
    public let forwardButton: NSButton
    public let reloadButton: NSButton
    public let addressField: NSTextField
    public let findButton: NSButton
    public let zoomOutButton: NSButton
    public let zoomInButton: NSButton
    public let inspectorButton: NSButton
    public let openExternalButton: NSButton

    public let findBar: NSVisualEffectView
    public let findField: NSTextField
    public let findStatusLabel: NSTextField
    public let findPreviousButton: NSButton
    public let findNextButton: NSButton
    public let findDoneButton: NSButton

    public let limitsBar: NSVisualEffectView
    public let limitsLabel: NSTextField
    public let limitsOpenExternalButton: NSButton
    public let limitsDismissButton: NSButton

    public let downloadsBar: NSVisualEffectView
    public let downloadsSummaryLabel: NSTextField
    public let downloadsDestinationLabel: NSTextField
    public let downloadsRevealButton: NSButton

    public let contentContainer: NSView
    public let failureOverlay: BrowserPaneFailureOverlay

    public private(set) var state = BrowserPaneUIState()

    private let rootStack = NSStackView()

    public init() {
        backButton = Self.toolbarButton(symbol: "chevron.left", label: "Back")
        forwardButton = Self.toolbarButton(symbol: "chevron.right", label: "Forward")
        reloadButton = Self.toolbarButton(symbol: "arrow.clockwise", label: "Reload")
        findButton = Self.toolbarButton(symbol: "magnifyingglass", label: "Find in page")
        zoomOutButton = Self.toolbarButton(symbol: "minus.magnifyingglass", label: "Zoom out")
        zoomInButton = Self.toolbarButton(symbol: "plus.magnifyingglass", label: "Zoom in")
        inspectorButton = Self.toolbarButton(symbol: "ladybug", label: "Web Inspector")
        openExternalButton = Self.toolbarButton(symbol: "safari", label: "Open in default browser")

        addressField = NSTextField()
        addressField.placeholderString = "Enter an address"
        addressField.lineBreakMode = .byTruncatingTail
        addressField.setAccessibilityLabel("Address")

        findBar = NSVisualEffectView()
        findField = NSTextField()
        findField.placeholderString = "Find in page"
        findField.setAccessibilityLabel("Find in page")
        findStatusLabel = NSTextField(labelWithString: "")
        findStatusLabel.font = NSFont.preferredFont(forTextStyle: .subheadline)
        findStatusLabel.textColor = .secondaryLabelColor
        findPreviousButton = NSButton(title: "Previous", target: nil, action: nil)
        findNextButton = NSButton(title: "Next", target: nil, action: nil)
        findDoneButton = NSButton(title: "Done", target: nil, action: nil)

        limitsBar = NSVisualEffectView()
        limitsLabel = NSTextField(wrappingLabelWithString: "")
        limitsOpenExternalButton = NSButton(
            title: BrowserLimitations.openExternalTitle,
            target: nil,
            action: nil
        )
        limitsDismissButton = NSButton(
            title: BrowserLimitations.dismissTitle,
            target: nil,
            action: nil
        )

        downloadsBar = NSVisualEffectView()
        downloadsSummaryLabel = NSTextField(labelWithString: "")
        downloadsDestinationLabel = NSTextField(labelWithString: "")
        downloadsRevealButton = NSButton(title: "Show in Finder", target: nil, action: nil)

        contentContainer = NSView()
        failureOverlay = BrowserPaneFailureOverlay()

        super.init(frame: .zero)

        wantsLayer = true

        rootStack.orientation = .vertical
        rootStack.spacing = 0
        rootStack.distribution = .fill
        rootStack.alignment = .width
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        buildToolbar()
        buildLimitsBar()
        buildDownloadsBar()
        buildFindBar()
        buildContent()

        findBar.isHidden = true
        apply(state)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    public func apply(_ newState: BrowserPaneUIState) {
        state = newState

        backButton.isEnabled = newState.canGoBack
        forwardButton.isEnabled = newState.canGoForward
        reloadButton.isEnabled = newState.hasAddress || newState.isLoading
        findButton.isEnabled = newState.hasAddress
        zoomOutButton.isEnabled = newState.hasAddress
        zoomInButton.isEnabled = newState.hasAddress
        inspectorButton.isEnabled = newState.hasAddress
        inspectorButton.state = newState.isInspectable ? .on : .off
        openExternalButton.isEnabled = newState.hasAddress
        findBar.isHidden = !newState.findVisible

        limitsBar.isHidden = !newState.limitsVisible
        limitsLabel.stringValue = newState.limitsText
        limitsOpenExternalButton.isEnabled = newState.hasAddress

        downloadsBar.isHidden = !newState.downloadsVisible
        downloadsSummaryLabel.stringValue = newState.downloadsSummary ?? ""
        downloadsSummaryLabel.isHidden = newState.downloadsSummary == nil
        downloadsDestinationLabel.stringValue = newState.downloadsDestination
        downloadsRevealButton.isEnabled = newState.downloadsVisible

        if addressField.currentEditor() == nil {
            addressField.stringValue = newState.addressText
        }

        zoomInButton.toolTip = "Zoom in (\(newState.zoomPercent)%)"
        zoomOutButton.toolTip = "Zoom out (\(newState.zoomPercent)%)"
        inspectorButton.toolTip = newState.isInspectable
            ? "Web Inspector is enabled; right-click a page element to inspect"
            : "Click to enable the Web Inspector"
    }

    public func showFailure(_ failure: BrowserPaneFailure) {
        failureOverlay.apply(failure)
        failureOverlay.frame = contentContainer.bounds
    }

    public func setFindStatus(_ text: String) {
        findStatusLabel.stringValue = text
        findStatusLabel.setAccessibilityLabel(text.isEmpty ? "Find result" : text)
    }

    public func focusFindField() {
        window?.makeFirstResponder(findField)
    }

    public func focusAddressField() {
        window?.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
    }

    private func buildToolbar() {
        let toolbar = NSStackView()
        toolbar.orientation = .horizontal
        toolbar.spacing = ChromeMetrics.Browser.toolbarSpacing
        toolbar.edgeInsets = ChromeMetrics.Browser.toolbarInsets
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.setHuggingPriority(.defaultHigh, for: .vertical)

        for button in [backButton, forwardButton, reloadButton, findButton] {
            toolbar.addArrangedSubview(button)
        }
        addressField.translatesAutoresizingMaskIntoConstraints = false
        addressField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addressField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolbar.addArrangedSubview(addressField)
        for button in [zoomOutButton, zoomInButton, inspectorButton, openExternalButton] {
            toolbar.addArrangedSubview(button)
        }

        rootStack.addArrangedSubview(toolbar)

        backButton.target = self
        backButton.action = #selector(goBack(_:))
        forwardButton.target = self
        forwardButton.action = #selector(goForward(_:))
        reloadButton.target = self
        reloadButton.action = #selector(reload(_:))
        findButton.target = self
        findButton.action = #selector(showFind(_:))
        zoomInButton.target = self
        zoomInButton.action = #selector(zoomIn(_:))
        zoomOutButton.target = self
        zoomOutButton.action = #selector(zoomOut(_:))
        inspectorButton.target = self
        inspectorButton.action = #selector(toggleInspector(_:))
        openExternalButton.target = self
        openExternalButton.action = #selector(openExternal(_:))

        addressField.target = self
        addressField.action = #selector(submitAddress(_:))
        addressField.delegate = self
    }

    private func buildLimitsBar() {
        limitsBar.material = .contentBackground
        limitsBar.blendingMode = .withinWindow
        limitsBar.state = .followsWindowActiveState
        limitsBar.translatesAutoresizingMaskIntoConstraints = false

        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.12).cgColor
        tint.translatesAutoresizingMaskIntoConstraints = false
        limitsBar.addSubview(tint)
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: limitsBar.leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: limitsBar.trailingAnchor),
            tint.topAnchor.constraint(equalTo: limitsBar.topAnchor),
            tint.bottomAnchor.constraint(equalTo: limitsBar.bottomAnchor),
        ])

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = ChromeMetrics.Space.m
        stack.edgeInsets = ChromeMetrics.Browser.limitsBarInsets
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: BrowserLimitations.title)
        title.font = NSFont.preferredFont(forTextStyle: .headline)
        title.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(title)

        limitsLabel.font = NSFont.preferredFont(forTextStyle: .subheadline)
        limitsLabel.textColor = .secondaryLabelColor
        limitsLabel.maximumNumberOfLines = 2
        limitsLabel.lineBreakMode = .byWordWrapping
        // Chrome prose takes the arrow; only editable text takes the I-beam.
        limitsLabel.isSelectable = false
        limitsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        limitsLabel.setAccessibilityLabel(BrowserLimitations.title)
        stack.addArrangedSubview(limitsLabel)

        limitsOpenExternalButton.bezelStyle = .inline
        limitsOpenExternalButton.target = self
        limitsOpenExternalButton.action = #selector(openExternal(_:))
        limitsOpenExternalButton.toolTip = BrowserLimitations.passkeyHelp
        limitsOpenExternalButton.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(limitsOpenExternalButton)

        limitsDismissButton.bezelStyle = .inline
        limitsDismissButton.target = self
        limitsDismissButton.action = #selector(dismissLimits(_:))
        limitsDismissButton.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(limitsDismissButton)

        limitsBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: limitsBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: limitsBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: limitsBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: limitsBar.bottomAnchor),
            limitsBar.heightAnchor.constraint(greaterThanOrEqualToConstant: ChromeMetrics.Browser.limitsBarMinHeight),
        ])
        rootStack.addArrangedSubview(limitsBar)
    }

    private func buildDownloadsBar() {
        downloadsBar.material = .headerView
        downloadsBar.blendingMode = .withinWindow
        downloadsBar.state = .followsWindowActiveState
        downloadsBar.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = ChromeMetrics.Space.m
        stack.edgeInsets = ChromeMetrics.Browser.barInsets
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Downloads")
        title.font = NSFont.preferredFont(forTextStyle: .headline)
        title.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(title)

        downloadsSummaryLabel.font = NSFont.preferredFont(forTextStyle: .subheadline)
        downloadsSummaryLabel.lineBreakMode = .byTruncatingMiddle
        downloadsSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(downloadsSummaryLabel)

        downloadsDestinationLabel.font = NSFont.preferredFont(forTextStyle: .subheadline)
        downloadsDestinationLabel.textColor = .secondaryLabelColor
        downloadsDestinationLabel.lineBreakMode = .byTruncatingMiddle
        downloadsDestinationLabel.setContentHuggingPriority(.required, for: .horizontal)
        downloadsDestinationLabel.setAccessibilityLabel("Download destination")
        stack.addArrangedSubview(downloadsDestinationLabel)

        downloadsRevealButton.bezelStyle = .inline
        downloadsRevealButton.target = self
        downloadsRevealButton.action = #selector(revealDownloads(_:))
        downloadsRevealButton.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(downloadsRevealButton)

        downloadsBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: downloadsBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: downloadsBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: downloadsBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: downloadsBar.bottomAnchor),
            downloadsBar.heightAnchor.constraint(equalToConstant: ChromeMetrics.Browser.downloadsBarHeight),
        ])
        rootStack.addArrangedSubview(downloadsBar)
    }

    private func buildFindBar() {
        findBar.material = .headerView
        findBar.blendingMode = .withinWindow
        findBar.state = .followsWindowActiveState
        findBar.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = ChromeMetrics.Space.m
        stack.edgeInsets = ChromeMetrics.Browser.barInsets
        stack.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "Find")
        label.font = NSFont.preferredFont(forTextStyle: .headline)
        stack.addArrangedSubview(label)

        findField.translatesAutoresizingMaskIntoConstraints = false
        findField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        findField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        findField.delegate = self
        findField.target = self
        findField.action = #selector(findNext(_:))
        stack.addArrangedSubview(findField)

        findStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        findStatusLabel.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(findStatusLabel)

        findPreviousButton.target = self
        findPreviousButton.action = #selector(findPrevious(_:))
        findNextButton.target = self
        findNextButton.action = #selector(findNextButtonAction(_:))
        findDoneButton.target = self
        findDoneButton.action = #selector(closeFind(_:))
        for button in [findPreviousButton, findNextButton, findDoneButton] {
            button.bezelStyle = .inline
            stack.addArrangedSubview(button)
        }

        findBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: findBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: findBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: findBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: findBar.bottomAnchor),
            findBar.heightAnchor.constraint(equalToConstant: ChromeMetrics.Browser.findBarHeight),
        ])
        rootStack.addArrangedSubview(findBar)
    }

    private func buildContent() {
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.wantsLayer = true
        contentContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        contentContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        rootStack.addArrangedSubview(contentContainer)

        failureOverlay.frame = contentContainer.bounds
        failureOverlay.autoresizingMask = [.width, .height]
        contentContainer.addSubview(failureOverlay)
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        if control === findField, commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onAction?(.closeFind)
            return true
        }
        return false
    }

    @objc private func goBack(_ sender: Any?) { onAction?(.back) }
    @objc private func goForward(_ sender: Any?) { onAction?(.forward) }
    @objc private func reload(_ sender: Any?) { onAction?(.reload) }
    @objc private func showFind(_ sender: Any?) { onAction?(.find) }
    @objc private func zoomIn(_ sender: Any?) { onAction?(.zoomIn) }
    @objc private func zoomOut(_ sender: Any?) { onAction?(.zoomOut) }
    @objc private func toggleInspector(_ sender: Any?) { onAction?(.inspector) }
    @objc private func openExternal(_ sender: Any?) { onAction?(.openExternal) }
    @objc private func dismissLimits(_ sender: Any?) { onAction?(.dismissLimits) }
    @objc private func revealDownloads(_ sender: Any?) { onAction?(.revealDownloads) }

    @objc private func submitAddress(_ sender: Any?) {
        onAction?(.submitAddress(addressField.stringValue))
    }

    @objc private func findNext(_ sender: Any?) {
        onAction?(.findNext(findField.stringValue))
    }

    @objc private func findNextButtonAction(_ sender: Any?) {
        onAction?(.findNext(findField.stringValue))
    }

    @objc private func findPrevious(_ sender: Any?) {
        onAction?(.findPrevious(findField.stringValue))
    }

    @objc private func closeFind(_ sender: Any?) {
        onAction?(.closeFind)
    }

    private static func toolbarButton(symbol: String, label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        let button = NSButton(image: image ?? NSImage(), target: nil, action: nil)
        button.bezelStyle = .texturedRounded
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: ChromeMetrics.Browser.toolbarButtonMinWidth).isActive = true
        return button
    }
}
