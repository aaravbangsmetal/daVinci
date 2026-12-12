import AppKit
import Foundation

/// The app's About window in the standard macOS About layout: the generic app
/// icon in the left column; the large name, the version lines and one small
/// paragraph (description and copyright) in the right column; and the
/// contributing-guide and
/// star actions at its bottom trailing edge. The content runs under the
/// transparent title bar, so there is no separate title band.
@MainActor
public final class AboutWindowController: NSWindowController {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: AboutPanel.applicationName)
    private let versionLabel = NSTextField(labelWithString: "")
    private let serverLabel = NSTextField(labelWithString: "")
    private let versionStack = NSStackView()
    private let paragraphLabel = NSTextField(wrappingLabelWithString: "")
    private let textStack = NSStackView()
    private let contributingButton = NSButton()
    private let starButton = NSButton()
    private let buttonRow = NSStackView()
    private let rightColumn = NSView()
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
            + [paragraphLabel.stringValue]
    }

    /// The version lines, in the order they are shown.
    public var displayedVersionTexts: [String] {
        var lines = [versionLabel.stringValue]
        if !serverLabel.isHidden {
            lines.append(serverLabel.stringValue)
        }
        return lines
    }

    public var paragraphText: String { paragraphLabel.stringValue }
    public var paragraphFont: NSFont? { paragraphLabel.font }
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
    public var paragraphFrameInContent: NSRect { frameInContent(paragraphLabel) }

    /// The number of lines the paragraph wraps to at its layout width.
    public var paragraphLineCount: Int {
        frameInContent(paragraphLabel).size == .zero ? 0 : Self.lineCount(
            of: paragraphLabel.stringValue,
            font: paragraphLabel.font ?? DesignTokens.Font.caption1,
            width: DesignTokens.About.textWidth
        )
    }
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
        configureVersionLabel(versionLabel)

        configureVersionLabel(serverLabel)
        serverLabel.stringValue = daemonVersion.map(AboutPanel.serverText(version:)) ?? ""
        serverLabel.isHidden = daemonVersion == nil

        // The description and the copyright are one small paragraph, so they
        // wrap together as one block.
        paragraphLabel.stringValue = AboutPanel.paragraphText()
        paragraphLabel.font = DesignTokens.Font.caption1
        paragraphLabel.textColor = DesignTokens.Text.secondary
        paragraphLabel.alignment = .left
        paragraphLabel.lineBreakMode = .byWordWrapping
        paragraphLabel.maximumNumberOfLines = 0
        paragraphLabel.preferredMaxLayoutWidth = DesignTokens.About.textWidth
        paragraphLabel.translatesAutoresizingMaskIntoConstraints = false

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

        // The version sits directly under the name.
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 0
        textStack.addArrangedSubview(nameLabel)
        textStack.addArrangedSubview(versionStack)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = DesignTokens.Space.m
        buttonRow.addArrangedSubview(contributingButton)
        buttonRow.addArrangedSubview(starButton)
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        rightColumn.translatesAutoresizingMaskIntoConstraints = false
        rightColumn.addSubview(textStack)
        rightColumn.addSubview(paragraphLabel)
        rightColumn.addSubview(buttonRow)

        let content = NSView()
        content.addSubview(iconView)
        content.addSubview(rightColumn)

        let about = DesignTokens.About.self
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: about.width),
            iconView.leadingAnchor.constraint(
                equalTo: content.leadingAnchor,
                constant: about.leading
            ),
            iconView.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            iconView.topAnchor.constraint(
                greaterThanOrEqualTo: content.topAnchor,
                constant: about.top
            ),
            iconView.bottomAnchor.constraint(
                lessThanOrEqualTo: content.bottomAnchor,
                constant: -about.bottom
            ),
            iconView.widthAnchor.constraint(equalToConstant: about.icon),
            iconView.heightAnchor.constraint(equalToConstant: about.icon),

            rightColumn.leadingAnchor.constraint(
                equalTo: iconView.trailingAnchor,
                constant: about.columnGap
            ),
            rightColumn.trailingAnchor.constraint(
                equalTo: content.trailingAnchor,
                constant: -about.trailing
            ),
            rightColumn.topAnchor.constraint(equalTo: content.topAnchor, constant: about.top),
            rightColumn.bottomAnchor.constraint(
                equalTo: content.bottomAnchor,
                constant: -about.bottom
            ),

            textStack.topAnchor.constraint(equalTo: rightColumn.topAnchor),
            textStack.leadingAnchor.constraint(equalTo: rightColumn.leadingAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: rightColumn.trailingAnchor),

            paragraphLabel.topAnchor.constraint(
                equalTo: textStack.bottomAnchor,
                constant: about.versionToText
            ),
            paragraphLabel.leadingAnchor.constraint(equalTo: rightColumn.leadingAnchor),
            paragraphLabel.widthAnchor.constraint(equalToConstant: about.textWidth),

            buttonRow.topAnchor.constraint(
                equalTo: paragraphLabel.bottomAnchor,
                constant: about.textToButtons
            ),
            buttonRow.trailingAnchor.constraint(equalTo: rightColumn.trailingAnchor),
            buttonRow.leadingAnchor.constraint(greaterThanOrEqualTo: rightColumn.leadingAnchor),
            buttonRow.bottomAnchor.constraint(equalTo: rightColumn.bottomAnchor),
        ])
        window.contentView = content
        resizeToContent()
    }

    private func configureVersionLabel(_ label: NSTextField) {
        label.font = DesignTokens.Font.body
        label.textColor = DesignTokens.Text.secondary
        label.alignment = .left
        label.maximumNumberOfLines = 1
    }

    /// Lines `text` wraps to in `font` at `width`, as a wrapping label lays
    /// it out.
    private static func lineCount(of text: String, font: NSFont, width: CGFloat) -> Int {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let manager = NSLayoutManager()
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var lines = 0
        var index = 0
        let glyphs = manager.numberOfGlyphs
        while index < glyphs {
            var range = NSRange()
            manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
            index = NSMaxRange(range)
            lines += 1
        }
        return lines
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
