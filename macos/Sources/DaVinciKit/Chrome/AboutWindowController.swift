import AppKit
import Foundation

/// The app's About window: icon, name, version, the local daemon's version
/// when it reports one, and one action that opens the repository page. It is
/// a small titled window; there is no paragraph, licence line or copy action.
@MainActor
public final class AboutWindowController: NSWindowController {
    private let nameLabel = NSTextField(labelWithString: AboutPanel.applicationName)
    private let versionLabel = NSTextField(labelWithString: "")
    private let daemonLabel = NSTextField(labelWithString: "")
    private let repositoryButton = NSButton()
    private let openRepository: () -> Void
    private var hasBeenShown = false
    private var daemonVersion: String?

    /// `daemonVersion` is injected by tests and by the app after it reads the
    /// running daemon's status file. Nil leaves the line out.
    public init(
        clientVersion: String,
        daemonVersion: String? = nil,
        bundle: Bundle = .main,
        openRepository: (() -> Void)? = nil
    ) {
        self.daemonVersion = daemonVersion
        self.openRepository = openRepository ?? {
            guard let url = AppLinks.repository else { return }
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

    /// Read the local daemon's version off the main thread and show the line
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
        guard daemonVersion != version else { return }
        daemonVersion = version
        daemonLabel.stringValue = version.map { "davincid \($0)" } ?? ""
        daemonLabel.isHidden = version == nil
        resizeToContent()
    }

    /// Exposed for checks: every line the window shows, top to bottom.
    public var displayedTexts: [String] {
        var texts = [nameLabel.stringValue, versionLabel.stringValue]
        if !daemonLabel.isHidden {
            texts.append(daemonLabel.stringValue)
        }
        return texts
    }

    public var repositoryButtonTitle: String { repositoryButton.title }
    public var repositoryButtonImage: NSImage? { repositoryButton.image }
    public var hasDaemonLine: Bool { !daemonLabel.isHidden }

    /// Exposed for checks: run the same action the user's click runs.
    public func performRepositoryAction() {
        repositoryButton.performClick(nil)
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

        daemonLabel.font = DesignTokens.Font.caption1
        daemonLabel.textColor = DesignTokens.Text.secondary
        daemonLabel.alignment = .center
        daemonLabel.stringValue = daemonVersion.map { "davincid \($0)" } ?? ""
        daemonLabel.isHidden = daemonVersion == nil

        repositoryButton.title = "Star on GitHub"
        repositoryButton.bezelStyle = .push
        repositoryButton.controlSize = .regular
        repositoryButton.target = self
        repositoryButton.action = #selector(openRepositoryPage(_:))
        repositoryButton.image = NSImage(
            systemSymbolName: "star",
            accessibilityDescription: nil
        )
        repositoryButton.imagePosition = .imageLeading
        repositoryButton.setAccessibilityLabel("Star on GitHub")
        repositoryButton.toolTip = "Open the daVinci repository on GitHub"

        let stack = NSStackView(views: [
            icon, nameLabel, versionLabel, daemonLabel, repositoryButton,
        ])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = DesignTokens.Space.xxs
        stack.setCustomSpacing(DesignTokens.Space.l, after: icon)
        stack.setCustomSpacing(DesignTokens.Space.xs, after: nameLabel)
        stack.setCustomSpacing(DesignTokens.Space.xxs, after: versionLabel)
        stack.setCustomSpacing(DesignTokens.Space.xl, after: daemonLabel)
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

    private func resizeToContent() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        window.setContentSize(size)
    }

    @objc private func openRepositoryPage(_ sender: Any?) {
        openRepository()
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
