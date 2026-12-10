import AppKit

/// Remembers whether the first-run explanation has been shown. A small value
/// type over `UserDefaults`; tests pass a disposable suite so a run never
/// changes the user's real first-run state.
public struct FirstRunGate {
    public static let defaultsKey = "davinci.firstRun.completed"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isFirstRun: Bool {
        !defaults.bool(forKey: Self.defaultsKey)
    }

    public func complete() {
        defaults.set(true, forKey: Self.defaultsKey)
    }

    public func reset() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}

/// The first-run surface: a quiet, centred empty state. One sentence explains
/// the daemon/session model and one button starts a shell. It is not a
/// wizard and never asks the user to choose a profile, shell or directory.
///
/// While it is showing it takes keyboard focus, so Return starts the shell
/// instead of reaching a terminal that is not connected yet.
@MainActor
public final class FirstRunView: NSView {
    public let iconView = NSImageView()
    public let titleLabel = NSTextField(labelWithString: "Welcome to daVinci")
    public let detailLabel = NSTextField(wrappingLabelWithString: "")
    public let actionButton = NSButton(title: "Start a Shell", target: nil, action: nil)
    public let hintLabel = NSTextField(labelWithString: "or press \u{2318}N")
    public var onStart: (() -> Void)?

    private let stack = NSStackView()

    /// True while the welcome is on screen and has not been dismissed.
    public var isShowing: Bool { !isHidden && !isDismissing }

    private var isDismissing = false

    public init() {
        super.init(frame: .zero)
        wantsLayer = true

        iconView.image = NSApp?.applicationIconImage
            ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: DesignTokens.FirstRun.icon),
            iconView.heightAnchor.constraint(equalToConstant: DesignTokens.FirstRun.icon),
        ])

        titleLabel.font = NSFont.preferredFont(forTextStyle: .title1)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center

        detailLabel.stringValue = "Shells run in a small background daemon, so every "
            + "session keeps going when this window closes."
        detailLabel.font = NSFont.preferredFont(forTextStyle: .body)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.preferredMaxLayoutWidth = DesignTokens.FirstRun.textWidth
        detailLabel.isSelectable = false

        actionButton.bezelStyle = .push
        actionButton.controlSize = .large
        actionButton.keyEquivalent = "\r"
        actionButton.target = self
        actionButton.action = #selector(startPressed(_:))
        actionButton.setAccessibilityLabel("Start a Shell")
        actionButton.setAccessibilityHelp(
            "Creates a shell in the daemon and attaches this window to it."
        )

        hintLabel.font = NSFont.preferredFont(forTextStyle: .subheadline)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        hintLabel.setAccessibilityElement(false)

        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = DesignTokens.Space.s
        for view in [iconView, titleLabel, detailLabel, actionButton, hintLabel] as [NSView] {
            stack.addArrangedSubview(view)
        }
        stack.setCustomSpacing(DesignTokens.FirstRun.iconToTitle, after: iconView)
        stack.setCustomSpacing(DesignTokens.FirstRun.detailToButton, after: detailLabel)
        stack.setCustomSpacing(DesignTokens.FirstRun.buttonToHint, after: actionButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            // Optically centred: a little above the true middle.
            stack.centerYAnchor.constraint(
                equalTo: centerYAnchor,
                constant: -DesignTokens.FirstRun.centerOffset
            ),
            stack.widthAnchor.constraint(
                lessThanOrEqualTo: widthAnchor,
                constant: -DesignTokens.FirstRun.horizontalMargin
            ),
            detailLabel.widthAnchor.constraint(
                lessThanOrEqualToConstant: DesignTokens.FirstRun.textWidth
            ),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Welcome to daVinci")
        setAccessibilityValue(detailLabel.stringValue)
        setAccessibilityHelp("Start a Shell creates a shell in the daemon and attaches this window.")
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    public override var acceptsFirstResponder: Bool { isShowing }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    public override var isOpaque: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfShowing()
    }

    public override func keyDown(with event: NSEvent) {
        // Return and keypad Enter; the button's key equivalent covers the
        // case where another view kept focus.
        if event.keyCode == 36 || event.keyCode == 76 {
            start()
            return
        }
        super.keyDown(with: event)
    }

    public func show() {
        let wasHidden = isHidden
        isDismissing = false
        isHidden = false
        needsLayout = true
        needsDisplay = true
        if wasHidden, animates {
            alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DesignTokens.Motion.overlay.duration
                context.timingFunction = DesignTokens.Motion.overlay.timingFunction
                animator().alphaValue = 1
            }
        } else {
            alphaValue = 1
        }
        focusIfShowing()
    }

    public func hide() {
        guard !isHidden else { return }
        isDismissing = true
        if window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }
        guard animates else {
            isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DesignTokens.Motion.overlay.duration
            context.timingFunction = DesignTokens.Motion.overlay.timingFunction
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isDismissing else { return }
                self.isHidden = true
                self.alphaValue = 1
            }
        }
    }

    /// Start the shell as if the button were pressed. Command-N and Command-T
    /// use this while the welcome is showing.
    public func start() {
        guard isShowing else { return }
        onStart?()
    }

    private var animates: Bool {
        window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func focusIfShowing() {
        guard isShowing, let window else { return }
        window.makeFirstResponder(self)
    }

    @objc private func startPressed(_ sender: Any?) {
        start()
    }
}
