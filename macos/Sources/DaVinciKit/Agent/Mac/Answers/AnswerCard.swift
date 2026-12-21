import AppKit
import Foundation

/// A borderless, non-activating panel that can take key status for Esc and
/// ⌘Return without activating the app. It is excluded from capture.
final class AskPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onCommandReturn: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape {
            onEscape()
        } else {
            super.cancelOperation(sender)
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53, modifiers.isEmpty {
            onEscape?()
            return
        }
        if (event.keyCode == 36 || event.keyCode == 76),
           event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift)
        {
            onCommandReturn?()
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
enum AskCardPanelFactory {
    static func make(title: String, accessibilityLabel: String) -> AskPanel {
        let panel = AskPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = .none
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.setAccessibilityLabel(accessibilityLabel)
        return panel
    }
}

/// One answer card: Markdown in a read-only scrolling text view, with Copy,
/// Insert and Close. Stays until closed.
@MainActor
final class AnswerCard: NSObject {
    let id: String
    let markdown: String
    var anchor: SurfaceAnchor
    var defaultSize: String
    var sizeOverride: String?

    let panel: AskPanel
    private let content: NSStackView
    private let scrollView: NSScrollView
    private let textView: NSTextView
    private let buttonRow: NSStackView
    private let copyButton: NSButton
    private let insertButton: NSButton
    private let closeButton: NSButton
    private var scrollHeightConstraint: NSLayoutConstraint!
    private var bodyHeight: CGFloat = DesignTokens.AskCard.minTextHeight

    var onClose: ((String) -> Void)?
    var onInsert: ((String) -> Void)?

    var frame: CGRect { panel.frame }

    init(id: String, markdown: String, anchor: SurfaceAnchor, defaultSize: String) {
        self.id = id
        self.markdown = markdown
        self.anchor = anchor
        self.defaultSize = defaultSize
        self.panel = AskCardPanelFactory.make(title: "Answer", accessibilityLabel: "Answer")
        self.scrollView = NSScrollView()
        self.textView = NSTextView()
        self.buttonRow = NSStackView()
        self.copyButton = NSButton(title: "Copy", target: nil, action: nil)
        self.insertButton = NSButton(title: "Insert", target: nil, action: nil)
        self.closeButton = NSButton(title: "Close", target: nil, action: nil)
        self.content = NSStackView()
        super.init()
        build()
        targetAction()
        applyContentSize()
    }

    private var effectiveSize: String { sizeOverride ?? defaultSize }

    private func build() {
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = NSSize(
            width: DesignTokens.AskCard.textInset,
            height: DesignTokens.AskCard.textInset
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.setAccessibilityLabel("Answer text")
        scrollView.documentView = textView

        for button in [copyButton, insertButton, closeButton] {
            button.controlSize = .regular
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        copyButton.target = self
        copyButton.action = #selector(copyPressed)
        copyButton.setAccessibilityLabel("Copy answer")
        insertButton.target = self
        insertButton.action = #selector(insertPressed)
        insertButton.setAccessibilityLabel("Insert answer")
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.setAccessibilityLabel("Close answer")

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = DesignTokens.AskCard.buttonSpacing
        buttonRow.distribution = .fill
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        for view in [copyButton, insertButton, spacer, closeButton] as [NSView] {
            buttonRow.addView(view, in: .leading)
        }
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        scrollHeightConstraint = scrollView.heightAnchor.constraint(
            equalToConstant: DesignTokens.AskCard.minTextHeight
        )
        scrollHeightConstraint.isActive = true

        content.orientation = .vertical
        content.alignment = .width
        content.spacing = DesignTokens.AskCard.spacing
        content.edgeInsets = NSEdgeInsets(
            top: DesignTokens.AskCard.padding,
            left: DesignTokens.AskCard.padding,
            bottom: DesignTokens.AskCard.padding,
            right: DesignTokens.AskCard.padding
        )
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(scrollView)
        content.addArrangedSubview(buttonRow)
        content.widthAnchor.constraint(equalToConstant: DesignTokens.AskCard.width).isActive = true

        let surface = GlassSurface.makePanel(
            content: content,
            cornerRadius: DesignTokens.AskCard.cornerRadius,
            style: .regular,
            cornerCurve: .continuous
        )
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface
    }

    private func targetAction() {
        panel.onEscape = { [weak self] in
            guard let self else { return }
            self.onClose?(self.id)
        }
        panel.onCommandReturn = nil
    }

    private func applyContentSize() {
        let attributed = MarkdownAnswer.render(markdown, size: effectiveSize)
        let textWidth = DesignTokens.AskCard.width
            - 2 * DesignTokens.AskCard.padding
            - 2 * DesignTokens.AskCard.textInset
        let bounds = attributed.boundingRect(
            with: CGSize(width: max(1, textWidth), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let measured = ceil(bounds.height) + 2 * DesignTokens.AskCard.textInset
        let height = min(
            DesignTokens.AskCard.maxTextHeight,
            max(DesignTokens.AskCard.minTextHeight, measured)
        )
        bodyHeight = height
        textView.textStorage?.setAttributedString(attributed)
        scrollHeightConstraint.constant = height
        let innerWidth = DesignTokens.AskCard.width - 2 * DesignTokens.AskCard.padding
        textView.frame = NSRect(x: 0, y: 0, width: innerWidth, height: height)
        textView.textContainer?.containerSize = CGSize(width: innerWidth, height: .greatestFiniteMagnitude)
        content.layoutSubtreeIfNeeded()
        let buttonHeight = max(1, buttonRow.fittingSize.height)
        let total = DesignTokens.AskCard.padding * 2
            + height
            + DesignTokens.AskCard.spacing
            + buttonHeight
        let size = CGSize(width: DesignTokens.AskCard.width, height: ceil(total))
        let origin = panel.frame.origin
        panel.setFrame(CGRect(origin: origin, size: size), display: false)
        if let surface = panel.contentView {
            surface.frame = CGRect(origin: .zero, size: size)
            surface.layoutSubtreeIfNeeded()
        }
    }

    func setDefaultSize(_ size: String) {
        guard sizeOverride == nil else { return }
        guard defaultSize != size else { return }
        defaultSize = size
        applyContentSize()
    }

    func setSizeOverride(_ size: String?) {
        sizeOverride = size
        applyContentSize()
    }

    func setFrameOrigin(_ origin: CGPoint) {
        panel.setFrameOrigin(origin)
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
    }

    @objc private func copyPressed() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(markdown, forType: .string)
    }

    @objc private func insertPressed() {
        onInsert?(markdown)
    }

    @objc private func closePressed() {
        onClose?(id)
    }
}

/// The confirmation card. It is never restylable, shrunk or hidden by edit
/// steps or settings: the question, Deny (Esc) and Allow (⌘Return) are fixed.
@MainActor
final class ConfirmationCard: NSObject {
    let id: String
    let question: String
    var anchor: SurfaceAnchor
    let panel: AskPanel
    var onAllow: (() -> Void)?
    var onDeny: (() -> Void)?

    var frame: CGRect { panel.frame }

    init(id: String, question: String, anchor: SurfaceAnchor) {
        self.id = id
        self.question = question
        self.anchor = anchor
        self.panel = AskCardPanelFactory.make(title: "Confirmation", accessibilityLabel: "Confirm action")
        super.init()
        build()
        panel.onEscape = { [weak self] in self?.deny() }
        panel.onCommandReturn = { [weak self] in self?.allow() }
    }

    private func build() {
        let textWidth = DesignTokens.AskCard.confirmationWidth - 2 * DesignTokens.AskCard.padding
        let label = NSTextField(wrappingLabelWithString: question)
        label.font = DesignTokens.Font.headline
        label.textColor = DesignTokens.Text.primary
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = textWidth
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityLabel(question)

        let deny = NSButton(title: "Deny", target: self, action: #selector(denyPressed))
        let allow = NSButton(title: "Allow", target: self, action: #selector(allowPressed))
        deny.keyEquivalent = "\u{1b}"
        deny.keyEquivalentModifierMask = []
        allow.keyEquivalent = "\r"
        allow.keyEquivalentModifierMask = [.command]
        deny.controlSize = .regular
        allow.controlSize = .regular
        deny.setAccessibilityLabel("Deny")
        allow.setAccessibilityLabel("Allow")
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = DesignTokens.AskCard.buttonSpacing
        row.translatesAutoresizingMaskIntoConstraints = false
        for view in [spacer, deny, allow] as [NSView] {
            row.addView(view, in: .leading)
        }

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .width
        content.spacing = DesignTokens.AskCard.spacing
        content.edgeInsets = NSEdgeInsets(
            top: DesignTokens.AskCard.padding,
            left: DesignTokens.AskCard.padding,
            bottom: DesignTokens.AskCard.padding,
            right: DesignTokens.AskCard.padding
        )
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(label)
        content.addArrangedSubview(row)
        content.widthAnchor.constraint(equalToConstant: DesignTokens.AskCard.confirmationWidth).isActive = true

        let attributes: [NSAttributedString.Key: Any] = [.font: DesignTokens.Font.headline]
        let bounds = (question as NSString).boundingRect(
            with: CGSize(width: max(1, textWidth), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes
        )
        let labelHeight = ceil(bounds.height)
        content.layoutSubtreeIfNeeded()
        let buttonHeight = max(1, row.fittingSize.height)
        let total = DesignTokens.AskCard.padding * 2
            + labelHeight
            + DesignTokens.AskCard.spacing
            + buttonHeight
        let size = CGSize(width: DesignTokens.AskCard.confirmationWidth, height: ceil(total))

        let surface = GlassSurface.makePanel(
            content: content,
            cornerRadius: DesignTokens.AskCard.cornerRadius,
            style: .regular,
            cornerCurve: .continuous
        )
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface
        panel.setFrame(CGRect(origin: .zero, size: size), display: false)
        surface.frame = CGRect(origin: .zero, size: size)
        surface.layoutSubtreeIfNeeded()
    }

    func setFrameOrigin(_ origin: CGPoint) {
        panel.setFrameOrigin(origin)
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
    }

    func allow() {
        let callback = onAllow
        onAllow = nil
        onDeny = nil
        callback?()
    }

    func deny() {
        let callback = onDeny
        onAllow = nil
        onDeny = nil
        callback?()
    }

    @objc private func allowPressed() { allow() }
    @objc private func denyPressed() { deny() }
}
