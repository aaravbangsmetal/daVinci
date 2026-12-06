import AppKit
import QuartzCore

/// Accessible tab element. `NSAccessibilityElement` supplies the role, label
/// and value; this subclass only turns a VoiceOver press into a selection.
private final class TabAccessibilityElement: NSAccessibilityElement {
    var onPress: (@MainActor () -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        MainActor.assumeIsolated { onPress() }
        return true
    }
}

private final class TabRenameField: NSTextField {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Draws the strip's contents above the title-bar material. It takes no
/// events; the strip handles every click so hit testing has one owner.
private final class TabStripCanvas: NSView {
    var drawContents: ((NSRect) -> Void)?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        drawContents?(dirtyRect)
    }
}

/// The title bar's tab strip.
///
/// It is the first item of the window's toolbar (`TabToolbar`), which places
/// it after the traffic lights and centres it in the title-bar band. Tabs are
/// 28 pt, touch each other, and show a program mark, a title and a close
/// control on hover. The machine control and the new-tab button are toolbar
/// items of their own.
///
/// The view owns no model. Call `reload(items:selectedIndex:)` after a model
/// change and answer the callbacks. Geometry comes from `TabStripLayout`, so
/// hit testing is exact; what is drawn follows that geometry, so inserts,
/// removals and reflow animate. A dragged tab follows the pointer directly.
/// Reduce Motion makes every change immediate.
@MainActor
public final class TabStripView: NSView, NSTextFieldDelegate {
    public private(set) var items: [TabStripItem] = []
    public private(set) var selectedIndex: Int = 0

    /// A tab was selected by a click or key. The host selects it in its model
    /// and calls `reload`.
    public var onSelect: ((Int) -> Void)?
    /// The close control or Command-W was used.
    public var onClose: ((Int) -> Void)?
    /// The new-tab toolbar item or Command-T was used.
    public var onNewTab: (() -> Void)?
    /// Inline rename finished. `nil` clears the explicit name.
    public var onRename: ((Int, String?) -> Void)?
    /// A drag reorder finished. Both indices are final positions.
    public var onMove: ((Int, Int) -> Void)?
    /// The user asked to move the tab to another window.
    public var onMoveToNewWindow: ((Int) -> Void)?
    /// The machine identity changed; the toolbar's machine control follows.
    public var onIdentityChange: (() -> Void)?

    /// The machine or session this window shows. The toolbar's machine
    /// control displays it; an empty string shows the symbol alone.
    public var identityTitle: String = TabStripView.localMachineName {
        didSet {
            guard identityTitle != oldValue else { return }
            onIdentityChange?()
        }
    }

    /// `true` for a remote machine; only the identity's symbol changes.
    public var identityIsRemote = false {
        didSet {
            guard identityIsRemote != oldValue else { return }
            onIdentityChange?()
        }
    }

    /// Supplies the machine menu. It is a static hook so the machine
    /// controller can serve every window without the window session knowing
    /// about machines.
    public static var identityMenuProvider: (@MainActor (TabStripView) -> NSMenu?)?

    public var identitySymbolName: String {
        identityIsRemote ? "server.rack" : Self.localMachineSymbolName
    }

    /// `laptopcomputer` or `desktopcomputer`, from the hardware model.
    public static let localMachineSymbolName: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "desktopcomputer" }
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        let model = String(cString: bytes)
        return model.hasPrefix("MacBook") ? "laptopcomputer" : "desktopcomputer"
    }()

    private var stripLayout = TabStripLayout(items: [], width: 0)
    /// Exposed so the host and tests can tell how far an overflowing strip
    /// has scrolled. Only the view changes it.
    public private(set) var scrollOffset: CGFloat = 0
    private enum Hover: Equatable {
        case tab(Int)
        case close(Int)
    }

    private var hover: Hover?
    private var trackingArea: NSTrackingArea?
    private var dragState: DragState?
    private var renameField: TabRenameField?
    private var renameIndex: Int?
    private var tabAccessibilityElements: [NSAccessibilityElement] = []

    /// Selected and hovered tab fills. Plain layer-backed views, so the
    /// radius uses the continuous curve and the colour stays a token.
    private let selectionFill = NSView()
    private let hoverFill = NSView()
    private let canvas = TabStripCanvas()
    private var markIcons: [String: NSImage] = [:]
    private static let markIconLimit = 64

    private var presentations: [TabID: TabPresentation] = [:]
    /// Removed tabs still fading out, drawn beneath the live ones.
    private var departing: [TabID] = []
    private var selectionX = TabSpring(0)
    private var selectionWidth = TabSpring(0)
    private var selectionPresence = TabSpring(0)
    private var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval?
    private var windowObservers: [NSObjectProtocol] = []

    private struct DragState {
        let id: TabID
        let index: Int
        let startX: CGFloat
        let grabOffset: CGFloat
        var currentX: CGFloat
        var active: Bool
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        clipsToBounds = true
        for fill in [hoverFill, selectionFill] {
            fill.wantsLayer = true
            fill.layer?.cornerRadius = DesignTokens.Radius.control
            fill.layer?.cornerCurve = .continuous
            fill.alphaValue = 0
            addSubview(fill)
        }
        applyFillColours()

        canvas.frame = bounds
        canvas.autoresizingMask = [.width, .height]
        canvas.drawContents = { [weak self] dirty in
            MainActor.assumeIsolated { self?.drawStrip(dirty) }
        }
        addSubview(canvas)

        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
        setAccessibilityHelp(
            "Use the arrow keys or Control-Tab to move between tabs. "
                + "Command-T opens a tab and Command-W closes one."
        )
        refreshLayout()
    }

    public override var isFlipped: Bool { true }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: TabStripMetrics.height)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFillColours()
        redraw()
    }

    /// Resolve the dynamic token for this view's appearance; a layer holds a
    /// static `CGColor`.
    private func applyFillColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let raised = DesignTokens.Surface.raised.cgColor
            selectionFill.layer?.backgroundColor = raised
            hoverFill.layer?.backgroundColor = raised
        }
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The strip moves the window itself from empty space, so a drag that
    /// starts on a tab reorders instead of moving the window.
    public override var mouseDownCanMoveWindow: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        if let renameField, let hit = renameField.hitTest(convert(point, from: superview)) {
            return hit
        }
        return super.hitTest(point) == nil ? nil : self
    }

    /// Replace the strip contents. Selection is clamped and optionally
    /// scrolled into view; nothing here calls back into the host.
    public func reload(
        items: [TabStripItem],
        selectedIndex: Int,
        revealSelection: Bool = true
    ) {
        self.items = items
        self.selectedIndex = items.isEmpty
            ? 0
            : min(max(0, selectedIndex), items.count - 1)
        if let renameIndex, !items.indices.contains(renameIndex) {
            finishRename()
        }
        if revealSelection {
            scrollToSelection()
        }
        refreshLayout()
    }

    // MARK: Layout

    public override func layout() {
        super.layout()
        refreshLayout()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers = []
        stopAnimating()
        guard let window else { return }
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
        ]
        for name in names {
            windowObservers.append(
                NotificationCenter.default.addObserver(
                    forName: name,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        // The selected mark is accented only in the key window.
                        self?.canvas.needsDisplay = true
                    }
                }
            )
        }
        needsLayout = true
    }

    private func refreshLayout() {
        let refreshed = TabStripLayout(
            items: items,
            width: bounds.width,
            offset: scrollOffset
        )
        scrollOffset = refreshed.offset
        stripLayout = refreshed
        rebuildAccessibility()
        syncPresentations()
        redraw()
    }

    private func scrollToSelection() {
        guard !items.isEmpty else {
            scrollOffset = 0
            return
        }
        scrollOffset = TabStripLayout.visibilityOffset(
            for: selectedIndex,
            items: items,
            width: bounds.width,
            currentOffset: scrollOffset
        )
    }

    private var tabViewport: NSRect { bounds }

    /// The laid-out frame of a tab. The host uses it for hit testing and
    /// tests use it to prove an overflowing strip still exposes every tab.
    public func frameForTab(at index: Int) -> NSRect? {
        stripLayout.frame(at: index)
    }

    /// The close control's frame, so hit testing and tests share geometry.
    public func closeFrameForTab(at index: Int) -> NSRect? {
        stripLayout.closeFrame(at: index)
    }

    /// Close the tab under a point. Middle clicks and any UI test that cannot
    /// synthesize a button number use this one path.
    public func closeTabUnderPointer(at point: CGPoint) {
        guard let index = stripLayout.index(at: point) else { return }
        onClose?(index)
    }

    /// The local machine's user-visible name, read once per launch.
    public static let localMachineName: String = {
        Host.current().localizedName ?? "This Mac"
    }()

    // MARK: Motion

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var canAnimate: Bool {
        window != nil && !reduceMotion
    }

    /// Point every presentation at its laid-out frame. New tabs grow in from
    /// their slot, removed ones shrink away in place, and the rest slide.
    private func syncPresentations() {
        let animate = canAnimate
        let firstFill = presentations.isEmpty
        var live = Set<TabID>()

        for slot in stripLayout.slots {
            let item = items[slot.index]
            live.insert(item.id)
            let isDragged = dragState?.active == true && dragState?.id == item.id
            if var presentation = presentations[item.id] {
                presentation.item = item
                if !isDragged {
                    presentation.x.target = slot.frame.minX
                }
                presentation.width.target = slot.frame.width
                presentation.presence.target = 1
                presentation.isRemoving = false
                presentations[item.id] = presentation
            } else {
                var presentation = TabPresentation(
                    item: item,
                    x: TabSpring(slot.frame.minX),
                    width: TabSpring(slot.frame.width),
                    presence: TabSpring(animate && !firstFill ? 0 : 1),
                    hover: TabSpring(0)
                )
                presentation.presence.target = 1
                presentations[item.id] = presentation
            }
        }
        departing.removeAll { live.contains($0) }
        for (id, var presentation) in presentations where !live.contains(id) {
            guard !presentation.isRemoving else { continue }
            presentation.isRemoving = true
            presentation.presence.target = 0
            presentation.hover.target = 0
            presentations[id] = presentation
            departing.append(id)
        }

        if dragState?.active == true {
            applyDragPreview()
        }
        updateHoverTargets()
        updateSelectionTarget(firstFill: firstFill)

        if animate {
            startAnimating()
        } else {
            settleImmediately()
        }
    }

    private func updateSelectionTarget(firstFill: Bool) {
        guard items.indices.contains(selectedIndex),
              let presentation = presentations[items[selectedIndex].id]
        else {
            selectionPresence.target = 0
            return
        }
        selectionX.target = presentation.x.target
        selectionWidth.target = presentation.width.target
        if selectionPresence.value < 0.01 || firstFill {
            // Appear where the tab is rather than sliding in from nowhere.
            selectionX.snap()
            selectionWidth.snap()
            selectionX.value = presentation.x.value
            selectionWidth.value = presentation.width.value
        }
        selectionPresence.target = 1
        if let drag = dragState, drag.active, drag.id == items[selectedIndex].id {
            selectionX.value = presentation.x.value
            selectionX.target = presentation.x.value
            selectionX.velocity = 0
        }
    }

    private func updateHoverTargets() {
        let hovered: TabID? = switch hover {
        case .tab(let index), .close(let index):
            items.indices.contains(index) && dragState?.active != true
                ? items[index].id : nil
        default:
            nil
        }
        for (id, var presentation) in presentations {
            let target: CGFloat = id == hovered ? 1 : 0
            guard presentation.hover.target != target else { continue }
            presentation.hover.target = target
            presentations[id] = presentation
        }
    }

    private func settleImmediately() {
        for (id, var presentation) in presentations {
            presentation.snap()
            presentations[id] = presentation
        }
        selectionX.snap()
        selectionWidth.snap()
        selectionPresence.snap()
        dropDeparted()
        stopAnimating()
        redraw()
    }

    private func dropDeparted() {
        departing.removeAll { id in
            guard let presentation = presentations[id] else { return true }
            guard presentation.presence.target == 0,
                  presentation.presence.value <= 0.01
            else { return false }
            presentations.removeValue(forKey: id)
            return true
        }
    }

    private func startAnimating() {
        guard displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastFrameTime = nil
    }

    private func stopAnimating() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTime = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        guard !reduceMotion else {
            settleImmediately()
            return
        }
        let now = link.timestamp
        let dt = CGFloat(min(max(now - (lastFrameTime ?? now - 1.0 / 60.0), 0), 1.0 / 30.0))
        lastFrameTime = now

        var settled = true
        for (id, var presentation) in presentations {
            presentation.step(dt)
            presentations[id] = presentation
            if !presentation.isSettled { settled = false }
        }
        selectionX.step(dt)
        selectionWidth.step(dt)
        selectionPresence.step(dt)
        selectionPresence.value = min(max(selectionPresence.value, 0), 1)
        if !(selectionX.isSettled && selectionWidth.isSettled && selectionPresence.isSettled) {
            settled = false
        }
        dropDeparted()
        redraw()
        if settled && dragState?.active != true {
            stopAnimating()
        }
    }

    /// While a tab is dragged it follows the pointer and the others reflow
    /// into the order the drop would produce.
    private func applyDragPreview() {
        guard let drag = dragState, drag.active,
              items.indices.contains(drag.index),
              let draggedFrame = stripLayout.frame(at: drag.index)
        else { return }
        let viewport = tabViewport
        let x = min(
            max(drag.currentX - drag.grabOffset, viewport.minX),
            max(viewport.minX, viewport.maxX - draggedFrame.width)
        )
        let destination = dragDestination(for: drag)
        var order = items
        let moving = order.remove(at: drag.index)
        order.insert(moving, at: min(destination, order.count))
        let preview = TabStripLayout(
            items: order,
            width: bounds.width,
            offset: scrollOffset
        )
        for slot in preview.slots {
            let id = order[slot.index].id
            guard var presentation = presentations[id] else { continue }
            if id == drag.id {
                presentation.x.value = x
                presentation.x.target = x
                presentation.x.velocity = 0
            } else {
                presentation.x.target = slot.frame.minX
            }
            presentations[id] = presentation
        }
    }

    private func dragDestination(for drag: DragState) -> Int {
        // Unclamped, so dragging past either end of an overflowing strip
        // still reaches the first or last position.
        guard let frame = stripLayout.frame(at: drag.index) else { return drag.index }
        let center = drag.currentX - drag.grabOffset + frame.width / 2
        return stripLayout.insertionIndex(atX: center, movingFrom: drag.index)
    }

    // MARK: Drawing

    private var tabY: CGFloat {
        ((bounds.height - TabStripMetrics.height) / 2).rounded()
    }

    private func tabFrame(_ presentation: TabPresentation) -> NSRect {
        NSRect(
            x: presentation.x.value,
            y: tabY,
            width: max(0, presentation.width.value),
            height: TabStripMetrics.height
        )
    }

    private var selectedID: TabID? {
        items.indices.contains(selectedIndex) ? items[selectedIndex].id : nil
    }

    private var hoveredIndex: Int? {
        switch hover {
        case .tab(let index), .close(let index): index
        case nil: nil
        }
    }

    /// Fills are views, so they move with the presentation and the canvas
    /// redraws the marks and titles above them.
    private func redraw() {
        positionFills()
        canvas.needsDisplay = true
    }

    private func positionFills() {
        if selectionPresence.value > 0.01, selectedID != nil {
            selectionFill.frame = NSRect(
                x: selectionX.value,
                y: tabY,
                width: max(0, selectionWidth.value),
                height: TabStripMetrics.height
            )
            selectionFill.alphaValue = min(max(selectionPresence.value, 0), 1)
        } else {
            selectionFill.alphaValue = 0
        }

        let hovered = presentations.values
            .filter { $0.item.id != selectedID && $0.hover.value > 0.01 }
            .max { $0.hover.value < $1.hover.value }
        if let hovered {
            hoverFill.frame = tabFrame(hovered)
            hoverFill.alphaValue = DesignTokens.Tab.hoverAlpha
                * min(max(hovered.hover.value, 0), 1)
                * min(max(hovered.presence.value, 0), 1)
        } else {
            hoverFill.alphaValue = 0
        }
    }

    private func drawStrip(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        for id in departing {
            if let presentation = presentations[id] {
                drawTab(presentation, selected: false, in: context)
            }
        }
        drawSeparators()

        let draggedID = dragState?.active == true ? dragState?.id : nil
        for (index, item) in items.enumerated() where item.id != draggedID {
            guard let presentation = presentations[item.id] else { continue }
            drawTab(presentation, selected: index == selectedIndex, in: context)
        }
        if let draggedID, let presentation = presentations[draggedID] {
            drawTab(presentation, selected: draggedID == selectedID, in: context)
        }
    }

    /// One device pixel of `separatorColor` between two resting tabs. None
    /// beside the selected or hovered tab, whose fill already divides them.
    private func drawSeparators() {
        guard dragState?.active != true else { return }
        let width = 1 / (window?.backingScaleFactor ?? 2)
        let hovered = hoveredIndex
        let inset = DesignTokens.Space.s
        NSColor.separatorColor.setFill()
        for index in items.indices.dropFirst() {
            let touching = [index - 1, index]
            guard !touching.contains(selectedIndex),
                  hovered.map({ !touching.contains($0) }) ?? true,
                  let presentation = presentations[items[index].id]
            else { continue }
            NSRect(
                x: presentation.x.value - width / 2,
                y: tabY + inset,
                width: width,
                height: TabStripMetrics.height - 2 * inset
            ).fill(using: .sourceOver)
        }
    }

    private func drawTab(
        _ presentation: TabPresentation,
        selected: Bool,
        in context: CGContext
    ) {
        let presence = min(max(presentation.presence.value, 0), 1)
        guard presence > 0.01 else { return }
        let frame = tabFrame(presentation)

        context.saveGState()
        context.setAlpha(presence)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer {
            context.endTransparencyLayer()
            context.restoreGState()
        }

        let item = presentation.item
        let hover = dragState?.active == true ? 0 : presentation.hover.value
        let mark = NSRect(
            x: frame.minX + TabStripMetrics.horizontalPadding,
            y: frame.midY - TabStripMetrics.markSize / 2,
            width: TabStripMetrics.markSize,
            height: TabStripMetrics.markSize
        )
        drawMark(in: mark, item: item, selected: selected)

        let close = NSRect(
            x: frame.maxX - TabStripMetrics.closeSize - TabStripMetrics.closeInset,
            y: frame.midY - TabStripMetrics.closeSize / 2,
            width: TabStripMetrics.closeSize,
            height: TabStripMetrics.closeSize
        )
        let font = DesignTokens.Font.body
        let lineHeight = ceil(font.ascender - font.descender)
        let titleX = mark.maxX + TabStripMetrics.markSpacing
        let titleEnd = hover > 0.01
            ? close.minX - DesignTokens.Space.xxs
            : frame.maxX - TabStripMetrics.horizontalPadding
        let titleRect = NSRect(
            x: titleX,
            y: frame.midY - lineHeight / 2,
            width: max(0, titleEnd - titleX),
            height: lineHeight
        )
        let index = items.firstIndex { $0.id == item.id }
        if renameIndex == nil || index != renameIndex {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            (item.title as NSString).draw(
                with: titleRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [
                    .font: font,
                    .foregroundColor: selected
                        ? DesignTokens.Text.primary
                        : DesignTokens.Text.secondary,
                    .paragraphStyle: paragraph,
                ]
            )
        }

        if hover > 0.01 {
            let pressed = index.map { hoverOnClose($0) } ?? false
            drawClose(in: close, alpha: min(hover, 1), highlighted: pressed)
        }
    }

    private func hoverOnClose(_ index: Int) -> Bool {
        if case .close(let hovered) = hover { return hovered == index }
        return false
    }

    private static func symbol(
        _ name: String,
        size: CGFloat,
        scale: NSImage.SymbolScale = .medium,
        color: NSColor
    ) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular, scale: scale)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    private func drawSymbol(_ image: NSImage?, centeredIn rect: NSRect) {
        guard let image else { return }
        let size = image.size
        image.draw(
            in: NSRect(
                x: (rect.midX - size.width / 2).rounded(),
                y: (rect.midY - size.height / 2).rounded(),
                width: size.width,
                height: size.height
            ),
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
    }

    /// A monochrome silhouette of the app's icon when the program runs from a
    /// bundle; otherwise a quiet circle with the terminal glyph, accented only for the key
    /// window's selected tab.
    private func drawMark(in rect: NSRect, item: TabStripItem, selected: Bool) {
        if case .application(let path) = item.mark, let icon = markIcon(forBundle: path) {
            icon.draw(
                in: rect,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        } else {
            NSColor.labelColor.withAlphaComponent(DesignTokens.Tab.markFillAlpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
            let accented = selected && window?.isKeyWindow == true
            drawSymbol(
                Self.symbol(
                    "terminal",
                    size: DesignTokens.Tab.markGlyph,
                    color: accented ? .controlAccentColor : DesignTokens.Text.secondary
                ),
                centeredIn: rect
            )
        }

        guard item.hasBell || item.hasUnseenOutput else { return }
        let side = DesignTokens.Tab.activityDot
        let dot = NSRect(x: rect.maxX - side, y: rect.minY, width: side, height: side)
        (item.hasBell ? NSColor.systemOrange : NSColor.controlAccentColor).setFill()
        NSBezierPath(ovalIn: dot).fill()
    }

    /// Bundle icons are read once per path and the cache is bounded.
    private func markIcon(forBundle path: String) -> NSImage? {
        if let cached = markIcons[path] { return cached }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        if markIcons.count >= Self.markIconLimit { markIcons.removeAll() }
        let source = NSWorkspace.shared.icon(forFile: path)
        let side = TabStripMetrics.markSize
        // Marks are monochrome: the bundle icon becomes a silhouette tinted
        // like the glyph mark, so a colourful icon never outweighs the label.
        let icon = NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            source.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
            DesignTokens.Text.secondary.setFill()
            bounds.fill(using: .sourceAtop)
            return true
        }
        markIcons[path] = icon
        return icon
    }

    private func drawClose(in rect: NSRect, alpha: CGFloat, highlighted: Bool) {
        if highlighted {
            NSColor.labelColor.withAlphaComponent(DesignTokens.Tab.markFillAlpha * alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
        drawSymbol(
            Self.symbol(
                "xmark",
                size: DesignTokens.Tab.closeGlyph,
                scale: .small,
                color: DesignTokens.Text.secondary.withAlphaComponent(alpha)
            ),
            centeredIn: rect
        )
    }

    // MARK: Mouse

    public override func mouseDown(with event: NSEvent) {
        if renameField != nil {
            window?.makeFirstResponder(nil)
        }
        let point = convert(event.locationInWindow, from: nil)

        guard tabViewport.contains(point), let index = stripLayout.index(at: point) else {
            handleTitleBarMouseDown(event)
            return
        }

        if event.clickCount == 2 {
            beginRename(index: index)
            return
        }

        if stripLayout.closeIndex(at: point) == index {
            onClose?(index)
            return
        }

        activate(index: index)
        let frame = stripLayout.frame(at: index) ?? .zero
        dragState = DragState(
            id: items[index].id,
            index: index,
            startX: point.x,
            grabOffset: point.x - frame.minX,
            currentX: point.x,
            active: false
        )
    }

    /// Empty title-bar space behaves like any other title bar: drag moves the
    /// window and a double click does what the user chose in Desktop & Dock.
    private func handleTitleBarMouseDown(_ event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
            switch action {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
            return
        }
        window.performDrag(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard var dragState else { return }
        let point = convert(event.locationInWindow, from: nil)
        if abs(point.x - dragState.startX) > 4, !dragState.active {
            dragState.active = true
            hover = nil
        }
        dragState.currentX = point.x
        self.dragState = dragState
        if dragState.active {
            applyDragPreview()
            updateHoverTargets()
            updateSelectionTarget(firstFill: false)
            if canAnimate {
                startAnimating()
            } else {
                settleImmediately()
            }
        }
    }

    public override func mouseUp(with event: NSEvent) {
        guard let dragState else { return }
        self.dragState = nil
        if dragState.active {
            let destination = dragDestination(for: dragState)
            if destination != dragState.index {
                onMove?(dragState.index, destination)
            }
            // Settle into whatever order the host now reports, from where the
            // tab was dropped.
            syncPresentations()
        }
    }

    /// A middle click closes the tab under the pointer, matching the rest of
    /// the app's tab behaviour. Other buttons keep their normal path.
    public override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else {
            super.otherMouseDown(with: event)
            return
        }
        closeTabUnderPointer(at: convert(event.locationInWindow, from: nil))
    }

    /// Scroll an overflowing strip. A horizontal trackpad gesture wins when
    /// both axes move; otherwise the vertical wheel scrolls the tab row.
    public override func scrollWheel(with event: NSEvent) {
        guard !items.isEmpty else {
            super.scrollWheel(with: event)
            return
        }
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let delta = horizontal ? event.scrollingDeltaX : event.scrollingDeltaY
        guard delta != 0 else {
            super.scrollWheel(with: event)
            return
        }
        let unshifted = TabStripLayout(
            items: items,
            width: bounds.width,
            offset: 0
        )
        let visible = bounds.width
        let maximum = max(0, unshifted.contentWidth - visible)
        let next = min(max(0, scrollOffset - delta), maximum)
        guard next != scrollOffset else {
            super.scrollWheel(with: event)
            return
        }
        scrollOffset = next
        // Scrolling tracks the fingers directly; springs would lag them.
        refreshLayout()
        for (id, var presentation) in presentations where !presentation.isRemoving {
            presentation.x.snap()
            presentations[id] = presentation
        }
        selectionX.snap()
        redraw()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let next: Hover?
        if tabViewport.contains(point), let index = stripLayout.index(at: point) {
            next = stripLayout.closeIndex(at: point) == index ? .close(index) : .tab(index)
        } else {
            next = nil
        }
        switch next {
        case .tab(let index), .close(let index):
            toolTip = items[index].title
        case nil:
            toolTip = nil
        }
        guard next != hover else { return }
        hover = next
        updateHoverTargets()
        if canAnimate {
            startAnimating()
        } else {
            settleImmediately()
        }
        redraw()
    }

    public override func mouseExited(with event: NSEvent) {
        toolTip = nil
        guard hover != nil else { return }
        hover = nil
        updateHoverTargets()
        if canAnimate {
            startAnimating()
        } else {
            settleImmediately()
        }
        redraw()
    }

    // MARK: Keyboard

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == TabStripKeyMapper.KeyCode.escape, renameField != nil {
            cancelRename()
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let input = TabStripKeyInput(
            characters: event.charactersIgnoringModifiers ?? "",
            keyCode: event.keyCode,
            command: flags.contains(.command),
            shift: flags.contains(.shift),
            control: flags.contains(.control),
            option: flags.contains(.option)
        )
        guard let command = TabStripKeyMapper.command(
            for: input,
            tabCount: items.count
        ) else {
            super.keyDown(with: event)
            return
        }
        if !perform(command) {
            super.keyDown(with: event)
        }
    }

    /// Apply a keyboard action. Exposed so tests can exercise the same path as
    /// a real key press without building `NSEvent` values.
    @discardableResult
    public func perform(_ command: TabStripCommand) -> Bool {
        switch command {
        case .select(let index):
            guard items.indices.contains(index) else { return false }
            activate(index: index)
            return true
        case .selectNext:
            guard !items.isEmpty else { return false }
            activate(index: (selectedIndex + 1) % items.count)
            return true
        case .selectPrevious:
            guard !items.isEmpty else { return false }
            activate(index: (selectedIndex - 1 + items.count) % items.count)
            return true
        case .selectFirst:
            guard !items.isEmpty else { return false }
            activate(index: 0)
            return true
        case .selectLast:
            guard !items.isEmpty else { return false }
            activate(index: items.count - 1)
            return true
        case .newTab:
            onNewTab?()
            return true
        case .close:
            guard items.indices.contains(selectedIndex) else { return false }
            onClose?(selectedIndex)
            return true
        case .rename:
            guard items.indices.contains(selectedIndex) else { return false }
            beginRename(index: selectedIndex)
            return true
        case .moveLeft:
            guard selectedIndex > 0 else { return false }
            onMove?(selectedIndex, selectedIndex - 1)
            return true
        case .moveRight:
            guard selectedIndex < items.count - 1 else { return false }
            onMove?(selectedIndex, selectedIndex + 1)
            return true
        case .moveToNewWindow:
            guard items.indices.contains(selectedIndex) else { return false }
            onMoveToNewWindow?(selectedIndex)
            return true
        }
    }

    private func activate(index: Int) {
        guard items.indices.contains(index) else { return }
        let changed = index != selectedIndex
        selectedIndex = index
        scrollToSelection()
        refreshLayout()
        if changed {
            onSelect?(index)
        }
    }

    // MARK: Rename

    private func beginRename(index: Int) {
        guard items.indices.contains(index) else { return }
        finishRename()
        guard let frame = stripLayout.frame(at: index) else { return }
        let field = TabRenameField(frame: .zero)
        field.stringValue = items[index].title
        field.font = DesignTokens.Font.body
        field.isBordered = false
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor
        field.focusRingType = .default
        field.lineBreakMode = .byTruncatingTail
        field.target = self
        field.action = #selector(commitRename(_:))
        field.delegate = self
        field.setAccessibilityLabel("Rename tab")
        // The field's bezel starts a little before the title so the text
        // does not jump when editing begins.
        let x = frame.minX + TabStripMetrics.horizontalPadding
            + TabStripMetrics.markSize + TabStripMetrics.markSpacing - DesignTokens.Space.xs
        let height = min(field.intrinsicContentSize.height, frame.height)
        field.frame = NSRect(
            x: x,
            y: frame.midY - height / 2,
            width: max(0, frame.maxX - TabStripMetrics.horizontalPadding - x),
            height: height
        )
        field.onCancel = { [weak self] in self?.cancelRename() }
        addSubview(field)
        renameField = field
        renameIndex = index
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        redraw()
    }

    @objc private func commitRename(_ sender: NSTextField) {
        guard let index = renameIndex else { return }
        let value = sender.stringValue
        finishRename()
        onRename?(index, value.isEmpty ? nil : value)
    }

    private func cancelRename() {
        finishRename()
        redraw()
    }

    private func finishRename() {
        let field = renameField
        renameField = nil
        renameIndex = nil
        field?.delegate = nil
        field?.removeFromSuperview()
        if window?.firstResponder === field {
            window?.makeFirstResponder(self)
        }
        redraw()
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? TabRenameField,
              field === renameField
        else { return }
        commitRename(field)
    }

    // MARK: Accessibility

    private func rebuildAccessibility() {
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
        if items.indices.contains(selectedIndex) {
            setAccessibilityValue(items[selectedIndex].title)
        } else {
            setAccessibilityValue("No tabs")
        }

        // Output marks arrive often. Recreate elements only when the tab
        // count changes; otherwise update the existing objects in place.
        if tabAccessibilityElements.count != items.count {
            var elements: [NSAccessibilityElement] = []
            elements.reserveCapacity(items.count)
            for _ in items {
                let element = TabAccessibilityElement()
                element.setAccessibilityRole(.radioButton)
                element.setAccessibilityParent(self)
                elements.append(element)
            }
            tabAccessibilityElements = elements
            setAccessibilityChildren(elements)
        }


        for (index, item) in items.enumerated() {
            let element = tabAccessibilityElements[index]
            element.setAccessibilityLabel(item.title)
            element.setAccessibilityValue(index == selectedIndex ? 1 : 0)
            element.setAccessibilityHelp(
                item.hasBell ? "Bell" : item.hasUnseenOutput ? "New output" : ""
            )
            element.setAccessibilityFrame(screenFrame(for: index))
            (element as? TabAccessibilityElement)?.onPress = { [weak self] in
                self?.activate(index: index)
            }
        }
    }

    private func screenFrame(for index: Int) -> NSRect {
        guard let frame = stripLayout.frame(at: index) else { return .zero }
        guard let window else { return frame }
        return window.convertToScreen(convert(frame, to: nil))
    }
}
