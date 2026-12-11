import AppKit
import Foundation

/// The app's About window: the generic icon, the name, the bundle's short
/// version, the running daemon's version when it reports one, a release-notes
/// link and one copy action. There is no paragraph, licence line or repository
/// button.
@MainActor
public final class AboutWindowController: NSWindowController {
    private let nameLabel = NSTextField(labelWithString: AboutPanel.applicationName)
    private let versionLabel = NSTextField(labelWithString: "")
    private let serverLabel = NSTextField(labelWithString: "")
    private let releaseNotesButton = NSButton()
    private let copyButton = NSButton()
    private let pasteboard: NSPasteboard
    private let releaseNotesURL: URL?
    private let openReleaseNotes: @MainActor (URL) -> Void
    private var linkTrackingArea: NSTrackingArea?
    private var hasBeenShown = false
    private var daemonVersion: String?

    /// `daemonVersion` is injected by tests and by the app after it reads the
    /// running daemon's status file. Nil leaves the row out.
    public init(
        clientVersion: String,
        daemonVersion: String? = nil,
        bundle: Bundle = .main,
        releaseNotesURL: URL? = AppLinks.releaseNotes,
        pasteboard: NSPasteboard = .general,
        openReleaseNotes: (@MainActor (URL) -> Void)? = nil
    ) {
        self.daemonVersion = Self.cleaned(daemonVersion)
        self.releaseNotesURL = releaseNotesURL
        self.pasteboard = pasteboard
        self.openReleaseNotes = openReleaseNotes ?? { url in
            NSWorkspace.shared.open(url)
        }
        let window = AboutWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = ""
        window.titleVisibility = .hidden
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
    }

    /// The version lines Copy writes, in the order they are shown.
    public var displayedVersionTexts: [String] {
        var lines = [versionLabel.stringValue]
        if !serverLabel.isHidden {
            lines.append(serverLabel.stringValue)
        }
        return lines
    }

    public var copiedVersionText: String {
        displayedVersionTexts.joined(separator: "\n")
    }

    public var hasServerLine: Bool { !serverLabel.isHidden }
    public var releaseNotesButtonTitle: String { releaseNotesButton.title }
    public var releaseNotesButtonRole: NSAccessibility.Role? {
        releaseNotesButton.accessibilityRole()
    }
    public var linkTarget: URL? { releaseNotesURL }
    public var copyButtonTitle: String { copyButton.title }
    public var copyButtonImage: NSImage? { copyButton.image }

    /// Runs the same actions the user's clicks run.
    public func performReleaseNotesAction() {
        releaseNotesButton.performClick(nil)
    }

    public func performCopyAction() {
        copyButton.performClick(nil)
    }

    // MARK: - Content

    private func buildContent(clientVersion: String, bundle: Bundle) {
        guard let window else { return }

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: DesignTokens.About.icon),
            icon.heightAnchor.constraint(equalToConstant: DesignTokens.About.icon),
        ])
        icon.setAccessibilityHidden(true)

        nameLabel.font = DesignTokens.Font.aboutTitle
        nameLabel.textColor = DesignTokens.Text.primary
        nameLabel.alignment = .center

        versionLabel.stringValue = AboutPanel.versionText(
            clientVersion: clientVersion,
            bundle: bundle
        )
        versionLabel.font = DesignTokens.Font.callout
        versionLabel.textColor = DesignTokens.Text.secondary
        versionLabel.alignment = .center

        serverLabel.font = DesignTokens.Font.callout
        serverLabel.textColor = DesignTokens.Text.secondary
        serverLabel.alignment = .center
        serverLabel.stringValue = daemonVersion.map(AboutPanel.serverText(version:)) ?? ""
        serverLabel.isHidden = daemonVersion == nil

        releaseNotesButton.title = "What's new"
        releaseNotesButton.isBordered = false
        releaseNotesButton.font = DesignTokens.Font.callout
        releaseNotesButton.contentTintColor = DesignTokens.Text.link
        releaseNotesButton.target = self
        releaseNotesButton.action = #selector(openReleaseNotesPage(_:))
        releaseNotesButton.isHidden = releaseNotesURL == nil
        releaseNotesButton.setAccessibilityRole(.link)
        releaseNotesButton.setAccessibilityLabel("What's new")
        releaseNotesButton.toolTip = "Open the daVinci release notes"
        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        releaseNotesButton.addTrackingArea(tracking)
        linkTrackingArea = tracking

        copyButton.title = "Copy Version Info"
        copyButton.bezelStyle = .push
        copyButton.controlSize = .regular
        copyButton.image = NSImage(
            systemSymbolName: "doc.on.doc",
            accessibilityDescription: nil
        )
        copyButton.imagePosition = .imageLeading
        copyButton.imageHugsTitle = true
        copyButton.target = self
        copyButton.action = #selector(copyVersionInfo(_:))
        copyButton.setAccessibilityLabel("Copy Version Info")
        copyButton.toolTip = "Copy the app and server versions"

        let stack = NSStackView(views: [
            icon, nameLabel, versionLabel, serverLabel, releaseNotesButton, copyButton,
        ])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = DesignTokens.Space.xxs
        stack.setCustomSpacing(DesignTokens.Space.l, after: icon)
        stack.setCustomSpacing(DesignTokens.Space.xs, after: nameLabel)
        stack.setCustomSpacing(DesignTokens.Space.m, after: versionLabel)
        stack.setCustomSpacing(DesignTokens.Space.m, after: serverLabel)
        stack.setCustomSpacing(DesignTokens.Space.l, after: releaseNotesButton)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        let padding = DesignTokens.Space.xxl
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: DesignTokens.About.width),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: padding),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -padding),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: padding),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -padding),
        ])
        window.contentView = content
        resizeToContent()
    }

    /// Size the window to its content while keeping its centre, so the row
    /// that arrives after the daemon answers never moves the window.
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

    // MARK: - Actions

    @objc private func openReleaseNotesPage(_ sender: Any?) {
        guard let releaseNotesURL else { return }
        openReleaseNotes(releaseNotesURL)
    }

    @objc private func copyVersionInfo(_ sender: Any?) {
        pasteboard.clearContents()
        pasteboard.setString(copiedVersionText, forType: .string)
    }

    // MARK: - Pointer

    public override func mouseEntered(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    public override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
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
