import AppKit

/// One first-run card at the pointer: system glass, native labels and
/// `NSButton`s with Return and Esc equivalents. It is composed from system
/// views only; the panel is the one small subclass that can become key
/// without activating the app.
@MainActor
public final class AskCard: NSObject {
    public let panel: AskCardPanel
    public let stack: NSStackView
    public private(set) var title: String
    public private(set) var message: String
    public private(set) var isVisible = false

    private var targets: [AskClosureTarget] = []
    private var installedSurface = false
    private var messageField: NSTextField?
    private var buttonRows: [NSStackView] = []
    private var progress: NSProgressIndicator?
    private var progressLabel: NSTextField?
    private let contentWidth: CGFloat

    public init(title: String, message: String) {
        self.title = title
        self.message = message
        contentWidth = DesignTokens.Ask.cardWidth - 2 * DesignTokens.Ask.cardPadding
        panel = AskCardPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: DesignTokens.Ask.cardWidth,
                height: 120
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        stack = NSStackView()
        super.init()
        configurePanel()
        configureStack()
        addLabel(title, font: DesignTokens.Font.headline, color: DesignTokens.Text.primary, identifier: "ask.card.title")
        messageField = addLabel(
            message,
            font: DesignTokens.Font.callout,
            color: DesignTokens.Text.secondary,
            identifier: "ask.card.message"
        )
    }

    public func setMessage(_ text: String) {
        message = text
        messageField?.stringValue = text
        messageField?.setAccessibilityLabel(text)
    }

    /// Adds one native push button. `keyEquivalent` is "\r" for Return or
    /// "\u{1b}" for Escape; the handler runs on the main actor.
    @discardableResult
    public func addButton(
        title: String,
        keyEquivalent: String = "",
        newRow: Bool = false,
        handler: @escaping @MainActor () -> Void
    ) -> NSButton {
        let target = AskClosureTarget(handler: handler)
        targets.append(target)
        let button = NSButton(
            title: title,
            target: target,
            action: #selector(AskClosureTarget.fire(_:))
        )
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.keyEquivalent = keyEquivalent
        button.keyEquivalentModifierMask = []
        button.setAccessibilityLabel(title)
        if buttonRows.isEmpty || newRow {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = DesignTokens.Ask.cardButtonSpacing
            row.translatesAutoresizingMaskIntoConstraints = false
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(spacer)
            row.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
            stack.addArrangedSubview(row)
            buttonRows.append(row)
        }
        buttonRows.last?.addArrangedSubview(button)
        return button
    }

    /// Adds a native control or row above the buttons.
    public func addAccessory(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        insertAboveButtons(view)
        stack.setCustomSpacing(DesignTokens.Ask.cardSpacing, after: view)
    }

    /// A determinate progress bar with one caption, used for the speech
    /// model's first install.
    public func showProgress(_ text: String) -> NSProgressIndicator {
        let indicator = NSProgressIndicator()
        indicator.style = .bar
        indicator.isIndeterminate = false
        indicator.minValue = 0
        indicator.maxValue = 1
        indicator.doubleValue = 0
        indicator.controlSize = .small
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        indicator.setAccessibilityLabel(text)

        let label = NSTextField(labelWithString: text)
        label.font = DesignTokens.Font.caption1
        label.textColor = DesignTokens.Text.secondary
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        label.setAccessibilityLabel(text)

        let index = buttonRows.first.flatMap { stack.arrangedSubviews.firstIndex(of: $0) }
            ?? stack.arrangedSubviews.count
        stack.insertArrangedSubview(label, at: index)
        stack.insertArrangedSubview(indicator, at: index + 1)
        progress = indicator
        progressLabel = label
        return indicator
    }

    public func updateProgress(_ fraction: Double, text: String? = nil) {
        let clamped = max(0, min(1, fraction))
        progress?.doubleValue = clamped
        if let text {
            progressLabel?.stringValue = text
            progressLabel?.setAccessibilityLabel(text)
            progress?.setAccessibilityLabel(text)
        }
        progress?.setAccessibilityValue("\(Int((clamped * 100).rounded())) percent")
    }

    /// Inserts a row just before the first button row, so accessories and
    /// progress stay above the actions.
    private func insertAboveButtons(_ view: NSView) {
        let firstButton = buttonRows.first
        let index = firstButton.flatMap { stack.arrangedSubviews.firstIndex(of: $0) }
            ?? stack.arrangedSubviews.count
        stack.insertArrangedSubview(view, at: index)
    }

    public func show(near point: CGPoint? = nil) {
        if !installedSurface {
            installedSurface = true
            let surface = GlassSurface.makePanel(
                content: stack,
                cornerRadius: DesignTokens.Ask.cardCornerRadius,
                style: .regular,
                cornerCurve: .continuous
            )
            surface.autoresizingMask = [.width, .height]
            panel.contentView = surface
        }
        let fitting = stack.fittingSize
        let size = NSSize(
            width: DesignTokens.Ask.cardWidth,
            height: max(1, fitting.height.rounded(.up))
        )
        panel.setFrame(NSRect(origin: Self.origin(for: size, near: point), size: size), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        isVisible = true
        NSAccessibility.post(
            element: panel,
            notification: .announcementRequested,
            userInfo: [
                .announcement: "\(title). \(message)",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    public func close() {
        guard isVisible || panel.isVisible else { return }
        panel.orderOut(nil)
        isVisible = false
    }

    /// Places the card beside `point` (the pointer by default), kept inside
    /// the screen's visible frame.
    public static func origin(for size: NSSize, near point: CGPoint? = nil) -> CGPoint {
        let pointer = point ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let gap = DesignTokens.Ask.pointerGap
        let inset = DesignTokens.Ask.screenInset
        var x = pointer.x + gap
        var y = pointer.y - size.height - gap
        if x + size.width + inset > visible.maxX {
            x = pointer.x - size.width - gap
        }
        if y < visible.minY + inset {
            y = pointer.y + gap
        }
        x = min(max(x, visible.minX + inset), max(visible.minX + inset, visible.maxX - size.width - inset))
        y = min(max(y, visible.minY + inset), max(visible.minY + inset, visible.maxY - size.height - inset))
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    private func configurePanel() {
        panel.title = "Ask daVinci"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
    }

    private func configureStack() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = DesignTokens.Ask.cardSpacing
        stack.edgeInsets = NSEdgeInsets(
            top: DesignTokens.Ask.cardPadding,
            left: DesignTokens.Ask.cardPadding,
            bottom: DesignTokens.Ask.cardPadding,
            right: DesignTokens.Ask.cardPadding
        )
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: DesignTokens.Ask.cardWidth).isActive = true
    }

    @discardableResult
    private func addLabel(
        _ text: String,
        font: NSFont,
        color: NSColor,
        identifier: String
    ) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        field.textColor = color
        field.isSelectable = false
        field.setAccessibilityIdentifier(identifier)
        field.setAccessibilityLabel(text)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(field)
        return field
    }
}

/// A borderless panel that can become key for its field without activating
/// the app, so the person's frontmost window stays where it is.
public final class AskCardPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
}

/// Retains a button's main-actor closure for AppKit's target/action.
@MainActor
final class AskClosureTarget: NSObject {
    private let handler: @MainActor () -> Void

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    @objc func fire(_ sender: Any?) {
        handler()
    }
}
