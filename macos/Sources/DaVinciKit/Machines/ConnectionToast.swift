import AppKit
import TerminalView

/// What a toast reports. A window never shows two toasts for one cause: a
/// repeat updates the toast that is already there.
public enum ConnectionToastCause: Hashable, Sendable {
    /// A remote machine the user tried to open from this window.
    case remoteHost(String)
    /// This window's own connection to its daemon.
    case session
    /// A pane control that failed.
    case control
}

/// A compact status result shown in the window the user started from. While a
/// connection opens it carries a spinner; a failure names the cause and offers
/// the one action that can retry it.
///
/// The toast is composed from system views: `GlassSurface`, `NSStackView`,
/// `NSImageView`, `NSTextField` and `NSButton`. Its height is the title and
/// one detail line at `Font`'s measured line heights, so the capsule stays
/// round at every type size; a long detail truncates at its tail and stays
/// whole in the tooltip and the accessibility value.
@MainActor
public final class ConnectionToast: NSObject {
    /// At most three toasts stack in one window; a fourth dismisses the oldest.
    private static let maximumToasts = 3

    private struct HostStack {
        weak var window: NSWindow?
        var toasts: [ConnectionToast]
    }

    private static var stacks: [ObjectIdentifier: HostStack] = [:]
    private static var keyMonitor: Any?

    public let cause: ConnectionToastCause
    /// The remote host this toast is about, or an empty string for a local
    /// connection or a control failure.
    public var host: String {
        if case let .remoteHost(host) = cause { return host }
        return ""
    }
    private weak var window: NSWindow?
    private let glass: NSView
    private let stack: ConnectionToastStack
    private let iconSlot = NSView()
    private let iconView = NSImageView()
    private let spinner = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")
    private let reasonLabel = NSTextField(labelWithString: "")
    private let retryButton: NSButton
    /// The warning symbol's width; the spinner shares its slot.
    private let iconWidth: CGFloat
    private let closeButton: NSButton
    /// The title plus one detail line at their measured heights, with the
    /// stack's vertical padding. Every state keeps this one height.
    private let reservedHeight: CGFloat
    private var widthConstraint: NSLayoutConstraint?
    private var textWidthConstraint: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?
    /// The text block's two-line and one-line bottoms. While connecting it is
    /// one line tall, so its title centres against the spinner.
    private var reasonBottom: NSLayoutConstraint?
    private var titleBottom: NSLayoutConstraint?
    private var verticalConstraint: NSLayoutConstraint?
    /// The corner this toast was installed at. A later setting change applies
    /// to the next toast; a toast already on screen keeps its place.
    private var position: ToastPosition = .bottomTrailing
    private var retry: (() -> Void)?
    public private(set) var isConnecting = true

    private init(cause: ConnectionToastCause, window: NSWindow) {
        self.cause = cause
        self.window = window
        let remote: Bool
        if case .remoteHost = cause { remote = true } else { remote = false }
        let verticalInset = remote ? DesignTokens.Space.s : DesignTokens.Space.m

        titleLabel.stringValue = "Connecting\u{2026}"
        titleLabel.font = remote ? DesignTokens.Font.callout : DesignTokens.Font.headline
        titleLabel.textColor = DesignTokens.Text.primary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.preferredMaxLayoutWidth =
            DesignTokens.Toast.maxWidth - DesignTokens.Space.l * 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        // One reserved line keeps one height while connecting and after the
        // reason arrives. A long reason truncates at its tail on that line.
        reasonLabel.stringValue = "\u{00A0}"
        reasonLabel.font = remote ? DesignTokens.Font.caption1 : DesignTokens.Font.callout
        reasonLabel.textColor = DesignTokens.Text.secondary
        reasonLabel.lineBreakMode = .byTruncatingTail
        reasonLabel.maximumNumberOfLines = 1
        reasonLabel.usesSingleLineMode = true
        reasonLabel.cell?.wraps = false
        reasonLabel.cell?.truncatesLastVisibleLine = true
        reasonLabel.preferredMaxLayoutWidth =
            DesignTokens.Toast.maxWidth - DesignTokens.Space.l * 2
        reasonLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reasonLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let measureWidth = DesignTokens.Toast.maxWidth - DesignTokens.Space.l * 2
        let reasonHeight = reasonLabel.sizeThatFits(
            NSSize(width: measureWidth, height: .greatestFiniteMagnitude)
        ).height

        // Pin both labels to one width so the detail can never draw over the
        // controls' frames.
        let text = NSView()
        text.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        reasonLabel.translatesAutoresizingMaskIntoConstraints = false
        text.addSubview(titleLabel)
        text.addSubview(reasonLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: text.trailingAnchor),
            titleLabel.topAnchor.constraint(equalTo: text.topAnchor),
            reasonLabel.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            reasonLabel.trailingAnchor.constraint(equalTo: text.trailingAnchor),
            reasonLabel.topAnchor.constraint(
                equalTo: titleLabel.bottomAnchor,
                constant: DesignTokens.Space.xxs
            ),
        ])
        reasonBottom = reasonLabel.bottomAnchor.constraint(equalTo: text.bottomAnchor)
        titleBottom = titleLabel.bottomAnchor.constraint(equalTo: text.bottomAnchor)
        reasonBottom?.isActive = true
        titleBottom?.isActive = false
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)

        // The system warning symbol with palette rendering: the triangle in
        // the label colour and the mark cut out in the overlay surface tone,
        // so it reads as a solid caution sign in both appearances. The view
        // takes the symbol's intrinsic size, so it is never scaled into a
        // square.
        let configuration = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Icon.toast,
            weight: .regular
        ).applying(NSImage.SymbolConfiguration(paletteColors: [
            DesignTokens.Surface.overlay,
            DesignTokens.Text.primary,
        ]))
        let warning = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(configuration)
        iconView.image = warning
        iconView.symbolConfiguration = configuration
        iconView.imageScaling = .scaleNone
        iconView.setAccessibilityHidden(true)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let glyphSize = warning?.size ?? NSSize(
            width: DesignTokens.Icon.toast,
            height: DesignTokens.Icon.toast
        )
        iconWidth = max(DesignTokens.Icon.toast, ceil(glyphSize.width))

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.setAccessibilityLabel("Connecting")

        iconSlot.translatesAutoresizingMaskIntoConstraints = false
        iconSlot.addSubview(iconView)
        iconSlot.addSubview(spinner)
        NSLayoutConstraint.activate([
            iconSlot.widthAnchor.constraint(equalToConstant: iconWidth),
            iconSlot.heightAnchor.constraint(
                equalToConstant: max(DesignTokens.Icon.toast, ceil(glyphSize.height))
            ),
            iconView.centerXAnchor.constraint(equalTo: iconSlot.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconSlot.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: iconSlot.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: iconSlot.centerYAnchor),
        ])

        retryButton = NSButton(title: "", target: nil, action: nil)
        retryButton.bezelStyle = .push
        retryButton.controlSize = .regular
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            retryButton.borderShape = .capsule
        }
        #endif
        retryButton.isHidden = true
        retryButton.setContentHuggingPriority(.required, for: .horizontal)
        retryButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        closeButton = NSButton(image: NSImage(size: NSSize(width: 1, height: 1)), target: nil, action: nil)
        // The close control carries the same filled key as Retry, as a circle
        // of the same height, so the two read as one pair and both take the
        // pointer and the press.
        closeButton.bezelStyle = .push
        closeButton.controlSize = .regular
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = DesignTokens.Text.secondary
        closeButton.isHidden = true
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            closeButton.borderShape = .circle
        }
        #endif
        closeButton.setAccessibilityLabel("Close")
        closeButton.toolTip = "Close"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        stack = ConnectionToastStack(views: [iconSlot, text, retryButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DesignTokens.Space.m
        stack.distribution = .fill
        stack.edgeInsets = NSEdgeInsets(
            top: verticalInset,
            left: DesignTokens.Space.l,
            bottom: verticalInset,
            right: DesignTokens.Space.l
        )
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.group)

        stack.layoutSubtreeIfNeeded()
        let titleHeight = titleLabel.sizeThatFits(
            NSSize(width: measureWidth, height: .greatestFiniteMagnitude)
        ).height
        reservedHeight = verticalInset * 2
            + titleHeight
            + DesignTokens.Space.xxs
            + reasonHeight
        glass = GlassSurface.make(
            content: stack,
            cornerRadius: DesignTokens.Radius.capsule(height: reservedHeight),
            interactive: true
        )
        glass.translatesAutoresizingMaskIntoConstraints = false

        super.init()

        retryButton.target = self
        retryButton.action = #selector(retryPressed(_:))
        closeButton.target = self
        closeButton.action = #selector(closePressed(_:))
        configureCloseImage()
        closeButton.addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
        let initialWidth = targetWidth
        widthConstraint = glass.widthAnchor.constraint(equalToConstant: initialWidth)
        widthConstraint?.priority = .init(rawValue: NSLayoutConstraint.Priority.required.rawValue - 1)
        widthConstraint?.isActive = true
        textWidthConstraint = text.widthAnchor.constraint(
            equalToConstant: max(1, initialWidth - chromeWidth)
        )
        textWidthConstraint?.priority = .defaultHigh
        textWidthConstraint?.isActive = true
        heightConstraint = glass.heightAnchor.constraint(equalToConstant: reservedHeight)
        heightConstraint?.isActive = true
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: DesignTokens.Height.paneControl),
            closeButton.heightAnchor.constraint(equalToConstant: DesignTokens.Height.paneControl),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Metrics

    /// The toast grows with its text between the two width tokens. The text
    /// block takes whatever the leading glyph, the visible controls and the
    /// stack's spacing leave, so a wrapped detail stays clear of the buttons.
    private var chromeWidth: CGFloat {
        var controls: CGFloat = 0
        var itemCount = 2
        if !retryButton.isHidden {
            controls += retryButton.fittingSize.width
            itemCount += 1
        }
        if !closeButton.isHidden {
            controls += DesignTokens.Height.paneControl
            itemCount += 1
        }
        return DesignTokens.Space.l * 2
            + iconWidth
            + controls
            + DesignTokens.Space.m * CGFloat(itemCount - 1)
    }

    private var targetWidth: CGFloat {
        let titleNatural = titleLabel.intrinsicContentSize.width
        let reasonNatural = (reasonLabel.stringValue as NSString).size(
            withAttributes: [.font: reasonLabel.font as Any]
        ).width
        let natural = max(titleNatural, reasonNatural)
        return min(
            DesignTokens.Toast.maxWidth,
            max(DesignTokens.Toast.minWidth, chromeWidth + ceil(natural))
        )
    }

    private func updateWidth() {
        let width = targetWidth
        widthConstraint?.constant = width
        let textWidth = max(1, width - chromeWidth)
        textWidthConstraint?.constant = textWidth
        titleLabel.preferredMaxLayoutWidth = textWidth
        reasonLabel.preferredMaxLayoutWidth = textWidth
        if let window, glass.superview != nil {
            glass.superview?.layoutSubtreeIfNeeded()
            TerminalCursorCovers.invalidate(in: window)
        }
    }

    // MARK: - Presentation

    /// Show progress in `window`, replacing a toast for the same cause if one
    /// is already there. The spinner replaces the warning glyph in place.
    @discardableResult
    public static func showConnecting(
        host: String,
        in window: NSWindow
    ) -> ConnectionToast {
        showConnecting(
            title: "Connecting to \(host)\u{2026}",
            in: window,
            cause: .remoteHost(host)
        )
    }

    /// Show progress for this window's own connection.
    @discardableResult
    public static func showConnecting(
        title: String,
        in window: NSWindow,
        cause: ConnectionToastCause = .session
    ) -> ConnectionToast {
        pruneClosedWindows()
        let toast = existing(cause: cause, in: window)
            ?? ConnectionToast(cause: cause, window: window)
        toast.updateConnecting(title: title)
        if toast.window != nil, toast.glass.superview == nil {
            toast.install(in: window)
        }
        return toast
    }

    /// Show a failure in `window`. A remote failure toast never dismisses
    /// itself; the caller closes it or the next success replaces it.
    @discardableResult
    public static func showFailure(
        host: String,
        reason: String,
        in window: NSWindow,
        retry: @escaping @MainActor () -> Void
    ) -> ConnectionToast {
        showFailure(
            title: "Can't reach \(host)",
            reason: reason,
            actionTitle: "Retry",
            in: window,
            cause: .remoteHost(host),
            retry: retry
        )
    }

    /// Show a failure with its own title and action. A nil action leaves only
    /// the close button, for a control failure that has no retry path.
    @discardableResult
    public static func showFailure(
        title: String,
        reason: String,
        actionTitle: String?,
        in window: NSWindow,
        cause: ConnectionToastCause,
        retry: (@MainActor () -> Void)? = nil
    ) -> ConnectionToast {
        pruneClosedWindows()
        let toast = existing(cause: cause, in: window)
            ?? ConnectionToast(cause: cause, window: window)
        toast.updateFailure(title: title, reason: reason, actionTitle: actionTitle, retry: retry)
        if toast.window != nil, toast.glass.superview == nil {
            toast.install(in: window)
        }
        return toast
    }

    /// Close the toast for `host`, if there is one.
    public static func dismiss(host: String, in window: NSWindow) {
        dismiss(cause: .remoteHost(host), in: window)
    }

    /// Close the toast for one cause, if there is one.
    public static func dismiss(cause: ConnectionToastCause, in window: NSWindow) {
        existing(cause: cause, in: window)?.dismiss()
    }

    /// Close a connecting toast only. A failure toast that the user has not
    /// answered stays on screen.
    public static func dismissConnecting(cause: ConnectionToastCause, in window: NSWindow) {
        guard let toast = existing(cause: cause, in: window), toast.isConnecting else { return }
        toast.dismiss()
    }

    /// The toasts in `window`, oldest first.
    public static func toasts(in window: NSWindow) -> [ConnectionToast] {
        pruneClosedWindows()
        return stacks[ObjectIdentifier(window)]?.toasts ?? []
    }

    /// A toast never keeps a closed window's entry alive.
    private static func pruneClosedWindows() {
        stacks = stacks.filter { $0.value.window != nil }
    }

    public func dismiss() {
        guard let window else {
            removeFromHost()
            return
        }
        let duration = DesignTokens.Motion.focus.effectiveDuration
        let completion: @Sendable () -> Void = { [weak self, weak window] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.removeFromHost()
                if let window {
                    Self.relayout(in: window)
                }
            }
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            glass.animator().alphaValue = 0
        }, completionHandler: completion)
    }

    /// Exposed for tests and for the Retry button.
    public func performRetry() {
        retry?()
    }

    public var title: String { titleLabel.stringValue }
    public var reason: String { reasonLabel.stringValue }
    public var retryTitle: String { retryButton.title }
    public var showsSpinner: Bool { !spinner.isHidden }
    public var showsRetry: Bool { !retryButton.isHidden }
    public var showsClose: Bool { !closeButton.isHidden }
    public var visualView: NSView { glass }
    public var groupAccessibilityLabel: String? { stack.accessibilityLabel() }
    public var retryAccessibilityLabel: String? { retryButton.accessibilityLabel() }
    public var closeAccessibilityLabel: String? { closeButton.accessibilityLabel() }
    /// The labels and buttons, for the checks that measure and hit-test them.
    public var titleView: NSTextField { titleLabel }
    public var reasonView: NSTextField { reasonLabel }
    public var retryButtonView: NSButton { retryButton }
    public var closeButtonView: NSButton { closeButton }
    /// The measured title-plus-one-detail-line height every state keeps.
    public var reservedContentHeight: CGFloat { reservedHeight }
    /// The title's natural width and its laid-out width, for the checks that
    /// prove a normal host name is never truncated.
    public var titleNaturalWidth: CGFloat { titleLabel.intrinsicContentSize.width }
    public var titleFrameWidth: CGFloat { titleLabel.frame.width }

    // MARK: - State

    /// Keeps the capsule's radius at half the live height, so the one-row
    /// connecting state is a capsule and not an over-rounded pill.
    private func updateCapsuleRadius() {
        let radius = reservedHeight / 2
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glass as? NSGlassEffectView {
            glass.cornerRadius = radius
            return
        }
        #endif
        glass.wantsLayer = true
        glass.layer?.cornerRadius = radius
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
    }

    private func updateConnecting(title: String) {
        isConnecting = true
        spinner.isHidden = false
        iconView.isHidden = true
        spinner.startAnimation(nil)
        retryButton.isHidden = true
        closeButton.isHidden = true
        retry = nil
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        reasonLabel.stringValue = ""
        reasonLabel.toolTip = nil
        reasonLabel.setAccessibilityValue("")
        // One row while connecting: the spinner sits on the title's centre
        // line and the capsule hugs the text.
        reasonLabel.isHidden = true
        // Collapse the block to its title so the row centres; the toast keeps
        // the failure toast's height.
        reasonBottom?.isActive = false
        titleBottom?.isActive = true
        heightConstraint?.constant = reservedHeight
        updateCapsuleRadius()
        updateWidth()
        stack.setAccessibilityLabel(title)
        stack.setAccessibilityValue("")
        updateWidth()
    }

    private func updateFailure(
        title: String,
        reason: String,
        actionTitle: String?,
        retry: (@MainActor () -> Void)?
    ) {
        let changed = isConnecting
            || titleLabel.stringValue != title
            || reasonLabel.stringValue != reason
        isConnecting = false
        reasonLabel.isHidden = false
        titleBottom?.isActive = false
        reasonBottom?.isActive = true
        heightConstraint?.constant = reservedHeight
        updateCapsuleRadius()
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        iconView.isHidden = false
        retryButton.isHidden = actionTitle == nil || retry == nil
        retryButton.title = actionTitle ?? ""
        closeButton.isHidden = false
        self.retry = retry
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        reasonLabel.stringValue = reason
        reasonLabel.toolTip = reason
        reasonLabel.setAccessibilityValue(reason)
        stack.setAccessibilityLabel(title)
        stack.setAccessibilityValue(reason)
        updateWidth()
        if let actionTitle {
            retryButton.setAccessibilityLabel(actionTitle)
            retryButton.setAccessibilityHelp(actionTitle)
        }
        if changed {
            announce()
        }
    }

    private func announce() {
        guard let window else { return }
        let text = reasonLabel.stringValue.isEmpty
            ? titleLabel.stringValue
            : "\(titleLabel.stringValue). \(reasonLabel.stringValue)"
        NSAccessibility.post(
            element: window,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    // MARK: - Layout

    private func install(in window: NSWindow) {
        guard let content = window.contentView else { return }
        self.window = window
        let key = ObjectIdentifier(window)
        var hostStack = Self.stacks[key] ?? HostStack(window: window, toasts: [])
        hostStack.toasts.append(self)
        while hostStack.toasts.count > Self.maximumToasts {
            hostStack.toasts.removeFirst().removeFromHost()
        }
        Self.stacks[key] = hostStack

        content.addSubview(glass)
        position = ActivityNotificationCenter.shared.preferences.position
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let slide = reduce ? 0 : DesignTokens.Space.m
        let vertical = verticalConstraint(
            in: content,
            constant: finalInset + (position.isTop ? -slide : slide)
        )
        vertical.isActive = true
        verticalConstraint = vertical
        // Follow the pane area when the sidebar changes sides or hides.
        // Keep the toast above the workspace so its controls stay clickable.
        let panes = AgentWindowRegistry.shared.session(for: window)?.contentView
        let anchor = panes?.superview === content ? (panes ?? content) : content
        var horizontal: [NSLayoutConstraint] = []
        switch position.horizontal {
        case .leading:
            horizontal.append(
                glass.leadingAnchor.constraint(
                    equalTo: anchor.safeAreaLayoutGuide.leadingAnchor,
                    constant: DesignTokens.Space.l
                )
            )
        case .centre:
            horizontal.append(glass.centerXAnchor.constraint(equalTo: anchor.centerXAnchor))
        case .trailing:
            horizontal.append(
                glass.trailingAnchor.constraint(
                    equalTo: anchor.safeAreaLayoutGuide.trailingAnchor,
                    constant: -DesignTokens.Space.l
                )
            )
        }
        NSLayoutConstraint.activate(
            horizontal + [
                glass.widthAnchor.constraint(lessThanOrEqualToConstant: DesignTokens.Toast.maxWidth),
                glass.widthAnchor.constraint(
                    lessThanOrEqualTo: anchor.safeAreaLayoutGuide.widthAnchor,
                    constant: -DesignTokens.Space.l * 2
                ),
            ]
        )
        Self.relayout(in: window, avoiding: self)
        Self.ensureKeyMonitor()
        animateIn(content: content)
    }

    /// The signed constant for the top or bottom anchor. AppKit's constraint
    /// anchors place the view edge at the guide edge minus this constant, so a
    /// bottom toast needs a negative value to sit above the bottom edge and a
    /// top toast a positive one to sit below the top edge.
    private var finalInset: CGFloat {
        position.isTop ? DesignTokens.Space.l : -DesignTokens.Space.l
    }

    /// One constraint that pins the toast's top or bottom to the matching
    /// content edge. `constant` is the live inset, which the entry animation
    /// starts one gap away from.
    private func verticalConstraint(in content: NSView, constant: CGFloat) -> NSLayoutConstraint {
        if position.isTop {
            return glass.topAnchor.constraint(
                equalTo: content.safeAreaLayoutGuide.topAnchor,
                constant: constant
            )
        }
        return glass.bottomAnchor.constraint(
            equalTo: content.safeAreaLayoutGuide.bottomAnchor,
            constant: constant
        )
    }

    private func animateIn(content: NSView) {
        glass.alphaValue = 0
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The capsule's final frame is what the terminals underneath cut out
        // of their I-beam, so rebuild their cursor rects once it settles.
        let settled: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                guard let window = self?.window else { return }
                TerminalCursorCovers.invalidate(in: window)
            }
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = DesignTokens.Motion.focus.duration
            context.timingFunction = DesignTokens.Motion.focus.timingFunction
            context.allowsImplicitAnimation = true
            glass.animator().alphaValue = 1
            verticalConstraint?.constant = finalInset
            if !reduce {
                content.layoutSubtreeIfNeeded()
            }
        }, completionHandler: settled)
    }

    private static func relayout(
        in window: NSWindow,
        avoiding preserved: ConnectionToast? = nil
    ) {
        guard let hostStack = stacks[ObjectIdentifier(window)],
              let content = window.contentView
        else { return }
        var below: ConnectionToast?
        for toast in hostStack.toasts.reversed() {
            if toast === preserved {
                below = toast
                continue
            }
            toast.verticalConstraint?.isActive = false
            let vertical: NSLayoutConstraint
            if let below, below.glass.superview != nil {
                vertical = toast.position.isTop
                    ? toast.glass.topAnchor.constraint(
                        equalTo: below.glass.bottomAnchor,
                        constant: DesignTokens.Space.m
                    )
                    : toast.glass.bottomAnchor.constraint(
                        equalTo: below.glass.topAnchor,
                        constant: -DesignTokens.Space.m
                    )
            } else {
                vertical = toast.verticalConstraint(
                    in: content,
                    constant: toast.finalInset
                )
            }
            vertical.isActive = true
            toast.verticalConstraint = vertical
            below = toast
        }
        content.layoutSubtreeIfNeeded()
        TerminalCursorCovers.invalidate(in: window)
    }

    private func removeFromHost() {
        spinner.stopAnimation(nil)
        glass.removeFromSuperview()
        guard let window else { return }
        TerminalCursorCovers.invalidate(in: window)
        let key = ObjectIdentifier(window)
        guard var hostStack = Self.stacks[key] else { return }
        hostStack.toasts.removeAll { $0 === self }
        if hostStack.toasts.isEmpty {
            Self.stacks.removeValue(forKey: key)
        } else {
            Self.stacks[key] = hostStack
        }
    }

    private static func existing(cause: ConnectionToastCause, in window: NSWindow) -> ConnectionToast? {
        stacks[ObjectIdentifier(window)]?.toasts.first { $0.cause == cause }
    }

    // MARK: - Buttons

    @objc private func retryPressed(_ sender: Any?) {
        performRetry()
    }

    @objc private func closePressed(_ sender: Any?) {
        dismiss()
    }

    /// The cursor the toast installs at `point`, in the glass's coordinates.
    /// The whole capsule, controls included, takes the system arrow, as
    /// AppKit buttons do; terminals leave the capsule out of their I-beam.
    public func cursor(at point: NSPoint) -> NSCursor? {
        glass.bounds.contains(point) ? stack.installedCursor : nil
    }

    /// True while keyboard focus rests inside the toast, so Escape and Return
    /// belong to it rather than to the terminal.
    public var holdsKeyboardFocus: Bool {
        guard let window, let responder = window.firstResponder as? NSView else {
            return false
        }
        return responder === glass || responder.isDescendant(of: glass)
    }

    /// Handle Escape and Return while the toast holds keyboard focus. Returns
    /// true when the key was used.
    public func handleKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard holdsKeyboardFocus,
              modifiers.intersection(.deviceIndependentFlagsMask).isEmpty
        else { return false }
        switch keyCode {
        case 36, 76: // Return and keypad Enter
            guard showsRetry else { return false }
            performRetry()
            return true
        case 53: // Escape
            dismiss()
            return true
        default:
            return false
        }
    }

    private func configureCloseImage() {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Icon.paneControl,
            weight: .regular
        )
        closeButton.image = NSImage(
            systemSymbolName: "xmark",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(configuration)
    }

    @objc private func mouseEntered(with event: NSEvent) {
        setCloseHover(true)
    }

    @objc private func mouseExited(with event: NSEvent) {
        setCloseHover(false)
    }

    private func setCloseHover(_ hovering: Bool) {
        closeButton.effectiveAppearance.performAsCurrentDrawingAppearance {
            closeButton.layer?.backgroundColor = hovering
                ? DesignTokens.Fill.hover.cgColor
                : NSColor.clear.cgColor
        }
    }

    /// Escape and Return act only while focus is inside a toast, so the
    /// terminal keeps its own keys.
    private static func ensureKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window,
                  let hostStack = stacks[ObjectIdentifier(window)],
                  let toast = hostStack.toasts.first(where: { $0.holdsKeyboardFocus })
            else { return event }
            let handled = toast.handleKey(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            )
            return handled ? nil : event
        }
    }
}

/// The toast's content. It covers its whole capsule for the pointer: AppKit
/// gives it the arrow, terminals underneath cut it out of their I-beam, and a
/// click on its padding stops here instead of reaching the pane below.
@MainActor
private final class ConnectionToastStack: NSStackView, TerminalCursorCover {
    let installedCursor = NSCursor.arrow

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: installedCursor)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {}
}
