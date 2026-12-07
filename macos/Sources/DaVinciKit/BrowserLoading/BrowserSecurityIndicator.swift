import AppKit

/// Compact toolbar label that says "Not secure" for a plain HTTP page.
///
/// The label is hidden unless a page is actually insecure, so HTTPS and empty
/// panes do not get a misleading badge. VoiceOver receives the same warning.
@MainActor
public final class BrowserSecurityIndicator: NSView {
    public let label: NSTextField
    public private(set) var security: BrowserSecurity = .none

    public static let warningText = "Not secure"
    public static let warningHelp =
        "This page uses plain HTTP, so its contents are not encrypted."

    public init() {
        label = NSTextField(labelWithString: "")
        super.init(frame: .zero)

        label.font = NSFont.preferredFont(forTextStyle: .subheadline)
        label.textColor = .systemOrange
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        apply(.none)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    public func apply(_ security: BrowserSecurity) {
        self.security = security

        let text = security.label ?? ""
        label.stringValue = text
        label.toolTip = text.isEmpty ? nil : Self.warningHelp
        isHidden = text.isEmpty

        setAccessibilityElement(!text.isEmpty)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text.isEmpty ? nil : text)
        setAccessibilityValue(text.isEmpty ? nil : text)
        setAccessibilityHelp(text.isEmpty ? nil : Self.warningHelp)
    }
}
