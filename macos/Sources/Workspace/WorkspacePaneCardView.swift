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
    /// A header control's symbol size inside the 26 pt box.
    public var symbolPointSize: CGFloat
    /// The rounded hover and pressed fill under one control.
    public var headerControlRadius: CGFloat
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
    /// A pane's paper when it is not focused.
    public var panePaper: NSColor
    /// The focused pane's raised paper.
    public var focusedPaper: NSColor
    /// The paper alpha over the card material when the pane material is Glass.
    public var paneGlassAlpha: CGFloat
    /// The header control capsule at rest, on hover and while pressed. The
    /// capsule is a normal control surface, so it has no glass.
    public var headerControl: NSColor
    public var headerControlHover: NSColor
    public var headerControlPressed: NSColor
    /// Applies the token pane edge, or removes it, in the current appearance.
    public var applyEdge: @MainActor (NSView, Bool) -> Void

    public init(
        headerFont: NSFont,
        subtitleFont: NSFont,
        titleToPath: CGFloat,
        textGap: CGFloat,
        headerControls: CGFloat,
        controlSize: CGFloat,
        symbolPointSize: CGFloat,
        headerControlRadius: CGFloat,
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
        panePaper: NSColor,
        focusedPaper: NSColor,
        paneGlassAlpha: CGFloat,
        headerControl: NSColor,
        headerControlHover: NSColor,
        headerControlPressed: NSColor,
        applyEdge: @escaping @MainActor (NSView, Bool) -> Void
    ) {
        self.headerFont = headerFont
        self.subtitleFont = subtitleFont
        self.titleToPath = titleToPath
        self.textGap = textGap
        self.headerControls = headerControls
        self.controlSize = controlSize
        self.symbolPointSize = symbolPointSize
        self.headerControlRadius = headerControlRadius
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
        self.panePaper = panePaper
        self.focusedPaper = focusedPaper
        self.paneGlassAlpha = paneGlassAlpha
        self.headerControl = headerControl
        self.headerControlHover = headerControlHover
        self.headerControlPressed = headerControlPressed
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
        controlSize: 26,
        symbolPointSize: 13,
        headerControlRadius: 6,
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
        panePaper: .textBackgroundColor,
        focusedPaper: fallbackFocusedPaper,
        paneGlassAlpha: 0.82,
        headerControl: .quaternarySystemFill,
        headerControlHover: .tertiarySystemFill,
        headerControlPressed: .secondarySystemFill,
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

    /// The token value without importing the token module: the text
    /// background lifted toward the label colour in both appearances.
    static var fallbackFocusedPaper: NSColor {
        NSColor(name: nil) { appearance in
            var paper = NSColor.textBackgroundColor
            appearance.performAsCurrentDrawingAppearance {
                let mix: CGFloat =
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? 0.06
                    : 0.04
                paper = NSColor.textBackgroundColor.blended(
                    withFraction: mix,
                    of: NSColor.labelColor
                ) ?? NSColor.textBackgroundColor
            }
            return paper
        }
    }

    @MainActor public static var current = WorkspaceChrome.fallback
}

/// The pane surface behind the terminal paper. Glass lets the system
/// material show through the paper; Paper paints it opaque. Reduce
/// Transparency always uses Paper.
public enum PaneMaterial: Equatable, Sendable {
    case glass
    case paper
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
    /// True while the foreground program is actively producing output. The
    /// header shows a small native spinner before the title.
    public var isBusy: Bool
    /// The display form of a bound shortcut, per command. A command without
    /// an entry shows no chord.
    public var shortcuts: [WorkspacePaneHeaderCommand: String]

    public init(
        title: String,
        subtitle: String? = nil,
        fullPath: String? = nil,
        shortcuts: [WorkspacePaneHeaderCommand: String] = [:],
        isBusy: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.fullPath = fullPath
        self.shortcuts = shortcuts
        self.isBusy = isBusy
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
    /// The card's paper and the alpha the content paints on top of it. The
    /// card fills the whole card, so the alpha is 0 and the grid shows the
    /// one paper; Reduce Transparency can raise it when the terminal must
    /// paint the paper itself.
    func workspacePanePaperChanged(_ paper: NSColor, bodyAlpha: CGFloat)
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
    /// The terminal palette's paper, kept for hosts that still report it. The
    /// card draws the installed pane tokens instead, so the header and the
    /// grid stay one surface in light, dark and Increase Contrast.
    var paneBackgroundColor: NSColor = .textBackgroundColor {
        didSet { needsDisplay = true }
    }
    /// `pane.dimInactive`: dim this card when it is not the focused pane.
    var dimsInactivePanes = true {
        didSet { updateFocusVeil(animated: false) }
    }
    /// The pane surface. Glass lets the system material show through the
    /// paper; Paper paints it opaque. Reduce Transparency forces Paper.
    var paneMaterial: PaneMaterial = .glass {
        didSet {
            guard paneMaterial != oldValue else { return }
            updatePaperLayer()
            updateBodyPaper()
            needsLayout = true
        }
    }
    /// `pane.headerControls = always`: keep the controls visible on every
    /// pane, not only the focused one and the pointer's pane.
    var headerControlsAlways = false {
        didSet { header.showsControlsAlways = headerControlsAlways }
    }
    /// The pre-v2 name for `paneMaterial == .glass`.
    var translucent: Bool {
        get { paneMaterial == .glass }
        set { paneMaterial = newValue ? .glass : .paper }
    }

    /// The material this card is drawing after Reduce Transparency.
    var effectivePaneMaterial: PaneMaterial {
        WorkspaceMotion.reduceTransparency ? .paper : paneMaterial
    }

    /// The paper alpha this card is drawing: 1 in Paper, the glass alpha over
    /// the material in Glass.
    var paperAlpha: CGFloat {
        effectivePaneMaterial == .glass ? WorkspaceChrome.current.paneGlassAlpha : 1
    }

    /// The card's paper: the focused colour while it is active, the normal
    /// pane paper otherwise. A lone pane is active, so it never reads duller
    /// than the paper of a focused pane.
    var paperColor: NSColor {
        isActive ? WorkspaceChrome.current.focusedPaper : WorkspaceChrome.current.panePaper
    }

    private(set) var body: NSView?
    private let header = WorkspacePaneHeaderView()
    private let veil = PaneFocusVeil()
    /// The system material behind a Glass card's paper. It covers the whole
    /// card, so the header and the terminal read as one surface, and the
    /// window material shows through the paper alpha.
    private let cardMaterial = NSVisualEffectView()
    /// The paper above the material. The card paints it once for the whole
    /// card and the terminal stays transparent on top, so the header and the
    /// grid cannot differ by a double composite.
    private let paperHost = NSView()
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
        cardMaterial.material = .contentBackground
        cardMaterial.blendingMode = .withinWindow
        cardMaterial.state = .followsWindowActiveState
        cardMaterial.autoresizingMask = [.width, .height]
        cardMaterial.isHidden = true
        addSubview(cardMaterial)
        // The paper sits above the material and below the header, content and
        // veil.
        paperHost.wantsLayer = true
        paperHost.autoresizingMask = [.width, .height]
        addSubview(paperHost)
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

    /// The card paints one paper for the header, the padding and the grid.
    /// In Glass it sits at the token alpha over the card material; in Paper
    /// it is opaque. The terminal stays transparent on top.
    private func updatePaperLayer() {
        let alpha = paperAlpha
        cardMaterial.isHidden = alpha >= 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            paperHost.layer?.backgroundColor = paperColor.withAlphaComponent(alpha).cgColor
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    func setBody(_ view: NSView) {
        guard body !== view else { return }
        if let body, body.superview === self {
            body.removeFromSuperview()
        }
        body = view
        addSubview(view, positioned: .below, relativeTo: header)
        (view as? WorkspacePaneFocusable)?.workspacePaneFocusChanged(isActive)
        updateBodyPaper()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// The card paints the paper for the whole card, so the body stays
    /// transparent and shows it. A placeholder does the same; the card's own
    /// paper is the surface.
    private func updateBodyPaper() {
        guard let body else { return }
        if let focusable = body as? WorkspacePaneFocusable {
            focusable.workspacePanePaperChanged(paperColor, bodyAlpha: 0)
        } else if let placeholder = body as? WorkspacePanePlaceholderView {
            placeholder.setPaper(paperColor, alpha: 0)
        }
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
        cardMaterial.frame = bounds
        paperHost.frame = bounds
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
    /// The paper layer's alpha, for checks.
    var paperLayerAlpha: CGFloat { paperHost.layer?.backgroundColor?.alpha ?? 1 }
    /// True when the paper view covers the whole card, for checks.
    var paperCoversCard: Bool { paperHost.frame == bounds }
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
            updatePaperLayer()
            updateBodyPaper()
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
    /// The controls' configured symbol sizes, for checks.
    var headerControlSymbolSizes: [CGFloat] { header.controlSymbolPointSizes }
    /// The header's More menu, for checks.
    var headerMoreMenu: NSMenu { header.moreMenuForTesting }
    /// The path label's tooltip, for checks.
    var headerPathToolTip: String? { header.pathToolTip }
    /// The path label's frame in the card's coordinates, for checks.
    var headerPathFrame: NSRect { convert(header.pathFrame, from: header) }
    /// The rounded capsule around the header controls, for checks.
    var headerCapsule: NSView? { header.controlCapsule }
    /// Code-level hover for the offscreen evidence renders.
    func setHeaderHoveredForCheck(_ hovered: Bool) {
        header.setHoverPreviewForCheck(hovered)
    }
    /// Code-level press for the offscreen evidence renders.
    func setHeaderPressedForCheck(_ pressed: Bool) {
        header.setPressedPreviewForCheck(pressed)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // AppKit attaches the effect view's own layers when the card enters a
        // window; put the paper back above them so the header shares it.
        addSubview(paperHost, positioned: .above, relativeTo: cardMaterial)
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
        updateBodyPaper()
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
/// title-bar control does, instead of only activating the window. Its rounded
/// layer fill and glyph step up from the quiet rest state while the pointer is
/// inside, and step further while it is pressed.
@MainActor
private final class HeaderButton: NSButton {
    private var hoverTracking: NSTrackingArea?
    private var isHovering = false
    private var isPressed = false
    /// The configured symbol size, for the header checks.
    var symbolPointSize: CGFloat = 0

    /// A header control's clickable box is exactly the token square. The
    /// default alignment insets would stretch it past the capsule.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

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

    override func mouseDown(with event: NSEvent) {
        setPressed(true)
        super.mouseDown(with: event)
        setPressed(false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    func setHovering(_ hovering: Bool) {
        guard isHovering != hovering else { return }
        isHovering = hovering
        updateFill()
    }

    func setPressed(_ pressed: Bool) {
        guard isPressed != pressed else { return }
        isPressed = pressed
        updateFill()
    }

    /// The rest state is clear; hover and press use the header-control fills.
    func updateFill() {
        let chrome = WorkspaceChrome.current
        contentTintColor = isHovering || isPressed ? .labelColor : .secondaryLabelColor
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = chrome.headerControlRadius
        let fill: NSColor
        if isPressed {
            fill = chrome.headerControlPressed
        } else if isHovering {
            fill = chrome.headerControlHover
        } else {
            fill = .clear
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
        }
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
    private let activity = NSProgressIndicator()
    private let controlStack: NSStackView
    /// The rounded control surface around the stack. It is a plain view with a
    /// layer fill, never glass.
    private let capsule = NSView()
    private let controlsHost: NSView
    private let buttons: [NSButton]
    private var isHovering = false
    private var isActive = true
    private var showsActivity = false
    private var zoomed = false
    private let clusterWidth: CGFloat
    private var textLeading: NSLayoutConstraint?
    private var textAfterActivity: NSLayoutConstraint?
    private var controlsLeading: NSLayoutConstraint?
    private var controlsTrailing: NSLayoutConstraint?
    private var textCentre: NSLayoutConstraint?
    private var controlsCentre: NSLayoutConstraint?
    private var activityCentre: NSLayoutConstraint?
    private var usesTrailingAnchor = true
    private var reservesActivity = true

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

        capsule.wantsLayer = true
        capsule.layer?.cornerCurve = .continuous
        capsule.layer?.cornerRadius = chrome.controlSize / 2
        capsule.layer?.masksToBounds = true
        capsule.translatesAutoresizingMaskIntoConstraints = false
        capsule.setAccessibilityElement(false)
        capsule.addSubview(controlStack)
        NSLayoutConstraint.activate([
            controlStack.leadingAnchor.constraint(equalTo: capsule.leadingAnchor),
            controlStack.trailingAnchor.constraint(equalTo: capsule.trailingAnchor),
            controlStack.topAnchor.constraint(equalTo: capsule.topAnchor),
            controlStack.bottomAnchor.constraint(equalTo: capsule.bottomAnchor),
        ])
        controlsHost = capsule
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

        // A native spinner before the title. It keeps its intrinsic width
        // while stopped, so showing or hiding it never shifts the title.
        // AppKit draws the small spinner in its standard secondary chrome
        // tone; NSProgressIndicator has no tint property.
        activity.style = .spinning
        activity.controlSize = .small
        activity.isDisplayedWhenStopped = false
        activity.translatesAutoresizingMaskIntoConstraints = false
        activity.setAccessibilityLabel("Program running")
        activity.setAccessibilityIdentifier("pane.header.activity")
        activity.setAccessibilityElement(false)

        addSubview(activity)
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
        let activityLeading = activity.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: padding
        )
        let textAfterActivity = textStack.leadingAnchor.constraint(
            equalTo: activity.trailingAnchor,
            constant: chrome.headerControls / 4
        )
        let controlsLeading = controlsHost.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: padding
        )
        let controlsTrailing = controlsHost.trailingAnchor.constraint(
            equalTo: trailingAnchor,
            constant: -padding
        )
        activityLeading.isActive = true
        textAfterActivity.isActive = true
        self.textLeading = textLeading
        self.textAfterActivity = textAfterActivity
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
        let activityCentre = activity.centerYAnchor.constraint(equalTo: centerYAnchor)
        textCentre.isActive = true
        controlsCentre.isActive = true
        activityCentre.isActive = true
        self.textCentre = textCentre
        self.controlsCentre = controlsCentre
        self.activityCentre = activityCentre

        updateControlAnchors(force: true)
        updateControls(animated: false)
        updateCapsuleFill()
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
        button.isBordered = false
        button.symbolConfiguration = .init(
            pointSize: chrome.symbolPointSize,
            weight: .regular
        )
        button.symbolPointSize = chrome.symbolPointSize
        button.imagePosition = .imageOnly
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: chrome.controlSize).isActive = true
        button.heightAnchor.constraint(equalToConstant: chrome.controlSize).isActive = true
        button.updateFill()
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
        activityCentre?.constant = offset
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
        let activityWidth = activity.intrinsicContentSize.width
        let activityGap = WorkspaceChrome.current.headerControls / 4
        let reserves = fits
            && bounds.width >= padding * 2 + activityWidth + activityGap + clusterWidth
        guard force || fits != usesTrailingAnchor || reserves != reservesActivity else { return }
        usesTrailingAnchor = fits
        reservesActivity = reserves
        controlsTrailing?.isActive = fits
        controlsLeading?.isActive = !fits
        activity.isHidden = !reserves
        textAfterActivity?.isActive = reserves
        textLeading?.isActive = !reserves
    }

    func apply(_ model: WorkspacePaneHeader, zoomed: Bool) {
        titleLabel.stringValue = model.title
        subtitleLabel.stringValue = model.subtitle ?? ""
        subtitleLabel.isHidden = model.subtitle?.isEmpty ?? true
        subtitleLabel.toolTip = model.fullPath ?? model.subtitle
        if model.isBusy != showsActivity {
            showsActivity = model.isBusy
            activity.setAccessibilityElement(showsActivity)
            if showsActivity {
                activity.startAnimation(nil)
            } else {
                activity.stopAnimation(nil)
            }
        }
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

    /// Code-level press for the offscreen evidence renders. It marks the first
    /// control so the render shows the pressed fill next to the resting ones.
    func setPressedPreviewForCheck(_ pressed: Bool) {
        (buttons.first as? HeaderButton)?.setPressed(pressed)
    }

    /// The rounded capsule around the controls, for checks.
    var controlCapsule: NSView { capsule }

    /// The semantic fill has to be resolved again for the current appearance.
    private func updateCapsuleFill() {
        capsule.layer?.cornerRadius = WorkspaceChrome.current.controlSize / 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            capsule.layer?.backgroundColor = WorkspaceChrome.current.headerControl.cgColor
        }
        for button in buttons {
            (button as? HeaderButton)?.updateFill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCapsuleFill()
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
    /// The configured symbol size of each control, for checks.
    var controlSymbolPointSizes: [CGFloat] {
        buttons.map { ($0 as? HeaderButton)?.symbolPointSize ?? 0 }
    }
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

    /// The pointer's place when a fallback window drag began. macOS 27.2's
    /// server-side drag can end without beginning for a custom title row, so
    /// the header moves the frame itself on that release.
    private var manualDragOrigin: NSPoint?
    private var manualDragPointer: NSPoint?

    /// The server drag ends without beginning on macOS 27.2. Later systems get
    /// the system drag back; earlier ones never had the regression.
    private static var movesWithPointer: Bool {
        if #available(macOS 28.0, *) { return false }
        if #available(macOS 27.2, *) { return true }
        return false
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        guard isTitleBarRow else { return }
        if event.clickCount == 2 {
            doubleClickAction.perform(on: window)
            return
        }
        if Self.movesWithPointer {
            manualDragOrigin = window?.frame.origin
            manualDragPointer = NSEvent.mouseLocation
        } else {
            // The top row stands in for the title bar: dragging its empty area
            // moves the window, exactly as the system title bar would.
            window?.performDrag(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let origin = manualDragOrigin, let start = manualDragPointer else {
            super.mouseDragged(with: event)
            return
        }
        let now = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(
            x: origin.x + now.x - start.x,
            y: origin.y + now.y - start.y
        ))
    }

    override func mouseUp(with event: NSEvent) {
        manualDragOrigin = nil
        manualDragPointer = nil
        super.mouseUp(with: event)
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
