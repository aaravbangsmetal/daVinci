import AppKit

/// Spacing and shape for panes drawn as cards. A workspace without a style
/// tiles its content edge to edge, which is what the geometry tests expect.
public struct WorkspacePaneCardStyle: Equatable, Sendable {
    public var gutter: CGFloat
    public var cornerRadius: CGFloat
    public var headerHeight: CGFloat

    public init(gutter: CGFloat = 6, cornerRadius: CGFloat = 10, headerHeight: CGFloat = 26) {
        self.gutter = gutter
        self.cornerRadius = cornerRadius
        self.headerHeight = headerHeight
    }

    public static let standard = WorkspacePaneCardStyle()
}

/// What a pane header shows. The host owns the facts; the card only draws them.
public struct WorkspacePaneHeader: Equatable, Sendable {
    public var symbolName: String
    public var title: String
    public var subtitle: String?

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

/// One pane drawn as a continuous-corner card: a slim header above the pane
/// content, an accent ring when focused and a gentle dim when not.
@MainActor
final class WorkspacePaneCardView: NSView {
    let pane: WorkspaceID
    var style: WorkspacePaneCardStyle {
        didSet { applyStyle() }
    }
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?

    private(set) var body: NSView?
    private let header = WorkspacePaneHeaderView()
    private let overlay = WorkspacePaneOverlayView()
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
        NSRect(
            x: 0,
            y: style.headerHeight,
            width: bounds.width,
            height: max(0, bounds.height - style.headerHeight)
        )
    }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: style.headerHeight)
        body?.frame = bodyRect
        overlay.frame = bounds
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        // Keep children in step inside an animation group, where `layout`
        // runs only after the frame has already landed.
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: style.headerHeight)
        body?.frame = bodyRect
        overlay.frame = bounds
    }

    func apply(header model: WorkspacePaneHeader, zoomed: Bool) {
        header.apply(model, zoomed: zoomed)
        setAccessibilityLabel(model.subtitle.map { "\(model.title), \($0)" } ?? model.title)
    }

    /// `showsFocus` is false for a lone pane, which needs no ring.
    func setFocus(_ focused: Bool, showsFocus: Bool, animated: Bool) {
        guard focused != isFocused || showsFocus != self.showsFocus else { return }
        isFocused = focused
        self.showsFocus = showsFocus
        header.setEmphasized(focused || !showsFocus)
        overlay.update(focused: focused, showsFocus: showsFocus, animated: animated)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
        overlay.update(focused: isFocused, showsFocus: showsFocus, animated: false)
    }

    private func applyStyle() {
        layer?.cornerRadius = style.cornerRadius
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        overlay.cornerRadius = style.cornerRadius
        needsLayout = true
    }
}

/// Draws the focus ring and the unfocused dim. It never takes a click.
@MainActor
private final class WorkspacePaneOverlayView: NSView {
    var cornerRadius: CGFloat = 10 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func update(focused: Bool, showsFocus: Bool, animated: Bool) {
        guard let layer else { return }
        let contrast = WorkspaceMotion.increaseContrast
        let accent = NSColor.controlAccentColor
        var border = NSColor.clear.cgColor
        var width: CGFloat = 0
        var dim = NSColor.clear.cgColor
        if showsFocus {
            if focused {
                border = accent.withAlphaComponent(contrast ? 1 : 0.7).cgColor
                width = contrast ? 2 : 1.5
            } else {
                border = NSColor.separatorColor.cgColor
                width = contrast ? 1 : 0.5
                if !contrast {
                    var tone = NSColor.black
                    effectiveAppearance.performAsCurrentDrawingAppearance {
                        tone = NSColor.windowBackgroundColor
                    }
                    dim = tone.withAlphaComponent(0.28).cgColor
                }
            }
        }
        CATransaction.begin()
        if animated && !WorkspaceMotion.reduceMotion {
            CATransaction.setAnimationDuration(WorkspaceMotion.shortDuration)
            CATransaction.setAnimationTimingFunction(WorkspaceMotion.spring)
            for (key, from, to) in [
                ("borderColor", layer.borderColor, border),
                ("backgroundColor", layer.backgroundColor, dim),
            ] {
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = from
                animation.toValue = to
                layer.add(animation, forKey: key)
            }
            let widthAnimation = CABasicAnimation(keyPath: "borderWidth")
            widthAnimation.fromValue = layer.borderWidth
            widthAnimation.toValue = width
            layer.add(widthAnimation, forKey: "borderWidth")
        } else {
            CATransaction.setDisableActions(true)
        }
        layer.borderColor = border
        layer.borderWidth = width
        layer.backgroundColor = dim
        CATransaction.commit()
    }
}

/// The slim title strip. Its controls appear only while the pointer is over
/// the pane header, so a quiet layout stays quiet.
@MainActor
private final class WorkspacePaneHeaderView: NSView {
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?

    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let controls = NSStackView()
    private let splitRightButton: NSButton
    private let splitDownButton: NSButton
    private let zoomButton: NSButton
    private let closeButton: NSButton
    private var tracking: NSTrackingArea?
    private var isHovering = false

    init() {
        splitRightButton = Self.button("square.split.2x1", label: "Split Right")
        splitDownButton = Self.button("square.split.1x2", label: "Split Down")
        zoomButton = Self.button("arrow.up.left.and.arrow.down.right", label: "Zoom Pane")
        closeButton = Self.button("xmark", label: "Close Pane")
        super.init(frame: .zero)

        icon.imageScaling = .scaleProportionallyDown
        icon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        icon.setAccessibilityElement(false)

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .tertiaryLabelColor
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
        controls.spacing = 2
        controls.wantsLayer = true
        controls.alphaValue = 0

        for view in [icon, titleLabel, subtitleLabel, controls] as [NSView] {
            addSubview(view)
        }
        setEmphasized(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    private static func button(_ symbol: String, label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.frame.size = NSSize(width: 20, height: 18)
        return button
    }

    func apply(_ model: WorkspacePaneHeader, zoomed: Bool) {
        if icon.image == nil || icon.image?.accessibilityDescription != model.symbolName {
            let image = NSImage(systemSymbolName: model.symbolName, accessibilityDescription: model.symbolName)
            icon.image = image
        }
        titleLabel.stringValue = model.title
        subtitleLabel.stringValue = model.subtitle ?? ""
        let zoomSymbol = zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let zoomLabel = zoomed ? "Restore Pane" : "Zoom Pane"
        zoomButton.image = NSImage(systemSymbolName: zoomSymbol, accessibilityDescription: zoomLabel)
        zoomButton.toolTip = zoomLabel
        zoomButton.setAccessibilityLabel(zoomLabel)
        needsLayout = true
    }

    func setEmphasized(_ emphasized: Bool) {
        titleLabel.textColor = emphasized ? .labelColor : .secondaryLabelColor
        icon.contentTintColor = emphasized ? .secondaryLabelColor : .tertiaryLabelColor
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 9
        let midY = bounds.height / 2
        icon.frame = NSRect(x: inset, y: midY - 7, width: 14, height: 14)
        let controlsSize = controls.fittingSize
        controls.frame = NSRect(
            x: bounds.width - controlsSize.width - 5,
            y: midY - controlsSize.height / 2,
            width: controlsSize.width,
            height: controlsSize.height
        )
        let textX = icon.frame.maxX + 6
        // The labels may run under hidden controls; while they are shown the
        // text yields its space to them.
        let textLimit = (isHovering ? controls.frame.minX - 6 : bounds.width - inset)
        let titleWidth = min(ceil(titleLabel.attributedStringValue.size().width) + 6, max(0, textLimit - textX))
        titleLabel.frame = NSRect(x: textX, y: midY - 8, width: titleWidth, height: 16)
        let subtitleX = titleLabel.frame.maxX + 6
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
        WorkspaceMotion.animate(WorkspaceMotion.shortDuration) {
            controls.animator().alphaValue = hovering ? 1 : 0
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    // Hidden controls stay reachable for VoiceOver and keyboard users; only
    // the pointer reveal is hover based.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if !isHovering, let hit, hit.isDescendant(of: controls) {
            return self
        }
        return hit
    }

    @objc private func splitRight(_ sender: Any?) { onCommand?(.splitRight) }
    @objc private func splitDown(_ sender: Any?) { onCommand?(.splitDown) }
    @objc private func toggleZoom(_ sender: Any?) { onCommand?(.toggleZoom) }
    @objc private func close(_ sender: Any?) { onCommand?(.close) }
}
