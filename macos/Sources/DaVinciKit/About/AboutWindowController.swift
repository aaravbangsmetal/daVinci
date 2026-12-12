import AppKit
import Foundation

/// The app's About window in the standard macOS About layout: the generic app
/// icon in the left column; the large name, the version lines, one description
/// and the copyright line in the right column; and the contributing-guide and
/// star actions at its bottom trailing edge. The content runs under the
/// transparent title bar, so there is no separate title band.
@MainActor
public final class AboutWindowController: NSWindowController {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: AboutPanel.applicationName)
    private let versionLabel = NSTextField(labelWithString: "")
    private let serverLabel = NSTextField(labelWithString: "")
    private let versionStack = NSStackView()
    private let descriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let copyrightLabel = NSTextField(labelWithString: "")
    private let textStack = NSStackView()
    private let contributingButton = NSButton()
    private let starButton = NSButton()
    private let buttonRow = NSStackView()
    private let rightColumn = NSView()
    private let spacer = NSView()
    private let repositoryURL: URL?
    private let openURL: @MainActor (URL) -> Void
    private var hasBeenShown = false
    private var daemonVersion: String?

    /// `daemonVersion` is injected by tests and by the app after it reads the
    /// running daemon's status file. Nil leaves the row out. `openURL` is
    /// injected by tests; the app opens links in the default browser.
    public init(
        clientVersion: String,
        daemonVersion: String? = nil,
        bundle: Bundle = .main,
        repositoryURL: URL? = AppLinks.repository,
        openURL: (@MainActor (URL) -> Void)? = nil
    ) {
        self.daemonVersion = Self.cleaned(daemonVersion)
        self.repositoryURL = repositoryURL
        self.openURL = openURL ?? { url in
            NSWorkspace.shared.open(url)
        }
        let window = AboutWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = ""
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.identifier = NSUserInterfaceItemIdentifier("about")
        super.init(window: window)

        buildContent(clientVersion: clientVersion, bundle: bundle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Show the one About window. It is centred the first time and keeps its
    /// place after that.
    public func show() {
        guard let window else { return }
        if !hasBeenShown {
            window.center()
            hasBeenShown = true
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Read the local daemon's version off the main thread and show the row
    /// only when the daemon reports one.
    public func loadDaemonVersion() {
        Task { [weak self] in
            let version = await Task.detached(priority: .userInitiated) {
                AboutPanel.localDaemonVersion()
            }.value
            self?.setDaemonVersion(version)
        }
    }

    private func setDaemonVersion(_ version: String?) {
        let cleaned = Self.cleaned(version)
        guard daemonVersion != cleaned else { return }
        daemonVersion = cleaned
        serverLabel.stringValue = cleaned.map(AboutPanel.serverText(version:)) ?? ""
        serverLabel.isHidden = cleaned == nil
        resizeToContent()
    }

    // MARK: - Values exposed for checks

    /// Every line the window shows, top to bottom.
    public var displayedTexts: [String] {
        [nameLabel.stringValue] + displayedVersionTexts
            + [descriptionLabel.stringValue, copyrightLabel.stringValue]
    }

    /// The version lines, in the order they are shown.
    public var displayedVersionTexts: [String] {
        var lines = [versionLabel.stringValue]
        if !serverLabel.isHidden {
            lines.append(serverLabel.stringValue)
        }
        return lines
    }

    public var descriptionText: String { descriptionLabel.stringValue }
    public var copyrightText: String { copyrightLabel.stringValue }
    public var hasServerLine: Bool { !serverLabel.isHidden }
    public var contributingButtonTitle: String { contributingButton.title }
    public var starButtonTitle: String { starButton.title }
    public var nameFont: NSFont? { nameLabel.font }
    public var versionColor: NSColor? { versionLabel.textColor }

    /// A standard push button accepts keyboard focus and Space activates it.
    public var buttonsAcceptKeyboardFocus: Bool {
        contributingButton.isEnabled
            && starButton.isEnabled
            && !contributingButton.refusesFirstResponder
            && !starButton.refusesFirstResponder
    }

    /// The content frames in the window content's coordinates. The checks use
    /// them to assert the wide two-column layout.
    public var contentSize: NSSize? { window?.contentView?.frame.size }
    public var iconFrameInContent: NSRect { frameInContent(iconView) }
    public var nameFrameInContent: NSRect { frameInContent(nameLabel) }
    public var versionFrameInContent: NSRect { frameInContent(versionLabel) }
    public var descriptionFrameInContent: NSRect { frameInContent(descriptionLabel) }
    public var copyrightFrameInContent: NSRect { frameInContent(copyrightLabel) }
    public var contributingButtonFrameInContent: NSRect { frameInContent(contributingButton) }
    public var starButtonFrameInContent: NSRect { frameInContent(starButton) }
    /// The buttons' alignment frames. AppKit draws the focus ring inside the
    /// button's frame, so the alignment rects are the ones that keep the row's
    /// spacing and margins.
    public var contributingButtonAlignmentFrameInContent: NSRect {
        alignmentFrameInContent(contributingButton)
    }
    public var starButtonAlignmentFrameInContent: NSRect {
        alignmentFrameInContent(starButton)
    }
    /// The action row's alignment frame. AppKit's push buttons draw a focus
    /// ring inside their frames, so the row is what sits on the margin.
    public var actionRowFrameInContent: NSRect { frameInContent(buttonRow) }

    /// Runs the same actions the user's clicks run.
    public func performContributingAction() {
        contributingButton.performClick(nil)
    }

    public func performStarAction() {
        starButton.performClick(nil)
    }

    // MARK: - Content

    private func buildContent(clientVersion: String, bundle: Bundle) {
        guard let window else { return }

        let margin = DesignTokens.Space.xxxl
        let columnGap = DesignTokens.Space.xxxl
        let columnWidth = DesignTokens.About.width - margin * 2
            - DesignTokens.About.icon - columnGap

        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setAccessibilityHidden(true)

        nameLabel.font = DesignTokens.Font.aboutTitle
        nameLabel.textColor = DesignTokens.Text.primary
        nameLabel.alignment = .left
        nameLabel.maximumNumberOfLines = 1

        versionLabel.stringValue = AboutPanel.versionText(
            clientVersion: clientVersion,
            bundle: bundle
        )
        configureSecondaryLabel(versionLabel)

        serverLabel.font = DesignTokens.Font.callout
        serverLabel.textColor = DesignTokens.Text.secondary
        serverLabel.alignment = .left
        serverLabel.maximumNumberOfLines = 1
        serverLabel.stringValue = daemonVersion.map(AboutPanel.serverText(version:)) ?? ""
        serverLabel.isHidden = daemonVersion == nil

        descriptionLabel.stringValue = AboutPanel.descriptionText
        configureSecondaryLabel(descriptionLabel)
        descriptionLabel.maximumNumberOfLines = 2
        descriptionLabel.lineBreakMode = .byWordWrapping
        descriptionLabel.preferredMaxLayoutWidth = columnWidth
        descriptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        copyrightLabel.stringValue = AboutPanel.copyrightText()
        copyrightLabel.font = DesignTokens.Font.caption1
        copyrightLabel.textColor = DesignTokens.Text.secondary
        copyrightLabel.alignment = .left
        copyrightLabel.maximumNumberOfLines = 1
        copyrightLabel.lineBreakMode = .byTruncatingTail

        contributingButton.title = "Contributing Guide"
        configure(contributingButton, action: #selector(openContributingGuide(_:)))
        contributingButton.toolTip = "Open the contributing guide in your browser"
        contributingButton.isEnabled = repositoryURL != nil

        starButton.title = "Star on GitHub"
        configure(starButton, action: #selector(starRepository(_:)))
        starButton.toolTip = "Open the daVinci repository in your browser"
        starButton.isEnabled = repositoryURL != nil

        versionStack.orientation = .vertical
        versionStack.alignment = .leading
        versionStack.spacing = DesignTokens.Space.xxs
        versionStack.addArrangedSubview(versionLabel)
        versionStack.addArrangedSubview(serverLabel)

        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = DesignTokens.Space.xxs
        textStack.addArrangedSubview(nameLabel)
        textStack.addArrangedSubview(versionStack)
        textStack.addArrangedSubview(descriptionLabel)
        textStack.addArrangedSubview(copyrightLabel)
        textStack.setCustomSpacing(0, after: nameLabel)
        textStack.setCustomSpacing(DesignTokens.Space.xl, after: versionStack)
        textStack.setCustomSpacing(DesignTokens.Space.s, after: descriptionLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = DesignTokens.Space.m
        buttonRow.addArrangedSubview(contributingButton)
        buttonRow.addArrangedSubview(starButton)
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        rightColumn.translatesAutoresizingMaskIntoConstraints = false
        rightColumn.addSubview(textStack)
        rightColumn.addSubview(buttonRow)

        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        rightColumn.addSubview(spacer)

        let content = NSView()
        content.addSubview(iconView)
        content.addSubview(rightColumn)

        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: DesignTokens.About.width),
            iconView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            iconView.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            iconView.topAnchor.constraint(
                greaterThanOrEqualTo: content.topAnchor,
                constant: margin
            ),
            iconView.bottomAnchor.constraint(
                lessThanOrEqualTo: content.bottomAnchor,
                constant: -margin
            ),
            iconView.widthAnchor.constraint(equalToConstant: DesignTokens.About.icon),
            iconView.heightAnchor.constraint(equalToConstant: DesignTokens.About.icon),

            rightColumn.leadingAnchor.constraint(
                equalTo: iconView.trailingAnchor,
                constant: columnGap
            ),
            rightColumn.trailingAnchor.constraint(
                equalTo: content.trailingAnchor,
                constant: -margin
            ),
            rightColumn.topAnchor.constraint(equalTo: content.topAnchor, constant: margin),
            rightColumn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -margin),

            textStack.topAnchor.constraint(equalTo: rightColumn.topAnchor),
            textStack.leadingAnchor.constraint(equalTo: rightColumn.leadingAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: rightColumn.trailingAnchor),

            descriptionLabel.widthAnchor.constraint(lessThanOrEqualToConstant: columnWidth),

            buttonRow.trailingAnchor.constraint(equalTo: rightColumn.trailingAnchor),
            buttonRow.leadingAnchor.constraint(greaterThanOrEqualTo: rightColumn.leadingAnchor),
            buttonRow.bottomAnchor.constraint(equalTo: rightColumn.bottomAnchor),

            spacer.topAnchor.constraint(equalTo: textStack.bottomAnchor),
            spacer.bottomAnchor.constraint(equalTo: buttonRow.topAnchor),
            spacer.leadingAnchor.constraint(equalTo: rightColumn.leadingAnchor),
            spacer.trailingAnchor.constraint(equalTo: rightColumn.trailingAnchor),
            spacer.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.Space.l),
        ])
        window.contentView = content
        resizeToContent()
    }

    private func configureSecondaryLabel(_ label: NSTextField) {
        label.font = DesignTokens.Font.callout
        label.textColor = DesignTokens.Text.secondary
        label.alignment = .left
    }

    private func configure(_ button: NSButton, action: Selector) {
        button.bezelStyle = .push
        button.controlSize = .regular
        button.target = self
        button.action = action
        button.setAccessibilityLabel(button.title)
    }

    /// Size the window to its content while keeping its centre. The icon sets
    /// the minimum height; a daemon version line can make the right column a
    /// little taller.
    private func resizeToContent() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let oldFrame = window.frame
        window.setContentSize(size)
        let delta = window.frame.height - oldFrame.height
        guard abs(delta) > 0.5 else { return }
        window.setFrameOrigin(NSPoint(
            x: oldFrame.origin.x,
            y: oldFrame.origin.y - delta / 2
        ))
    }

    private func frameInContent(_ view: NSView) -> NSRect {
        guard let content = window?.contentView else { return .zero }
        content.layoutSubtreeIfNeeded()
        return view.convert(view.bounds, to: content)
    }

    private func alignmentFrameInContent(_ view: NSView) -> NSRect {
        guard let content = window?.contentView, let superview = view.superview else {
            return .zero
        }
        content.layoutSubtreeIfNeeded()
        return superview.convert(view.alignmentRect(forFrame: view.frame), to: content)
    }

    // MARK: - Actions

    @objc private func openContributingGuide(_ sender: Any?) {
        guard let repositoryURL else { return }
        openURL(AppLinks.contributingGuide(repositoryURL: repositoryURL))
    }

    @objc private func starRepository(_ sender: Any?) {
        guard let repositoryURL else { return }
        openURL(repositoryURL)
    }

    private static func cleaned(_ version: String?) -> String? {
        guard let version else { return nil }
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The About window takes Escape as Close, in addition to its close button
/// and Command-W.
private final class AboutWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            performClose(nil)
            return
        }
        super.keyDown(with: event)
    }
}
