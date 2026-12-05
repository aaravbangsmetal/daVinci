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

/// The first-run surface. It explains the daemon/session model in one short
/// card and starts a shell with one button; it is not a wizard and never asks
/// the user to choose a profile, shell or directory.
@MainActor
public final class FirstRunView: NSView {
    public let titleLabel = NSTextField(labelWithString: "Welcome to daVinci")
    public let detailLabel = NSTextField(labelWithString: "")
    public let actionButton = NSButton(title: "Start a Shell", target: nil, action: nil)
    public var onStart: (() -> Void)?

    public init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        titleLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        titleLabel.alignment = .center

        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.cell?.wraps = true
        detailLabel.stringValue = """
        daVinci keeps your shells in a small background daemon, so they keep \
        running while this window is hidden or the app is busy. This window is \
        one view onto a session; starting a shell creates it in the daemon and \
        attaches here.

        Sessions stay on this Mac unless you name a remote machine.
        """

        actionButton.bezelStyle = .rounded
        actionButton.keyEquivalent = "\r"
        actionButton.target = self
        actionButton.action = #selector(startPressed(_:))
        actionButton.setAccessibilityLabel("Start a Shell")
        actionButton.setAccessibilityHelp(
            "Creates a shell in the daemon and attaches this window to it."
        )

        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(actionButton)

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

    public override func layout() {
        super.layout()
        let inset: CGFloat = 24
        let width = min(max(0, bounds.width - inset * 2), 520)
        let x = (bounds.width - width) / 2
        titleLabel.frame = NSRect(x: x, y: bounds.midY + 70, width: width, height: 30)
        detailLabel.frame = NSRect(x: x, y: bounds.midY - 60, width: width, height: 120)
        let button = actionButton.fittingSize
        actionButton.frame = NSRect(
            x: (bounds.width - button.width) / 2,
            y: bounds.midY - 105,
            width: button.width,
            height: max(22, button.height)
        )
    }

    public func show() {
        isHidden = false
        needsLayout = true
        needsDisplay = true
    }

    public func hide() {
        isHidden = true
    }

    @objc private func startPressed(_ sender: Any?) {
        onStart?()
    }
}
