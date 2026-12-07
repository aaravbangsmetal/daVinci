import AppKit

/// Colours and control metrics for pane chrome. The app installs the
/// values from its design tokens at launch; Workspace cannot import them
/// because the tokens live in a module that depends on this one. The
/// fallback keeps the standalone tests and previews close to the contract.
public struct WorkspaceChrome: @unchecked Sendable {
    public var frame: NSColor
    public var pane: NSColor
    public var paneDimmed: NSColor
    public var recess: NSColor
    public var highlight: NSColor
    public var headerFont: NSFont
    public var subtitleFont: NSFont
    /// Veil over an unfocused pane, per appearance.
    public var veilAlphaDark: CGFloat
    public var veilAlphaLight: CGFloat
    public var edgeWidth: CGFloat
    public var highlightWidth: CGFloat
    public var textGap: CGFloat
    public var headerIconSize: CGFloat
    public var headerIconLeading: CGFloat
    public var headerTitleLeading: CGFloat
    public var controlSize: CGFloat
    public var controlSymbolSize: CGFloat
    public var controlSpacing: CGFloat
    public var controlTrailing: CGFloat
    public var dividerHitArea: CGFloat
    public var dividerHoverWidth: CGFloat
    public var hoverDuration: TimeInterval

    public init(
        frame: NSColor,
        pane: NSColor,
        paneDimmed: NSColor,
        recess: NSColor,
        highlight: NSColor,
        headerFont: NSFont,
        subtitleFont: NSFont,
        veilAlphaDark: CGFloat,
        veilAlphaLight: CGFloat,
        edgeWidth: CGFloat,
        highlightWidth: CGFloat,
        textGap: CGFloat,
        headerIconSize: CGFloat,
        headerIconLeading: CGFloat,
        headerTitleLeading: CGFloat,
        controlSize: CGFloat,
        controlSymbolSize: CGFloat,
        controlSpacing: CGFloat,
        controlTrailing: CGFloat,
        dividerHitArea: CGFloat,
        dividerHoverWidth: CGFloat,
        hoverDuration: TimeInterval
    ) {
        self.frame = frame
        self.pane = pane
        self.paneDimmed = paneDimmed
        self.recess = recess
        self.highlight = highlight
        self.headerFont = headerFont
        self.subtitleFont = subtitleFont
        self.veilAlphaDark = veilAlphaDark
        self.veilAlphaLight = veilAlphaLight
        self.edgeWidth = edgeWidth
        self.highlightWidth = highlightWidth
        self.textGap = textGap
        self.headerIconSize = headerIconSize
        self.headerIconLeading = headerIconLeading
        self.headerTitleLeading = headerTitleLeading
        self.controlSize = controlSize
        self.controlSymbolSize = controlSymbolSize
        self.controlSpacing = controlSpacing
        self.controlTrailing = controlTrailing
        self.dividerHitArea = dividerHitArea
        self.dividerHoverWidth = dividerHoverWidth
        self.hoverDuration = hoverDuration
    }

    /// Semantic system colours stand in for the token ramp until the app
    /// installs it.
    public static let fallback = WorkspaceChrome(
        frame: .windowBackgroundColor,
        pane: .textBackgroundColor,
        paneDimmed: .textBackgroundColor,
        recess: .separatorColor,
        highlight: .textBackgroundColor,
        headerFont: NSFont.preferredFont(forTextStyle: .body),
        subtitleFont: NSFont.preferredFont(forTextStyle: .body),
        veilAlphaDark: 0.06,
        veilAlphaLight: 0.02,
        edgeWidth: 0.5,
        highlightWidth: 1,
        textGap: 6,
        headerIconSize: 14,
        headerIconLeading: 18,
        headerTitleLeading: 30,
        controlSize: 24,
        controlSymbolSize: 14,
        controlSpacing: 0,
        controlTrailing: 18,
        dividerHitArea: 9,
        dividerHoverWidth: 3,
        hoverDuration: 0.12
    )

    @MainActor public static var current = WorkspaceChrome.fallback
}

/// Spacing and shape for panes drawn as cards. A workspace without a style
/// tiles its content edge to edge, which is what the geometry tests expect.
public struct WorkspacePaneCardStyle: Equatable, Sendable {
    /// Inset from the window edge to the first pane card.
    public var outerInset: CGFloat
    /// Space between two pane cards.
    public var gap: CGFloat
    public var cornerRadius: CGFloat
    public var headerHeight: CGFloat
    /// Space between the card edge and the terminal grid at the sides and
    /// bottom, so text never touches the rounded edge.
    public var padding: CGFloat
    /// Space between the header and the grid.
    public var contentTopGap: CGFloat

    public init(
        outerInset: CGFloat = 8,
        gap: CGFloat = 9,
        cornerRadius: CGFloat = 10,
        headerHeight: CGFloat = 35,
        padding: CGFloat = 10,
        contentTopGap: CGFloat = 6
    ) {
        self.outerInset = outerInset
        self.gap = gap
        self.cornerRadius = cornerRadius
        self.headerHeight = headerHeight
        self.padding = padding
        self.contentTopGap = contentTopGap
    }

    /// The content rectangle inside a card of `size`, in the card's flipped
    /// coordinates. The split host sizes programs from the same rectangle.
    public func bodyRect(in size: CGSize) -> CGRect {
        let top = headerHeight + contentTopGap
        return CGRect(
            x: padding,
            y: top,
            width: max(0, size.width - padding * 2),
            height: max(0, size.height - top - padding)
        )
    }

    /// Set by the app from its design tokens alongside `WorkspaceChrome`.
    @MainActor public static var standard = WorkspacePaneCardStyle()
}

/// What a pane header shows. The host owns the facts; the card only draws them.
public struct WorkspacePaneHeader: Equatable, Sendable {
    public var symbolName: String
    public var title: String
    public var subtitle: String?

    /// `symbolName` is kept for hosts that pass one; the title line shows
    /// text only, since a program icon would be guessed rather than known.
    public init(symbolName: String = "apple.terminal", title: String, subtitle: String? = nil) {
        self.symbolName = symbolName
        self.title = title
        self.subtitle = subtitle
    }
}

public enum WorkspacePaneHeaderCommand: Equatable, Sendable {
    case splitRight
    case splitDown
    case newWindow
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

/// One pane drawn as a continuous-corner card: a title line on the pane's
/// own surface, then the content. The edge is a dark hairline with a faint
/// inner highlight, never a light border. Unfocused panes sit under a faint
/// veil; their text keeps its colour.
@MainActor
final class WorkspacePaneCardView: NSView {
    let pane: WorkspaceID
    var style: WorkspacePaneCardStyle {
        didSet { applyStyle() }
    }
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?
    /// The pane surface, which the terminal background matches.
    var paneBackgroundColor: NSColor = WorkspaceChrome.current.pane {
        didSet { applyStyle() }
    }

    private(set) var body: NSView?
    private let header = WorkspacePaneHeaderView()
    private let overlay = WorkspacePaneOverlayView()
    /// The top-left pane sits under the window's traffic lights, so its
    /// header starts after them instead of at the usual title inset.
    var reservesTrafficLights = false {
        didSet {
            guard reservesTrafficLights != oldValue else { return }
            header.reservesTrafficLights = reservesTrafficLights
            needsLayout = true
        }
    }
    private var isFocused = false
    private var showsFocus = false
    private var tracking: NSTrackingArea?

    private var isActive: Bool { isFocused || !showsFocus }

    init(pane: WorkspaceID, style: WorkspacePaneCardStyle) {
        self.pane = pane
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        addSubview(header)
        addSubview(overlay)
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
        (view as? WorkspacePaneFocusable)?.workspacePaneFocusChanged(isActive)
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
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(style.headerHeight, bounds.height))
        header.reservesTrafficLights = reservesTrafficLights
        body?.frame = bodyRect
        overlay.frame = bounds
    }

    /// The header's height, for render checks.
    var headerFrameHeight: CGFloat { header.frame.height }
    /// The pane's content inset, so a check can confirm the grid clears the
    /// header.
    var contentTop: CGFloat { style.headerHeight + style.contentTopGap }

    func apply(header model: WorkspacePaneHeader, zoomed: Bool) {
        header.apply(model, zoomed: zoomed)
        setAccessibilityLabel(model.subtitle.map { "\(model.title), \($0)" } ?? model.title)
    }

    /// `showsFocus` is false for a lone pane, which is always the active one.
    func setFocus(_ focused: Bool, showsFocus: Bool, animated: Bool) {
        guard focused != isFocused || showsFocus != self.showsFocus else { return }
        isFocused = focused
        self.showsFocus = showsFocus
        applyStyle()
        header.setActive(isActive, animated: animated)
        overlay.update(dimmed: !isActive, focused: isActive, animated: animated)
        (body as? WorkspacePaneFocusable)?.workspacePaneFocusChanged(isActive)
    }

    // Controls appear while the pointer is anywhere over the pane.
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

    override func mouseEntered(with event: NSEvent) { header.setHovering(true) }
    override func mouseExited(with event: NSEvent) { header.setHovering(false) }

    var areControlsVisible: Bool { header.controlsVisible }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
        overlay.update(dimmed: !isActive, focused: isActive, animated: false)
    }

    private func applyStyle() {
        layer?.cornerRadius = style.cornerRadius
        // One fill for every pane, matching the terminal paper; a different
        // card tone would show as a band around an unfocused grid.
        let fillColor = paneBackgroundColor
        var fill = NSColor.black.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            fill = fillColor.cgColor
        }
        layer?.backgroundColor = fill
        overlay.cornerRadius = style.cornerRadius
        needsLayout = true
    }
}

/// Above the content: the unfocused veil and the pane edge. It never takes
/// a click.
@MainActor
private final class WorkspacePaneOverlayView: NSView {
    var cornerRadius: CGFloat = 0 {
        didSet { needsLayout = true }
    }

    private let veil = CALayer()
    private let recess = CALayer()
    private let highlight = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for sublayer in [veil, highlight, recess] {
            sublayer.cornerCurve = .continuous
            layer?.addSublayer(sublayer)
        }
        setAccessibilityElement(false)
        applyEdge()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        let chrome = WorkspaceChrome.current
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veil.frame = bounds
        veil.cornerRadius = cornerRadius
        recess.frame = bounds
        recess.cornerRadius = cornerRadius
        // The highlight sits just inside the hairline, concentric with it.
        let inset = chrome.edgeWidth
        highlight.frame = bounds.insetBy(dx: inset, dy: inset)
        highlight.cornerRadius = max(0, cornerRadius - inset)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyEdge()
    }

    private func applyEdge() {
        let chrome = WorkspaceChrome.current
        effectiveAppearance.performAsCurrentDrawingAppearance {
            recess.borderColor = chrome.recess.cgColor
            highlight.borderColor = chrome.highlight.cgColor
        }
        recess.borderWidth = chrome.edgeWidth
        highlight.borderWidth = chrome.highlightWidth
    }

    func update(dimmed: Bool, focused: Bool, animated: Bool) {
        let chrome = WorkspaceChrome.current
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let wash: NSColor = dark
            ? NSColor.black.withAlphaComponent(chrome.veilAlphaDark)
            : NSColor.black.withAlphaComponent(chrome.veilAlphaLight)
        let color = dimmed ? wash.cgColor : NSColor.clear.cgColor
        CATransaction.begin()
        if animated && !WorkspaceMotion.reduceMotion {
            let animation = CABasicAnimation(keyPath: "backgroundColor")
            animation.fromValue = veil.presentation()?.backgroundColor ?? veil.backgroundColor
            animation.toValue = color
            animation.duration = WorkspaceMotion.shortDuration
            animation.timingFunction = WorkspaceMotion.spring
            veil.add(animation, forKey: "backgroundColor")
        } else {
            CATransaction.setDisableActions(true)
        }
        veil.backgroundColor = color
        // Only the focused pane carries the inner highlight; unfocused panes
        // have no light outline at all.
        highlight.borderWidth = focused ? chrome.highlightWidth : 0
        CATransaction.commit()
    }

    var veilColor: CGColor? { veil.backgroundColor }
}

/// The title line: program name and folder. Controls show on the active
/// pane and while the pointer is over the pane.
@MainActor
private final class WorkspacePaneHeaderView: NSView {
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?
    var reservesTrafficLights = false {
        didSet { if reservesTrafficLights != oldValue { needsLayout = true } }
    }

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let titleLine = NSStackView()
    private let controls = NSStackView()
    private let splitRightButton: NSButton
    private let splitDownButton: NSButton
    private let newWindowButton: NSButton
    private let zoomButton: NSButton
    private let closeButton: NSButton
    private var isHovering = false
    private var isActive = true

    init() {
        splitRightButton = Self.makeButton(symbol: "rectangle.split.2x1", label: "Split Right")
        splitDownButton = Self.makeButton(symbol: "rectangle.split.1x2", label: "Split Down")
        newWindowButton = Self.makeButton(symbol: "square.on.square", label: "New Window")
        zoomButton = Self.makeButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Zoom Pane")
        closeButton = Self.makeButton(symbol: "xmark", label: "Close Pane")
        super.init(frame: .zero)

        let chrome = WorkspaceChrome.current
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .secondaryLabelColor
        iconView.setAccessibilityElement(false)
        titleLabel.font = chrome.headerFont
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        // The program name keeps its full width; the folder gives way first.
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        subtitleLabel.font = chrome.subtitleFont
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingHead
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLine.orientation = .horizontal
        titleLine.alignment = .firstBaseline
        titleLine.spacing = chrome.textGap
        titleLine.detachesHiddenViews = true
        for view in [iconView, titleLabel, subtitleLabel] as [NSView] {
            titleLine.addArrangedSubview(view)
        }

        for (button, action) in [
            (splitRightButton, #selector(splitRight(_:))),
            (splitDownButton, #selector(splitDown(_:))),
            (newWindowButton, #selector(newWindow(_:))),
            (zoomButton, #selector(toggleZoom(_:))),
            (closeButton, #selector(close(_:))),
        ] {
            button.target = self
            button.action = action
            controls.addArrangedSubview(button)
        }
        controls.orientation = .horizontal
        controls.spacing = chrome.controlSpacing
        controls.wantsLayer = true

        zoomButton.setButtonType(.pushOnPushOff)
        for view in [titleLine, controls] as [NSView] {
            addSubview(view)
        }
        updateControls(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private static func makeButton(symbol: String, label: String) -> NSButton {
        let chrome = WorkspaceChrome.current
        let button = NSButton()
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: chrome.controlSymbolSize, weight: .regular)
        button.contentTintColor = .secondaryLabelColor
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: chrome.controlSize),
            button.heightAnchor.constraint(equalToConstant: chrome.controlSize),
        ])
        setSymbol(button, symbol: symbol, label: label)
        return button
    }

    private static func setSymbol(_ button: NSButton, symbol: String, label: String) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    override var isFlipped: Bool { true }

    func apply(_ model: WorkspacePaneHeader, zoomed: Bool) {
        let chrome = WorkspaceChrome.current
        let symbol = NSImage(systemSymbolName: model.symbolName, accessibilityDescription: nil)
        // The symbol scales with the title's font, so both share a baseline.
        iconView.image = symbol?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: chrome.headerFont.pointSize, weight: .regular)
        )
        titleLabel.stringValue = model.title
        subtitleLabel.stringValue = model.subtitle ?? ""
        subtitleLabel.isHidden = model.subtitle?.isEmpty ?? true
        // A zoomed pane shows its toggle on, with the selected bezel.
        zoomButton.state = zoomed ? .on : .off
        let zoomSymbol = zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        Self.setSymbol(zoomButton, symbol: zoomSymbol, label: zoomed ? "Restore Pane" : "Zoom Pane")
        needsLayout = true
    }

    /// Text keeps its colour on an unfocused pane; only the veil marks it.
    func setActive(_ active: Bool, animated: Bool) {
        isActive = active
        updateControls(animated: animated)
    }

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        updateControls(animated: true)
    }

    var controlsVisible: Bool { isActive || isHovering }

    private func updateControls(animated: Bool) {
        let alpha: CGFloat = controlsVisible ? 1 : 0
        if animated && !WorkspaceMotion.reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = WorkspaceChrome.current.hoverDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                controls.animator().alphaValue = alpha
            }
        } else {
            controls.alphaValue = alpha
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let chrome = WorkspaceChrome.current
        let midY = bounds.height / 2
        let controlsSize = controls.fittingSize
        // The last control's centre sits a fixed distance from the trailing
        // edge; the box stays inside the header.
        let controlsTrailing = chrome.controlTrailing - chrome.controlSize / 2
        controls.frame = NSRect(
            x: bounds.width - controlsSize.width - controlsTrailing,
            y: midY - controlsSize.height / 2,
            width: controlsSize.width,
            height: controlsSize.height
        )

        let leading = trafficLightsTrailing().map { $0 + chrome.headerIconLeading }
            ?? chrome.headerIconLeading
        // Labels may run under hidden controls; shown controls keep their room.
        let textLimit = controlsVisible
            ? controls.frame.minX - chrome.textGap
            : bounds.width - chrome.headerIconLeading
        let lineSize = titleLine.fittingSize
        titleLine.frame = NSRect(
            x: leading,
            y: (midY - lineSize.height / 2).rounded(),
            width: max(0, min(lineSize.width, textLimit - leading)),
            height: lineSize.height
        )
    }

    /// The trailing edge of the window's own zoom button in this view, when
    /// this header shares the row with it. Full screen hides the buttons, so
    /// the header then starts at its usual inset.
    private func trafficLightsTrailing() -> CGFloat? {
        guard reservesTrafficLights,
              let window,
              !window.styleMask.contains(.fullScreen),
              let zoom = window.standardWindowButton(.zoomButton),
              let host = zoom.superview,
              !zoom.isHidden
        else { return nil }
        return convert(zoom.frame, from: host).maxX
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowFullScreenChanged(_:)), name: name, object: window
            )
        }
    }

    @objc private func windowFullScreenChanged(_ note: Notification) {
        needsLayout = true
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        if event.clickCount == 2 {
            onCommand?(.toggleZoom)
        }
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
    @objc private func newWindow(_ sender: Any?) { onCommand?(.newWindow) }
    @objc private func toggleZoom(_ sender: Any?) { onCommand?(.toggleZoom) }
    @objc private func close(_ sender: Any?) { onCommand?(.close) }
}
