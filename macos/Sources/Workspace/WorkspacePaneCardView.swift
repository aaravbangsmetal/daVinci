import AppKit

/// Colours and control metrics for pane chrome. The app installs the
/// values from its design tokens at launch; Workspace cannot import them
/// because the tokens live in a module that depends on this one. The
/// fallback keeps the standalone tests and previews close to the contract.
public struct WorkspaceChrome: @unchecked Sendable {
    public var headerFont: NSFont
    public var subtitleFont: NSFont
    /// Space between the title and the path.
    public var titleToPath: CGFloat
    /// Space between the text and the control cluster.
    public var textGap: CGFloat
    /// Space between two header controls.
    public var headerControls: CGFloat
    public var controlSize: CGFloat
    /// Wraps the header's control stack in the system glass on macOS 26+.
    /// The fallback returns the stack itself, so older systems show it alone.
    public var makeGlassCapsule: @MainActor (NSView, CGFloat) -> NSView
    /// Gap between the standard window buttons and the first header's content.
    public var windowButtonGap: CGFloat
    public var paneInset: CGFloat
    public var paneGap: CGFloat
    public var paneRadius: CGFloat
    public var paneHeaderHeight: CGFloat
    public var panePadding: CGFloat
    public var paneContentGap: CGFloat
    /// Alpha of the dimming veil over an unfocused pane.
    public var focusDim: CGFloat
    public var focusDuration: TimeInterval
    public var structuralDuration: TimeInterval
    /// The unfocused-pane veil colour: black in dark, white in light.
    public var focusVeil: NSColor
    /// The pane paper alpha when Translucent panes is on.
    public var translucentPaneAlpha: CGFloat
    /// Applies the token pane edge, or removes it, in the current appearance.
    public var applyEdge: @MainActor (NSView, Bool) -> Void

    public init(
        headerFont: NSFont,
        subtitleFont: NSFont,
        titleToPath: CGFloat,
        textGap: CGFloat,
        headerControls: CGFloat,
        controlSize: CGFloat,
        makeGlassCapsule: @escaping @MainActor (NSView, CGFloat) -> NSView,
        windowButtonGap: CGFloat,
        paneInset: CGFloat,
        paneGap: CGFloat,
        paneRadius: CGFloat,
        paneHeaderHeight: CGFloat,
        panePadding: CGFloat,
        paneContentGap: CGFloat,
        focusDim: CGFloat,
        focusDuration: TimeInterval,
        structuralDuration: TimeInterval,
        focusVeil: NSColor,
        translucentPaneAlpha: CGFloat,
        applyEdge: @escaping @MainActor (NSView, Bool) -> Void
    ) {
        self.headerFont = headerFont
        self.subtitleFont = subtitleFont
        self.titleToPath = titleToPath
        self.textGap = textGap
        self.headerControls = headerControls
        self.controlSize = controlSize
        self.makeGlassCapsule = makeGlassCapsule
        self.windowButtonGap = windowButtonGap
        self.paneInset = paneInset
        self.paneGap = paneGap
        self.paneRadius = paneRadius
        self.paneHeaderHeight = paneHeaderHeight
        self.panePadding = panePadding
        self.paneContentGap = paneContentGap
        self.focusDim = focusDim
        self.focusDuration = focusDuration
        self.structuralDuration = structuralDuration
        self.focusVeil = focusVeil
        self.translucentPaneAlpha = translucentPaneAlpha
        self.applyEdge = applyEdge
    }

    /// Semantic system colours and the contract metrics stand in for the
    /// tokens until the app installs them.
    public static let fallback = WorkspaceChrome(
        headerFont: NSFont.preferredFont(forTextStyle: .body),
        subtitleFont: NSFont.preferredFont(forTextStyle: .body),
        titleToPath: 6,
        textGap: 6,
        headerControls: 4,
        controlSize: 24,
        makeGlassCapsule: { content, _ in content },
        windowButtonGap: 10,
        paneInset: 8,
        paneGap: 8,
        paneRadius: 10,
        paneHeaderHeight: 35,
        panePadding: 10,
        paneContentGap: 6,
        focusDim: 0.2,
        focusDuration: 0.15,
        structuralDuration: 0.2,
        focusVeil: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
        },
        translucentPaneAlpha: 0.82,
        applyEdge: { view, shows in
            view.wantsLayer = true
            guard let layer = view.layer else { return }
            guard shows else {
                layer.borderWidth = 0
                return
            }
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                layer.borderColor = NSColor.separatorColor.cgColor
            }
            layer.borderWidth = 0.5
        }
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
        outerInset: CGFloat,
        gap: CGFloat,
        cornerRadius: CGFloat,
        headerHeight: CGFloat,
        padding: CGFloat,
        contentTopGap: CGFloat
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

    /// The app's token values, installed alongside `WorkspaceChrome`. The
    /// standalone tests read the fallback through the same property.
    @MainActor public static var standard: WorkspacePaneCardStyle {
        let chrome = WorkspaceChrome.current
        return WorkspacePaneCardStyle(
            outerInset: chrome.paneInset,
            gap: chrome.paneGap,
            cornerRadius: chrome.paneRadius,
            headerHeight: chrome.paneHeaderHeight,
            padding: chrome.panePadding,
            contentTopGap: chrome.paneContentGap
        )
    }
}

/// What a pane header shows. The host owns the facts; the card only draws them.
public struct WorkspacePaneHeader: Equatable, Sendable {
    public var title: String
    /// The path as shown beside the title, with the home directory shortened.
    public var subtitle: String?
    /// The untruncated path for the path label's tooltip.
    public var fullPath: String?
    /// The display form of a bound shortcut, per command. A command without
    /// an entry shows no chord.
    public var shortcuts: [WorkspacePaneHeaderCommand: String]

    public init(
        title: String,
        subtitle: String? = nil,
        fullPath: String? = nil,
        shortcuts: [WorkspacePaneHeaderCommand: String] = [:]
    ) {
        self.title = title
        self.subtitle = subtitle
        self.fullPath = fullPath
        self.shortcuts = shortcuts
    }
}

public enum WorkspacePaneHeaderCommand: Hashable, Sendable {
    case splitRight
    case splitDown
    case newWindow
    case toggleZoom
    case close
}

/// What a double-click on the title bar does, from System Settings › Desktop &
/// Dock › "Double-click a window's title bar to". The preference is a string
/// in the global domain; a missing value means the system default, Maximize.
public enum TitleBarDoubleClickAction: Equatable, Sendable {
    case zoom
    case minimize
    case none

    public init(preference: String?) {
        switch preference {
        case "Minimize":
            self = .minimize
        case "None":
            self = .none
        default:
            self = .zoom
        }
    }

    @MainActor
    public func perform(on window: NSWindow?) {
        switch self {
        case .zoom:
            window?.zoom(nil)
        case .minimize:
            window?.miniaturize(nil)
        case .none:
            break
        }
    }
}

/// Shared motion settings so every pane transition feels like one system.
@MainActor
enum WorkspaceMotion {
    /// Structural changes such as a card appearing or closing.
    static var duration: TimeInterval { WorkspaceChrome.current.structuralDuration }
    /// Focus moving from one pane to another.
    static var focusDuration: TimeInterval { WorkspaceChrome.current.focusDuration }
    static var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(name: .easeInEaseOut)
    }

    /// Code-level overrides for the accessibility and appearance checks. They
    /// never touch the system setting.
    static var reduceMotionOverride: Bool?
    static var increaseContrastOverride: Bool?
    static var reduceTransparencyOverride: Bool?

    static var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var increaseContrast: Bool {
        increaseContrastOverride ?? NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    static var reduceTransparency: Bool {
        reduceTransparencyOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    static func animate(
        _ duration: TimeInterval = WorkspaceMotion.duration,
        _ changes: () -> Void,
        completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
        let handler: (@Sendable () -> Void)?
        if let completion {
            handler = { @Sendable in
                MainActor.assumeIsolated { completion() }
            }
        } else {
            handler = nil
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? 0 : duration
            context.timingFunction = timingFunction
            context.allowsImplicitAnimation = true
            changes()
        }, completionHandler: handler)
    }
}

/// Lets a pane's content follow the workspace focus, so an unfocused pane
/// can stop blinking its cursor.
@MainActor
public protocol WorkspacePaneFocusable: AnyObject {
    func workspacePaneFocusChanged(_ focused: Bool)
}

/// One pane drawn as a continuous-corner card: the terminal paper, a title
/// line and the content. Separation from the window comes from the material
/// behind the card; no edge is drawn at rest. An unfocused pane carries a
/// translucent veil so the focused pane is unmistakable.
@MainActor
final class WorkspacePaneCardView: NSView {
    let pane: WorkspaceID
    var style: WorkspacePaneCardStyle {
        didSet { applyStyle() }
    }
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?
    /// The pane surface, which the terminal background matches.
    var paneBackgroundColor: NSColor = .textBackgroundColor {
        didSet { needsDisplay = true }
    }
    /// `pane.dimInactive`: dim this card when it is not the focused pane.
    var dimsInactivePanes = true {
        didSet { updateFocusVeil(animated: false) }
    }
    /// `pane.translucent`: draw the paper at `translucentPaneAlpha` over the
    /// window material. Off while Reduce Transparency is on.
    var translucent = false {
        didSet {
            guard translucent != oldValue else { return }
            needsDisplay = true
            needsLayout = true
        }
    }
    /// `pane.headerControls = always`: keep the controls visible on every
    /// pane, not only the focused one and the pointer's pane.
    var headerControlsAlways = false {
        didSet { header.showsControlsAlways = headerControlsAlways }
    }

    /// The paper alpha this card is drawing: 1 unless Translucent panes is on
    /// and Reduce Transparency is off.
    var paperAlpha: CGFloat {
        guard translucent, !WorkspaceMotion.reduceTransparency else { return 1 }
        return WorkspaceChrome.current.translucentPaneAlpha
    }

    private(set) var body: NSView?
    private let header = WorkspacePaneHeaderView()
    private let veil = PaneFocusVeil()
    /// The paper around the body. It is a shape rather than the card layer's
    /// background so the terminal's own translucent paper is not painted
    /// twice underneath it.
    private let paper = CAShapeLayer()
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
        paper.fillRule = .evenOdd
        layer?.addSublayer(paper)
        addSubview(header)
        // The veil is the topmost layer: it covers the header and the content
        // but lets every mouse event through to them.
        addSubview(veil)
        header.onCommand = { [weak self] command in
            self?.onCommand?(command)
        }
        header.onActivate = { [weak self] in
            self?.onActivate?()
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("pane.card")
        header.padding = style.padding
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        updatePaperLayer()
        updateEdge()
    }

    /// The paper fills the card except the terminal body, which draws its own
    /// translucent paper. One layer over the window material, not two.
    private func updatePaperLayer() {
        let alpha = paperAlpha
        let fill = paneBackgroundColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = alpha < 1 ? NSColor.clear.cgColor : fill.cgColor
        }
        paper.isHidden = alpha >= 1
        guard alpha < 1 else {
            paper.path = nil
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            paper.fillColor = fill.withAlphaComponent(alpha).cgColor
        }
        paper.frame = bounds
        let bodyRect = style.bodyRect(in: bounds.size)
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(bodyRect)
        paper.path = path
    }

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

    /// Space, in points from the card's leading edge, that the header leaves
    /// for the standard window buttons. Only the top-left card reserves any;
    /// the header view itself starts after the reservation, so no header
    /// element ever sits under a button.
    var windowButtonLeading: CGFloat = 0 {
        didSet {
            guard windowButtonLeading != oldValue else { return }
            needsLayout = true
        }
    }

    /// Only the top row's headers act as the title bar: they drag the window
    /// and follow the double-click preference.
    var isTitleBarRow = false {
        didSet { header.isTitleBarRow = isTitleBarRow }
    }

    /// The line, in the card's coordinates, that the header's content follows
    /// so it meets the standard window buttons. Nil keeps the normal centre.
    var titleBarContentCentre: CGFloat? {
        didSet { if titleBarContentCentre != oldValue { needsLayout = true } }
    }

    /// The content area in the card's own coordinates.
    var bodyRect: NSRect {
        style.bodyRect(in: bounds.size)
    }

    override func layout() {
        super.layout()
        layoutChildren()
        applyCornerRadius()
        updatePaperLayer()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        // Keep children in step inside an animation group, where `layout`
        // runs only after the frame has already landed.
        layoutChildren()
    }

    private func layoutChildren() {
        let leading = min(max(0, windowButtonLeading), bounds.width)
        header.frame = NSRect(
            x: leading,
            y: 0,
            width: max(0, bounds.width - leading),
            height: min(style.headerHeight, bounds.height)
        )
        header.padding = style.padding
        header.contentCentre = titleBarContentCentre.map { $0 - header.frame.minY }
        body?.frame = bodyRect
        veil.frame = bounds
    }

    /// The header's height, for render checks.
    var headerFrameHeight: CGFloat { header.frame.height }
    /// The header's title frame in the card's coordinates, for checks.
    var headerTitleFrame: NSRect { convert(header.titleFrame, from: header) }
    /// The header's frame in the card's coordinates, for checks.
    var headerFrame: NSRect { header.frame }
    /// The pane's content inset, so a check can confirm the grid clears the
    /// header.
    var contentTop: CGFloat { style.headerHeight + style.contentTopGap }
    /// The focus veil's current alpha, for checks.
    var veilAlphaValue: CGFloat { veil.alphaValue }
    /// The veil's own hit test, for checks that the mouse passes through.
    func veilHitTest(_ point: NSPoint) -> NSView? { veil.hitTest(point) }

    func apply(header model: WorkspacePaneHeader, zoomed: Bool) {
        header.apply(model, zoomed: zoomed)
        setAccessibilityLabel(model.subtitle.map { "\(model.title), \($0)" } ?? model.title)
    }

    /// `showsFocus` is false for a lone pane, which is always the active one.
    func setFocus(_ focused: Bool, showsFocus: Bool, animated: Bool) {
        let changed = focused != isFocused || showsFocus != self.showsFocus
        isFocused = focused
        self.showsFocus = showsFocus
        if changed {
            header.setActive(isActive, animated: animated)
            (body as? WorkspacePaneFocusable)?.workspacePaneFocusChanged(isActive)
        }
        updateFocusVeil(animated: animated && changed)
    }

    /// Dims an unfocused pane only while two or more panes are visible. The
    /// caller passes `showsFocus` false for a single or zoomed pane.
    private func updateFocusVeil(animated: Bool) {
        let dimmed = dimsInactivePanes && showsFocus && !isFocused
        let alpha = dimmed ? WorkspaceChrome.current.focusDim : 0
        guard alpha != veil.alphaValue else { return }
        if animated, window?.isVisible == true, !WorkspaceMotion.reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = WorkspaceMotion.focusDuration
                context.timingFunction = WorkspaceMotion.timingFunction
                veil.animator().alphaValue = alpha
            }
        } else {
            veil.alphaValue = alpha
        }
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
    /// The header's controls, for checks.
    var headerControlButtons: [NSButton] { header.controlButtons }
    /// The controls' frames in the card's coordinates, for checks.
    var headerControlFrames: [NSRect] {
        header.controlFrames.map { convert($0, from: header) }
    }
    /// The header's More menu, for checks.
    var headerMoreMenu: NSMenu { header.moreMenuForTesting }
    /// The path label's tooltip, for checks.
    var headerPathToolTip: String? { header.pathToolTip }
    /// The path label's frame in the card's coordinates, for checks.
    var headerPathFrame: NSRect { convert(header.pathFrame, from: header) }
    /// Code-level hover for the offscreen evidence renders.
    func setHeaderHoveredForCheck(_ hovered: Bool) {
        header.setHoverPreviewForCheck(hovered)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NSWorkspace.shared.notificationCenter
        center.removeObserver(
            self,
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        guard window != nil else { return }
        center.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    @objc private func accessibilityDisplayOptionsChanged(_ note: Notification) {
        applyStyle()
        updateFocusVeil(animated: false)
    }

    /// Re-reads the accessibility display options. The render checks call this
    /// with their override instead of changing the system setting.
    func refreshForAccessibilityDisplay() {
        accessibilityDisplayOptionsChanged(Notification(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    #if compiler(>=6.4)
    /// Ask AppKit for a radius concentric with the container, never below the
    /// pane token.
    @available(macOS 27.0, *)
    override var cornerConfiguration: NSViewCornerConfiguration? {
        .uniformCorners(radius: .containerConcentric(style.cornerRadius))
    }

    @available(macOS 27.0, *)
    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        applyCornerRadius()
    }
    #endif

    private func applyCornerRadius() {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *), let radii = effectiveCornerRadii {
            // Uniform corners resolve to one radius; take the largest so no
            // corner is clipped short.
            layer?.cornerRadius = max(
                max(radii.topLeft, radii.topRight),
                max(radii.bottomLeft, radii.bottomRight)
            )
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
            return
        }
        #endif
        layer?.cornerRadius = style.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    private func applyStyle() {
        applyCornerRadius()
        header.padding = style.padding
        updateEdge()
        updatePaperLayer()
        needsDisplay = true
        needsLayout = true
    }

    /// No edge at rest. Increase Contrast asks for the one separator hairline.
    private func updateEdge() {
        WorkspaceChrome.current.applyEdge(self, WorkspaceMotion.increaseContrast)
    }
}

/// The dimming layer over an unfocused pane. It covers the content and the
/// header, but it never takes the mouse: the terminal below keeps its clicks,
/// drags and the I-beam pointer.
@MainActor
final class PaneFocusVeil: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        let veil = WorkspaceChrome.current.focusVeil
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = veil.cgColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}


/// A pane header control acts on the first click in an inactive window, as a
/// title-bar control does, instead of only activating the window. While the
/// pointer is inside, the glyph steps up from tertiary to secondary text.
@MainActor
private final class HeaderButton: NSButton {
    private var hoverTracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    func setHovering(_ hovering: Bool) {
        contentTintColor = hovering ? .secondaryLabelColor : .tertiaryLabelColor
    }
}

/// The title line: program name and folder, then the control cluster. The
/// title and path share a horizontal stack; the cluster sits at the trailing
/// edge. Auto Layout decides how much text fits, so the controls never overlap
/// it, and the header view itself stays frame-placed by the card.
///
/// Controls show on the active pane and while the pointer is over the pane.
@MainActor
private final class WorkspacePaneHeaderView: NSView {
    var onCommand: ((WorkspacePaneHeaderCommand) -> Void)?
    var onActivate: (() -> Void)?
    var padding: CGFloat = 10 {
        didSet {
            guard padding != oldValue else { return }
            updateControlAnchors()
            needsUpdateConstraints = true
        }
    }
    /// Only the top row's headers act as the title bar.
    var isTitleBarRow = false
    /// The content line in the header's coordinates, when it must meet the
    /// standard window buttons instead of the header's own centre.
    var contentCentre: CGFloat? {
        didSet {
            guard contentCentre != oldValue else { return }
            needsUpdateConstraints = true
        }
    }

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let textStack = NSStackView()
    private let controlStack: NSStackView
    private let controlsHost: NSView
    private let buttons: [NSButton]
    private var isHovering = false
    private var isActive = true
    private var zoomed = false
    private let clusterWidth: CGFloat
    private var textLeading: NSLayoutConstraint?
    private var controlsLeading: NSLayoutConstraint?
    private var controlsTrailing: NSLayoutConstraint?
    private var textCentre: NSLayoutConstraint?
    private var controlsCentre: NSLayoutConstraint?
    private var usesTrailingAnchor = true

    private lazy var moreMenu: NSMenu = makeMoreMenu()

    init() {
        let chrome = WorkspaceChrome.current
        let splitRight = Self.makeButton(
            symbol: "rectangle.split.2x1",
            label: "Split Right",
            identifier: "pane.header.splitRight"
        )
        let splitDown = Self.makeButton(
            symbol: "rectangle.split.1x2",
            label: "Split Down",
            identifier: "pane.header.splitDown"
        )
        let close = Self.makeButton(
            symbol: "xmark",
            label: "Close",
            identifier: "pane.header.close"
        )
        let more = Self.makeButton(
            symbol: "ellipsis",
            label: "More",
            identifier: "pane.header.more"
        )
        let allButtons = [splitRight, splitDown, close, more]
        buttons = allButtons
        clusterWidth = CGFloat(allButtons.count) * chrome.controlSize
            + CGFloat(allButtons.count - 1) * chrome.headerControls

        controlStack = NSStackView(views: allButtons)
        controlStack.orientation = .horizontal
        controlStack.alignment = .centerY
        controlStack.spacing = chrome.headerControls
        controlStack.detachesHiddenViews = true
        controlStack.translatesAutoresizingMaskIntoConstraints = false
        controlStack.setContentHuggingPriority(.required, for: .horizontal)
        controlStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        controlStack.setAccessibilityElement(false)

        controlsHost = chrome.makeGlassCapsule(
            controlStack,
            chrome.controlSize / 2
        )
        controlsHost.translatesAutoresizingMaskIntoConstraints = false
        controlsHost.setAccessibilityElement(false)

        super.init(frame: .zero)

        // A title row is one group for the live-window checks and VoiceOver.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("pane.header")

        titleLabel.font = chrome.headerFont
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setAccessibilityIdentifier("pane.header.title")
        titleLabel.setContentCompressionResistancePriority(
            NSLayoutConstraint.Priority(rawValue: 251),
            for: .horizontal
        )
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = chrome.subtitleFont
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setAccessibilityIdentifier("pane.header.path")
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        textStack.orientation = .horizontal
        textStack.alignment = .centerY
        textStack.spacing = chrome.titleToPath
        textStack.detachesHiddenViews = true
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        addSubview(textStack)
        addSubview(controlsHost)

        for (button, action) in [
            (splitRight, #selector(splitRightPressed(_:))),
            (splitDown, #selector(splitDownPressed(_:))),
            (close, #selector(closePressed(_:))),
            (more, #selector(showMoreMenu(_:))),
        ] {
            button.target = self
            button.action = action
        }

        let textLeading = textStack.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: padding
        )
        let controlsLeading = controlsHost.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: padding
        )
        let controlsTrailing = controlsHost.trailingAnchor.constraint(
            equalTo: trailingAnchor,
            constant: -padding
        )
        textLeading.isActive = true
        self.textLeading = textLeading
        self.controlsLeading = controlsLeading
        self.controlsTrailing = controlsTrailing

        // The text yields to the cluster, so the two never overlap. The
        // cluster keeps its button count, control size and spacing exactly.
        let textTrailing = textStack.trailingAnchor.constraint(
            lessThanOrEqualTo: controlsHost.leadingAnchor,
            constant: -chrome.textGap
        )
        textTrailing.priority = NSLayoutConstraint.Priority(rawValue: 999)
        textTrailing.isActive = true

        controlsHost.widthAnchor.constraint(equalToConstant: clusterWidth).isActive = true
        controlsHost.heightAnchor.constraint(equalToConstant: chrome.controlSize).isActive = true

        let textCentre = textStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        let controlsCentre = controlsHost.centerYAnchor.constraint(equalTo: centerYAnchor)
        textCentre.isActive = true
        controlsCentre.isActive = true
        self.textCentre = textCentre
        self.controlsCentre = controlsCentre

        updateControlAnchors(force: true)
        updateControls(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private static func makeButton(symbol: String, label: String, identifier: String) -> HeaderButton {
        let chrome = WorkspaceChrome.current
        let fallback = NSImage(size: NSSize(width: chrome.controlSize, height: chrome.controlSize))
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? fallback
        let button = HeaderButton(image: image, target: nil, action: nil)
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.controlSize = .small
        button.symbolConfiguration = .init(scale: .small)
        button.contentTintColor = .tertiaryLabelColor
        button.imagePosition = .imageOnly
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: chrome.controlSize).isActive = true
        button.heightAnchor.constraint(equalToConstant: chrome.controlSize).isActive = true
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            button.borderShape = .circle
        }
        #endif
        return button
    }

    private static func tooltip(_ label: String, _ shortcut: String?) -> String {
        guard let shortcut, !shortcut.isEmpty else { return label }
        return "\(label) (\(shortcut))"
    }

    private func makeMoreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let zoom = NSMenuItem(
            title: "Zoom Pane",
            action: #selector(toggleZoomFromMenu(_:)),
            keyEquivalent: ""
        )
        zoom.target = self
        let newWindow = NSMenuItem(
            title: "New Window",
            action: #selector(newWindowFromMenu(_:)),
            keyEquivalent: ""
        )
        newWindow.target = self
        menu.addItem(zoom)
        menu.addItem(newWindow)
        return menu
    }

    override var isFlipped: Bool { true }

    override func updateConstraints() {
        let centre = contentCentre ?? bounds.height / 2
        let offset = centre - bounds.height / 2
        textCentre?.constant = offset
        controlsCentre?.constant = offset
        textLeading?.constant = padding
        controlsLeading?.constant = padding
        controlsTrailing?.constant = -padding
        super.updateConstraints()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateControlAnchors()
        needsUpdateConstraints = true
    }

    /// The cluster follows the trailing edge while it fits beside the padding.
    /// Below that it starts at the leading edge and clips at the card, so it
    /// never spills over the neighbouring pane. Split Right stays reachable.
    private func updateControlAnchors(force: Bool = false) {
        let fits = bounds.width >= padding * 2 + clusterWidth
        guard force || fits != usesTrailingAnchor else { return }
        usesTrailingAnchor = fits
        controlsTrailing?.isActive = fits
        controlsLeading?.isActive = !fits
    }

    func apply(_ model: WorkspacePaneHeader, zoomed: Bool) {
        titleLabel.stringValue = model.title
        subtitleLabel.stringValue = model.subtitle ?? ""
        subtitleLabel.isHidden = model.subtitle?.isEmpty ?? true
        subtitleLabel.toolTip = model.fullPath ?? model.subtitle
        self.zoomed = zoomed
        moreMenu.item(at: 0)?.state = zoomed ? .on : .off
        for (button, command, label) in [
            (buttons[0], WorkspacePaneHeaderCommand.splitRight, "Split Right"),
            (buttons[1], .splitDown, "Split Down"),
            (buttons[2], .close, "Close"),
        ] {
            button.toolTip = Self.tooltip(label, model.shortcuts[command])
        }
        needsLayout = true
    }

    /// Text keeps its colour on an unfocused pane; the controls hide.
    func setActive(_ active: Bool, animated: Bool) {
        isActive = active
        updateControls(animated: animated)
    }

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        updateControls(animated: true)
    }

    /// Code-level hover for the offscreen evidence renders. The mouse-owned
    /// tracking areas call the same tint change.
    func setHoverPreviewForCheck(_ hovered: Bool) {
        setHovering(hovered)
        for button in buttons {
            (button as? HeaderButton)?.setHovering(hovered)
        }
    }

    /// `pane.headerControls = always` keeps the cluster visible everywhere.
    var showsControlsAlways = false {
        didSet {
            guard showsControlsAlways != oldValue else { return }
            updateControls(animated: false)
        }
    }

    var controlsVisible: Bool { showsControlsAlways || isActive || isHovering }

    /// The title label's frame, for checks.
    var titleFrame: NSRect { convert(titleLabel.bounds, from: titleLabel) }
    /// The path label's frame, for checks.
    var pathFrame: NSRect { convert(subtitleLabel.bounds, from: subtitleLabel) }
    /// The path label's tooltip, for checks.
    var pathToolTip: String? { subtitleLabel.toolTip }
    /// The four controls, for checks.
    var controlButtons: [NSButton] { buttons }
    /// The controls' frames in the header's coordinates, for checks.
    var controlFrames: [NSRect] {
        buttons.map { convert($0.bounds, from: $0) }
    }
    /// The More menu, for checks.
    var moreMenuForTesting: NSMenu { moreMenu }

    private func updateControls(animated: Bool) {
        let alpha: CGFloat = controlsVisible ? 1 : 0
        if animated && window?.isVisible == true && !WorkspaceMotion.reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = WorkspaceChrome.current.focusDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                controlsHost.animator().alphaValue = alpha
            }
        } else {
            controlsHost.alphaValue = alpha
        }
        needsLayout = true
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        guard isTitleBarRow else { return }
        if event.clickCount == 2 {
            doubleClickAction.perform(on: window)
        } else {
            // The top row stands in for the title bar: dragging its empty area
            // moves the window, exactly as the system title bar would.
            window?.performDrag(with: event)
        }
    }

    /// The group covers its controls, so the default hit test would answer
    /// with the header itself. Answer with the control under the point in
    /// screen coordinates; the rest of the empty row stays the header for
    /// drags.
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        if let button = buttons.first(where: { $0.accessibilityFrame().contains(point) }) {
            return button
        }
        return super.accessibilityHitTest(point)
    }

    private var doubleClickAction: TitleBarDoubleClickAction {
        TitleBarDoubleClickAction(
            preference: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
        )
    }

    // Hidden controls stay reachable for VoiceOver and keyboard users; only
    // the pointer reveal depends on hover. The labels and the empty header
    // belong to the header itself so a drag there moves the window.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard controlsVisible else { return self }
        if buttons.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) {
            return hit
        }
        return self
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        moreMenu.item(at: 0)?.state = zoomed ? .on : .off
        if let event = NSApp.currentEvent {
            NSMenu.popUpContextMenu(moreMenu, with: event, for: sender)
        } else {
            let point = NSPoint(
                x: 0,
                y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY
            )
            moreMenu.popUp(positioning: nil, at: point, in: sender)
        }
    }

    @objc private func splitRightPressed(_ sender: Any?) { onCommand?(.splitRight) }
    @objc private func splitDownPressed(_ sender: Any?) { onCommand?(.splitDown) }
    @objc private func closePressed(_ sender: Any?) { onCommand?(.close) }
    @objc private func toggleZoomFromMenu(_ sender: Any?) { onCommand?(.toggleZoom) }
    @objc private func newWindowFromMenu(_ sender: Any?) { onCommand?(.newWindow) }
}
