import AppKit

/// Spacing and shape for panes drawn as cards. A workspace without a style
/// tiles its content edge to edge, which is what the geometry tests expect.
public struct WorkspacePaneCardStyle: Equatable, Sendable {
    public var gutter: CGFloat
    public var cornerRadius: CGFloat
    public var headerHeight: CGFloat
    /// Space between the card edge and the content at the sides and bottom,
    /// so text never touches the rounded edge.
    public var contentInset: CGFloat

    public init(
        gutter: CGFloat = 6,
        cornerRadius: CGFloat = 10,
        headerHeight: CGFloat = 30,
        contentInset: CGFloat = 10
    ) {
        self.gutter = gutter
        self.cornerRadius = cornerRadius
        self.headerHeight = headerHeight
        self.contentInset = contentInset
    }

    /// The content rectangle inside a card of `size`, in the card's flipped
    /// coordinates. The split host sizes programs from the same rectangle.
    public func bodyRect(in size: CGSize) -> CGRect {
        CGRect(
            x: contentInset,
            y: headerHeight,
            width: max(0, size.width - contentInset * 2),
            height: max(0, size.height - headerHeight - contentInset)
        )
    }

    public static let standard = WorkspacePaneCardStyle()
}

/// What a pane header shows. The host owns the facts; the card only draws them.
public struct WorkspacePaneHeader: Equatable, Sendable {
    public var symbolName: String
    public var title: String
    public var subtitle: String?

    /// `symbolName` is kept for hosts that pass one; the title line shows
    /// text only, since a program icon would be guessed rather than known.
    public init(symbolName: String = "terminal", title: String, subtitle: String? = nil) {
        self.symbolName = symbolName
        self.title = title
        self.subtitle = subtitle
    }
}

public enum WorkspacePaneHeaderCommand: Equatable, Sendable {
    case splitRight
    case splitDown
    case toggleZoom
    case close
}

/// Shared motion settings so every pane transition feels like one system.
@MainActor
enum WorkspaceMotion {
    static let duration: TimeInterval = 0.28
    static let shortDuration: TimeInterval = 0.18
    /// An overdamped spring approximated as a curve: quick start, soft landing.
    static var spring: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
    }

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    static func animate(
        _ duration: TimeInterval = WorkspaceMotion.duration,
        _ changes: () -> Void,
        completion: (@MainActor () -> Void)? = nil
    ) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? 0 : duration
            context.timingFunction = spring
            context.allowsImplicitAnimation = true
            changes()
        }, completionHandler: completion.map { done in { MainActor.assumeIsolated { done() } } })
    }
}

/// Lets a pane's content follow the workspace focus, so an unfocused pane
/// can stop blinking its cursor.
@MainActor
public protocol WorkspacePaneFocusable: AnyObject {
    func workspacePaneFocusChanged(_ focused: Bool)
}

/// One pane drawn as a continuous-corner card: a quiet title line on the
/// pane's own background, then the content. The focused pane is shown at
/// full brightness with its controls; the others sit under a soft veil.
@MainActor
final class WorkspacePaneCardView: NSView {
    let pane: WorkspaceID
    var style: WorkspacePaneCardStyle {
        didSet { applyStyle() }
    }
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?
    var paneBackgroundColor: NSColor = .textBackgroundColor {
        didSet { applyStyle() }
    }

    private(set) var body: NSView?
    private let header = WorkspacePaneHeaderView()
    private let veil = WorkspacePaneVeilView()
    private var isFocused = false
    private var showsFocus = false

    init(pane: WorkspaceID, style: WorkspacePaneCardStyle) {
        self.pane = pane
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        addSubview(header)
        addSubview(veil)
        header.onCommand = { [weak self] command in
            self?.onCommand?(command)
        }
        header.onActivate = { [weak self] in
            self?.onActivate?()
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    func setBody(_ view: NSView) {
        guard body !== view else { return }
        if let body, body.superview === self {
            body.removeFromSuperview()
        }
        body = view
        addSubview(view, positioned: .below, relativeTo: header)
        (view as? WorkspacePaneFocusable)?.workspacePaneFocusChanged(isFocused || !showsFocus)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func removeBody(_ view: NSView) {
        guard body === view else { return }
        if view.superview === self {
            view.removeFromSuperview()
        }
        body = nil
    }

    /// The content area in the card's own coordinates.
    var bodyRect: NSRect {
        style.bodyRect(in: bounds.size)
    }

    override func layout() {
        super.layout()
        layoutChildren()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        // Keep children in step inside an animation group, where `layout`
        // runs only after the frame has already landed.
        layoutChildren()
    }

    private func layoutChildren() {
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: style.headerHeight)
        body?.frame = bodyRect
        veil.frame = bounds
    }

    func apply(header model: WorkspacePaneHeader, zoomed: Bool) {
        header.apply(model, zoomed: zoomed)
        setAccessibilityLabel(model.subtitle.map { "\(model.title), \($0)" } ?? model.title)
    }

    /// `showsFocus` is false for a lone pane, which is always the active one.
    func setFocus(_ focused: Bool, showsFocus: Bool, animated: Bool) {
        guard focused != isFocused || showsFocus != self.showsFocus else { return }
        isFocused = focused
        self.showsFocus = showsFocus
        let active = focused || !showsFocus
        header.setActive(active, animated: animated)
        veil.update(dimmed: !active, animated: animated)
        (body as? WorkspacePaneFocusable)?.workspacePaneFocusChanged(active)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
        veil.update(dimmed: !(isFocused || !showsFocus), animated: false)
    }

    private func applyStyle() {
        layer?.cornerRadius = style.cornerRadius
        var fill = NSColor.black.cgColor
        var edge = NSColor.black.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            fill = paneBackgroundColor.cgColor
            edge = NSColor.separatorColor.withAlphaComponent(
                WorkspaceMotion.increaseContrast ? 1 : 0.55
            ).cgColor
        }
        layer?.backgroundColor = fill
        // A hairline keeps neighbouring panes apart without a coloured ring.
        layer?.borderColor = edge
        layer?.borderWidth = 0.5
        veil.cornerRadius = style.cornerRadius
        needsLayout = true
    }
}

/// The unfocused veil: a faint dark wash that never takes a click.
@MainActor
private final class WorkspacePaneVeilView: NSView {
    var cornerRadius: CGFloat = 10 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func update(dimmed: Bool, animated: Bool) {
        guard let layer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Increase Contrast keeps the veil lighter so dimmed text stays legible.
        let strength: CGFloat = dark
            ? (WorkspaceMotion.increaseContrast ? 0.14 : 0.24)
            : (WorkspaceMotion.increaseContrast ? 0.03 : 0.05)
        let color = dimmed ? NSColor.black.withAlphaComponent(strength).cgColor : NSColor.clear.cgColor
        CATransaction.begin()
        if animated && !WorkspaceMotion.reduceMotion {
            let animation = CABasicAnimation(keyPath: "backgroundColor")
            animation.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
            animation.toValue = color
            animation.duration = WorkspaceMotion.shortDuration
            animation.timingFunction = WorkspaceMotion.spring
            layer.add(animation, forKey: "backgroundColor")
        } else {
            CATransaction.setDisableActions(true)
        }
        layer.backgroundColor = color
        CATransaction.commit()
    }
}

/// The title line: program name and directory on the pane's own background.
/// The active pane always shows its controls; another pane reveals them
/// while the pointer is over its title line.
@MainActor
private final class WorkspacePaneHeaderView: NSView {
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let controls = NSStackView()
    private let splitRightButton: WorkspacePaneControlButton
    private let splitDownButton: WorkspacePaneControlButton
    private let zoomButton: WorkspacePaneControlButton
    private let closeButton: WorkspacePaneControlButton
    private var tracking: NSTrackingArea?
    private var isHovering = false
    private var isActive = true

    init() {
        splitRightButton = WorkspacePaneControlButton(symbol: "rectangle.split.2x1", label: "Split Right")
        splitDownButton = WorkspacePaneControlButton(symbol: "rectangle.split.1x2", label: "Split Down")
        zoomButton = WorkspacePaneControlButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Zoom Pane")
        closeButton = WorkspacePaneControlButton(symbol: "xmark", label: "Close Pane")
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingHead
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)

        for (button, action) in [
            (splitRightButton, #selector(splitRight(_:))),
            (splitDownButton, #selector(splitDown(_:))),
            (zoomButton, #selector(toggleZoom(_:))),
            (closeButton, #selector(close(_:))),
        ] {
            button.target = self
            button.action = action
            controls.addArrangedSubview(button)
        }
        controls.orientation = .horizontal
        controls.spacing = 4
        controls.wantsLayer = true

        for view in [titleLabel, subtitleLabel, controls] as [NSView] {
            addSubview(view)
        }
        setActive(true, animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    func apply(_ model: WorkspacePaneHeader, zoomed: Bool) {
        titleLabel.stringValue = model.title
        subtitleLabel.stringValue = model.subtitle ?? ""
        let zoomSymbol = zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        zoomButton.setSymbol(zoomSymbol, label: zoomed ? "Restore Pane" : "Zoom Pane")
        needsLayout = true
    }

    func setActive(_ active: Bool, animated: Bool) {
        isActive = active
        titleLabel.textColor = active ? .labelColor : .secondaryLabelColor
        subtitleLabel.textColor = active ? .secondaryLabelColor : .tertiaryLabelColor
        updateControls(animated: animated)
    }

    private var controlsVisible: Bool { isActive || isHovering }

    private func updateControls(animated: Bool) {
        let alpha: CGFloat = controlsVisible ? 1 : 0
        if animated {
            WorkspaceMotion.animate(WorkspaceMotion.shortDuration) {
                controls.animator().alphaValue = alpha
            }
        } else {
            controls.alphaValue = alpha
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12
        let midY = bounds.height / 2
        let controlsSize = controls.fittingSize
        controls.frame = NSRect(
            x: bounds.width - controlsSize.width - 6,
            y: midY - controlsSize.height / 2,
            width: controlsSize.width,
            height: controlsSize.height
        )
        // Labels may run under hidden controls; shown controls keep their room.
        let textLimit = controlsVisible ? controls.frame.minX - 8 : bounds.width - inset
        let titleWidth = min(ceil(titleLabel.attributedStringValue.size().width) + 4, max(0, textLimit - inset))
        titleLabel.frame = NSRect(x: inset, y: midY - 8, width: titleWidth, height: 16)
        let subtitleX = titleLabel.frame.maxX + 4
        subtitleLabel.frame = NSRect(
            x: subtitleX,
            y: midY - 8,
            width: max(0, textLimit - subtitleX),
            height: 16
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovering(false)
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        if event.clickCount == 2 {
            onCommand?(.toggleZoom)
        }
    }

    private func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        updateControls(animated: true)
    }

    // Hidden controls stay reachable for VoiceOver and keyboard users; only
    // the pointer reveal depends on hover.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if !controlsVisible, let hit, hit.isDescendant(of: controls) {
            return self
        }
        return hit
    }

    @objc private func splitRight(_ sender: Any?) { onCommand?(.splitRight) }
    @objc private func splitDown(_ sender: Any?) { onCommand?(.splitDown) }
    @objc private func toggleZoom(_ sender: Any?) { onCommand?(.toggleZoom) }
    @objc private func close(_ sender: Any?) { onCommand?(.close) }
}

/// A borderless symbol button with a soft rounded highlight under the
/// pointer and a deeper one while pressed.
@MainActor
private final class WorkspacePaneControlButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isHovering = false {
        didSet { updateHighlight(animated: true) }
    }

    init(symbol: String, label: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 22))
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        symbolConfiguration = .init(pointSize: 12, weight: .regular, scale: .medium)
        contentTintColor = .secondaryLabelColor
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        setButtonType(.momentaryChange)
        setSymbol(symbol, label: label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 26, height: 22) }

    func setSymbol(_ symbol: String, label: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        toolTip = label
        setAccessibilityLabel(label)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func mouseDown(with event: NSEvent) {
        layer?.backgroundColor = highlight(0.16)
        super.mouseDown(with: event)
        updateHighlight(animated: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHighlight(animated: false)
    }

    private func highlight(_ alpha: CGFloat) -> CGColor {
        var color = NSColor.clear.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        }
        return color
    }

    private func updateHighlight(animated: Bool) {
        contentTintColor = isHovering ? .labelColor : .secondaryLabelColor
        let target = isHovering ? highlight(0.09) : NSColor.clear.cgColor
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated && !WorkspaceMotion.reduceMotion ? WorkspaceMotion.shortDuration : 0)
        layer?.backgroundColor = target
        CATransaction.commit()
    }
}
