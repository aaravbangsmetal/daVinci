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
/// It sits in a transparent, full-size title bar: the traffic lights keep the
/// leading edge, tabs follow as capsules with a circular badge, and the
/// machine identity and the new-tab control sit at the trailing edge.
///
/// The view owns no model. Call `reload(items:selectedIndex:)` after a model
/// change and answer the callbacks. Geometry comes from `TabStripLayout`, so
/// hit testing is exact; what is drawn follows that geometry on springs, so
/// inserts, removals, selection and reordering animate and stay
/// interruptible. Reduce Motion makes every change immediate.
@MainActor
public final class TabStripView: NSView, NSTextFieldDelegate {
    public private(set) var items: [TabStripItem] = []
    public private(set) var selectedIndex: Int = 0

    /// A tab was selected by a click or key. The host selects it in its model
    /// and calls `reload`.
    public var onSelect: ((Int) -> Void)?
    /// The close control or Command-W was used.
    public var onClose: ((Int) -> Void)?
    /// The plus control was used.
    public var onNewTab: (() -> Void)?
    /// Inline rename finished. `nil` clears the explicit name.
    public var onRename: ((Int, String?) -> Void)?
    /// A drag reorder finished. Both indices are final positions.
    public var onMove: ((Int, Int) -> Void)?
    /// The user asked to move the tab to another window.
    public var onMoveToNewWindow: ((Int) -> Void)?

    /// Space for the new-tab control at the trailing edge.
    public var reservedTrailing: CGFloat = TabStripMetrics.newTabControlWidth {
        didSet { refreshLayout() }
    }

    /// The machine or session this window shows, drawn at the trailing edge.
    /// An empty string hides it.
    public var identityTitle: String = TabStripView.localMachineName {
        didSet {
            guard identityTitle != oldValue else { return }
            refreshLayout()
            canvas.needsDisplay = true
        }
    }

    /// `true` for a remote machine; only the identity's symbol changes.
    public var identityIsRemote = false {
        didSet { canvas.needsDisplay = true }
    }

    /// Supplies the machine menu shown when the identity is clicked. It is a
    /// static hook so the machine controller can serve every window's strip
    /// without the window session knowing about machines.
    public static var identityMenuProvider: (@MainActor (TabStripView) -> NSMenu?)?

    /// The identity's frame in view coordinates, for tests and menu anchoring.
    public var identityFrame: NSRect { identityWidth > 0 ? identityRect : .zero }

    private var identityMenuOpen = false {
        didSet { canvas.needsDisplay = true }
    }

    private var identitySymbolName: String {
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

    private func showIdentityMenu() {
        guard let menu = Self.identityMenuProvider?(self) else { return }
        let rect = identityRect
        identityMenuOpen = true
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: rect.minX, y: rect.maxY + 4),
            in: self
        )
        identityMenuOpen = false
    }

    private var stripLayout = TabStripLayout(items: [], width: 0)
    /// Exposed so the host and tests can tell how far an overflowing strip
    /// has scrolled. Only the view changes it.
    public private(set) var scrollOffset: CGFloat = 0
    /// Space kept clear for the traffic lights. Zero in full screen or when
    /// the strip is not at the top of its window.
    public private(set) var reservedLeading: CGFloat = 0

    private enum Hover: Equatable {
        case tab(Int)
        case close(Int)
        case newTab
        case identity
    }

    private var hover: Hover?
    private var trackingArea: NSTrackingArea?
    private var dragState: DragState?
    private var renameField: TabRenameField?
    private var renameIndex: Int?
    private var tabAccessibilityElements: [NSAccessibilityElement] = []
    private let identityAccessibilityElement = TabAccessibilityElement()

    private let backdrop = NSVisualEffectView()
    private let canvas = TabStripCanvas()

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
        backdrop.material = .titlebar
        backdrop.blendingMode = .withinWindow
        backdrop.state = .followsWindowActiveState
        backdrop.frame = bounds
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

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
        updateLeadingReserve()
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
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didResizeNotification,
        ]
        for name in names {
            windowObservers.append(
                NotificationCenter.default.addObserver(
                    forName: name,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.needsLayout = true
                    }
                }
            )
        }
        needsLayout = true
    }

    /// Keep the first tab clear of the traffic lights while the strip shares
    /// the title bar with them.
    private func updateLeadingReserve() {
        var reserve: CGFloat = 0
        if let window,
           !window.styleMask.contains(.fullScreen),
           let zoom = window.standardWindowButton(.zoomButton),
           !zoom.isHidden
        {
            let frame = convert(zoom.convert(zoom.bounds, to: nil), from: nil)
            if frame.maxY > bounds.minY, frame.minY < bounds.maxY {
                reserve = max(0, frame.maxX + 8)
            }
        }
        if reserve != reservedLeading {
            reservedLeading = reserve
            scrollToSelection()
        }
    }

    private var trailingReserve: CGFloat {
        reservedTrailing + identityWidth
    }

    private func refreshLayout() {
        let refreshed = TabStripLayout(
            items: items,
            width: bounds.width,
            offset: scrollOffset,
            reservedTrailing: trailingReserve,
            reservedLeading: reservedLeading
        )
        scrollOffset = refreshed.offset
        stripLayout = refreshed
        rebuildAccessibility()
        syncPresentations()
        canvas.needsDisplay = true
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
            currentOffset: scrollOffset,
            reservedTrailing: trailingReserve,
            reservedLeading: reservedLeading
        )
    }

    private var plusRect: NSRect {
        let side: CGFloat = 30
        return NSRect(
            x: max(0, bounds.width - reservedTrailing)
                + (reservedTrailing - side) / 2 - 2,
            y: (TabStripMetrics.height - side) / 2,
            width: side,
            height: side
        )
    }

    private static let identityFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let identityHeight: CGFloat = 30
    private static let identityMaxWidth: CGFloat = 240

    /// Below this width the identity gives its room back to the tabs.
    private static let identityMinimumStripWidth: CGFloat = 640

    private var identityWidth: CGFloat {
        guard !identityTitle.isEmpty,
              bounds.width >= Self.identityMinimumStripWidth
        else { return 0 }
        let text = (identityTitle as NSString).size(
            withAttributes: [.font: Self.identityFont]
        ).width
        // icon + gaps + trailing gap before the plus control
        return min(Self.identityMaxWidth, ceil(text) + 50) + 6
    }

    private var identityRect: NSRect {
        let width = max(0, identityWidth - 6)
        return NSRect(
            x: bounds.width - reservedTrailing - identityWidth,
            y: (TabStripMetrics.height - Self.identityHeight) / 2,
            width: width,
            height: Self.identityHeight
        )
    }

    private var tabViewport: NSRect {
        NSRect(
            x: reservedLeading,
            y: 0,
            width: max(0, bounds.width - trailingReserve - reservedLeading),
            height: bounds.height
        )
    }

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

    /// The frame of the trailing plus control, in view coordinates.
    public var newTabControlFrame: NSRect { plusRect }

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
        canvas.needsDisplay = true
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
        canvas.needsDisplay = true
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
            offset: scrollOffset,
            reservedTrailing: trailingReserve,
            reservedLeading: reservedLeading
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

    private static let glassFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(white: 1, alpha: 0.13)
            : NSColor(white: 1, alpha: 0.82)
    }
    private static let glassEdge = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(white: 1, alpha: 0.16)
            : NSColor(white: 0, alpha: 0.07)
    }
    private static let glassShadow = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(white: 0, alpha: 0.45)
            : NSColor(white: 0, alpha: 0.12)
    }

    private var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private func drawStrip(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: tabViewport).addClip()

        for id in departing {
            if let presentation = presentations[id] {
                drawTab(presentation, selected: false, in: context)
            }
        }

        if selectionPresence.value > 0.01, !items.isEmpty {
            let rect = NSRect(
                x: selectionX.value,
                y: TabStripMetrics.verticalInset,
                width: max(0, selectionWidth.value),
                height: TabStripMetrics.height - 2 * TabStripMetrics.verticalInset
            )
            drawGlass(in: rect, alpha: selectionPresence.value, lifted: false)
        }

        let draggedID = dragState?.active == true ? dragState?.id : nil
        for (index, item) in items.enumerated() where item.id != draggedID {
            guard let presentation = presentations[item.id] else { continue }
            drawTab(presentation, selected: index == selectedIndex, in: context)
        }
        if let draggedID, let presentation = presentations[draggedID] {
            let selected = items.indices.contains(selectedIndex)
                && items[selectedIndex].id == draggedID
            drawTab(presentation, selected: selected, lifted: true, in: context)
        }
        NSGraphicsContext.restoreGraphicsState()

        drawIdentity()
        drawNewTabControl()
    }

    private func drawGlass(in rect: NSRect, alpha: CGFloat, lifted: Bool) {
        guard rect.width > 1 else { return }
        let radius = rect.height / 2
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = Self.glassShadow.withAlphaComponent(
            Self.glassShadow.alphaComponent * alpha * (lifted ? 1.6 : 1)
        )
        shadow.shadowBlurRadius = lifted ? 8 : 3
        shadow.shadowOffset = NSSize(width: 0, height: lifted ? -3 : -1)
        shadow.set()
        Self.glassFill.withAlphaComponent(Self.glassFill.alphaComponent * alpha).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        let edge = increaseContrast ? NSColor.separatorColor : Self.glassEdge
        edge.withAlphaComponent(edge.alphaComponent * alpha * (increaseContrast ? 2.5 : 1)).setStroke()
        let stroke = NSBezierPath(
            roundedRect: rect.insetBy(dx: 0.25, dy: 0.25),
            xRadius: radius - 0.25,
            yRadius: radius - 0.25
        )
        stroke.lineWidth = increaseContrast ? 1 : 0.5
        stroke.stroke()
    }

    private func drawTab(
        _ presentation: TabPresentation,
        selected: Bool,
        lifted: Bool = false,
        in context: CGContext
    ) {
        let presence = min(max(presentation.presence.value, 0), 1)
        guard presence > 0.01 else { return }
        let frame = NSRect(
            x: presentation.x.value,
            y: TabStripMetrics.verticalInset,
            width: max(0, presentation.width.value),
            height: TabStripMetrics.height - 2 * TabStripMetrics.verticalInset
        )
        let scale = (0.82 + 0.18 * presentation.presence.value) * (lifted ? 1.03 : 1)

        context.saveGState()
        context.translateBy(x: frame.midX, y: frame.midY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -frame.midX, y: -frame.midY)
        context.setAlpha(presence)
        context.beginTransparencyLayer(auxiliaryInfo: nil)

        let item = presentation.item
        let hover = presentation.hover.value
        let radius = frame.height / 2

        if lifted {
            drawGlass(in: frame, alpha: 1, lifted: true)
        } else if !selected {
            let rest: CGFloat = increaseContrast ? 0.08 : 0.04
            NSColor.labelColor.withAlphaComponent(rest + 0.05 * hover).setFill()
            NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
        }

        let badge = NSRect(
            x: frame.minX + TabStripMetrics.horizontalPadding,
            y: frame.midY - TabStripMetrics.badgeSize / 2,
            width: TabStripMetrics.badgeSize,
            height: TabStripMetrics.badgeSize
        )
        drawBadge(in: badge, item: item, selected: selected)

        let close = NSRect(
            x: frame.maxX - TabStripMetrics.closeSize - TabStripMetrics.closeInset,
            y: frame.midY - TabStripMetrics.closeSize / 2,
            width: TabStripMetrics.closeSize,
            height: TabStripMetrics.closeSize
        )
        let titleX = badge.maxX + TabStripMetrics.badgeSpacing
        let titleRect = NSRect(
            x: titleX,
            y: frame.midY - 9,
            width: max(0, (hover > 0.01 ? close.minX - 2 : frame.maxX - 12) - titleX),
            height: 18
        )
        if renameIndex == nil || items.firstIndex(where: { $0.id == item.id }) != renameIndex {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: selected ? .semibold : .medium),
                .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
            (item.title as NSString).draw(
                with: titleRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes
            )
        }

        if hover > 0.01, !lifted {
            let index = items.firstIndex { $0.id == item.id }
            let pressedHover = index.map { hoverOnClose($0) } ?? false
            drawClose(in: close, alpha: hover, highlighted: pressedHover)
        }

        context.endTransparencyLayer()
        context.restoreGState()
    }

    private func hoverOnClose(_ index: Int) -> Bool {
        if case .close(let hovered) = hover { return hovered == index }
        return false
    }

    private static func symbol(
        _ name: String,
        size: CGFloat,
        weight: NSFont.Weight,
        color: NSColor
    ) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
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

    private func drawBadge(in rect: NSRect, item: TabStripItem, selected: Bool) {
        let circle = NSBezierPath(ovalIn: rect)
        if selected {
            // A soft top-to-bottom accent gradient reads as a lit glass bead.
            let accent = NSColor.controlAccentColor
            let top = accent.blended(withFraction: 0.18, of: .white) ?? accent
            NSGradient(starting: top, ending: accent)?.draw(in: circle, angle: -90)
            NSColor.white.withAlphaComponent(0.22).setStroke()
            let rim = NSBezierPath(ovalIn: rect.insetBy(dx: 0.25, dy: 0.25))
            rim.lineWidth = 0.5
            rim.stroke()
        } else {
            NSColor.labelColor.withAlphaComponent(0.1).setFill()
            circle.fill()
        }
        drawSymbol(
            Self.symbol(
                "apple.terminal.fill",
                size: 10.5,
                weight: .semibold,
                color: selected ? .white : .secondaryLabelColor
            ),
            centeredIn: rect
        )

        guard item.hasBell || item.hasUnseenOutput else { return }
        let dot = NSRect(x: rect.maxX - 6, y: rect.minY - 1, width: 8, height: 8)
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
        (item.hasBell ? NSColor.systemOrange : NSColor.controlAccentColor).setFill()
        NSBezierPath(ovalIn: dot).fill()
    }

    private func drawClose(in rect: NSRect, alpha: CGFloat, highlighted: Bool) {
        if highlighted {
            NSColor.labelColor.withAlphaComponent(0.1 * alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
        let image = Self.symbol(
            "xmark",
            size: 9,
            weight: .bold,
            color: NSColor.secondaryLabelColor.withAlphaComponent(alpha)
        )
        drawSymbol(image, centeredIn: rect)
    }

    private func drawIdentity() {
        guard identityWidth > 0 else { return }
        let rect = identityRect
        guard rect.width > 0 else { return }
        let radius = rect.height / 2
        let pressed = identityMenuOpen
        let fill: CGFloat = pressed ? 0.12 : hover == .identity ? 0.085 : (increaseContrast ? 0.08 : 0.045)
        NSColor.labelColor.withAlphaComponent(fill).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()

        let icon = NSRect(x: rect.minX + 8, y: rect.minY, width: 20, height: rect.height)
        drawSymbol(
            Self.symbol(
                identitySymbolName,
                size: 13,
                weight: .regular,
                color: .secondaryLabelColor
            ),
            centeredIn: icon
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let textRect = NSRect(
            x: icon.maxX + 6,
            y: rect.midY - 8.5,
            width: max(0, rect.maxX - 12 - icon.maxX - 6),
            height: 17
        )
        (identityTitle as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [
                .font: Self.identityFont,
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
        )
    }

    private func drawNewTabControl() {
        let rect = plusRect
        if hover == .newTab {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
        drawSymbol(
            Self.symbol("plus", size: 15, weight: .regular, color: .secondaryLabelColor),
            centeredIn: rect
        )
    }

    // MARK: Mouse

    public override func mouseDown(with event: NSEvent) {
        if renameField != nil {
            window?.makeFirstResponder(nil)
        }
        let point = convert(event.locationInWindow, from: nil)

        if plusRect.insetBy(dx: -4, dy: -4).contains(point) {
            onNewTab?()
            return
        }

        if identityWidth > 0, identityRect.contains(point) {
            showIdentityMenu()
            return
        }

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
            offset: 0,
            reservedTrailing: trailingReserve,
            reservedLeading: reservedLeading
        )
        let visible = max(0, bounds.width - trailingReserve)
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
        canvas.needsDisplay = true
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
        if plusRect.insetBy(dx: -4, dy: -4).contains(point) {
            next = .newTab
        } else if identityWidth > 0, identityRect.contains(point) {
            next = .identity
        } else if tabViewport.contains(point), let index = stripLayout.index(at: point) {
            next = stripLayout.closeIndex(at: point) == index ? .close(index) : .tab(index)
        } else {
            next = nil
        }
        switch next {
        case .tab(let index), .close(let index):
            toolTip = items[index].title
        case .newTab:
            toolTip = "New Tab"
        case .identity:
            toolTip = identityTitle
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
        canvas.needsDisplay = true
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
        canvas.needsDisplay = true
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
        let titleX = frame.minX + TabStripMetrics.horizontalPadding
            + TabStripMetrics.badgeSize + TabStripMetrics.badgeSpacing - 4
        let field = TabRenameField(
            frame: NSRect(
                x: titleX,
                y: frame.midY - 11,
                width: max(40, frame.maxX - 8 - titleX),
                height: 22
            )
        )
        field.stringValue = items[index].title
        field.font = NSFont.systemFont(ofSize: 13, weight: .medium)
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
        field.onCancel = { [weak self] in self?.cancelRename() }
        addSubview(field)
        renameField = field
        renameIndex = index
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        canvas.needsDisplay = true
    }

    @objc private func commitRename(_ sender: NSTextField) {
        guard let index = renameIndex else { return }
        let value = sender.stringValue
        finishRename()
        onRename?(index, value.isEmpty ? nil : value)
    }

    private func cancelRename() {
        finishRename()
        canvas.needsDisplay = true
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
        canvas.needsDisplay = true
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
            setAccessibilityChildren(elements + [identityAccessibilityElement])
        }

        identityAccessibilityElement.setAccessibilityRole(.menuButton)
        identityAccessibilityElement.setAccessibilityParent(self)
        identityAccessibilityElement.setAccessibilityLabel("Machine: \(identityTitle)")
        if let window, identityWidth > 0 {
            identityAccessibilityElement.setAccessibilityFrame(
                window.convertToScreen(convert(identityRect, to: nil))
            )
        }
        identityAccessibilityElement.onPress = { [weak self] in self?.showIdentityMenu() }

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

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
