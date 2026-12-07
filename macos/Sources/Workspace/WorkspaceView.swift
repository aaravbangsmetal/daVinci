import AppKit

/// Draws the split tree, hosts one content view per pane, and turns divider
/// drags into throttled ratio and size updates. The daemon still owns the
/// tree, so `onAction` reports intent and the host replaces `splitLayout` from the
/// daemon's reply.
@MainActor
public final class SplitWorkspaceView: NSView {
    public private(set) var splitLayout: SplitLayout
    public var metricsProvider: (WorkspaceID) -> WorkspaceCellMetrics
    public var now: () -> TimeInterval

    public var onAction: ((WorkspaceAction) -> Void)?
    public var onLayoutChanged: ((SplitLayout) -> Void)?
    public var onPaneRemoved: ((WorkspaceID) -> Void)?

    /// Neither side of a divider may be dragged below this many points. The
    /// model's 0.05 ratio alone lets a wide window squeeze a pane to a sliver.
    public var minimumPaneSize: CGFloat = 24

    public var resizeSink: ((WorkspacePaneSize) -> Void)? {
        didSet { coalescer.send = resizeSink }
    }

    /// Tests turn this off and drive `drainResizes` themselves.
    public var isAutomaticResizeDraining = true

    /// Draws each pane as a card with a header, gutters, a focus ring and a
    /// dim on unfocused panes, and animates layout changes. Nil tiles content
    /// edge to edge with a single focus ring.
    public var cardStyle: WorkspacePaneCardStyle? {
        didSet {
            guard cardStyle != oldValue else { return }
            rebuildCards()
        }
    }

    /// The fill behind each card's title line and content. Hosts set it to
    /// the terminal background so the title line and text read as one surface.
    public var paneBackgroundColor: NSColor = .textBackgroundColor {
        didSet {
            for card in cards.values {
                card.paneBackgroundColor = paneBackgroundColor
            }
        }
    }

    /// Supplies each pane's header. Call `refreshHeaders` when it changes.
    public var headerProvider: ((WorkspaceID) -> WorkspacePaneHeader)? {
        didSet { refreshHeaders() }
    }

    /// A header control was used. The host routes it like the matching menu
    /// command, after focusing the pane.
    public var onHeaderCommand: ((WorkspaceID, WorkspacePaneHeaderCommand) -> Void)?

    /// The real window buttons live here while the window is windowed. The
    /// workspace moves the host onto whichever card sits at the top-left, so
    /// the buttons always share the first header row.
    public let trafficLightsHost = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 14))

    private let coalescer: PaneResizeCoalescer
    private let focusRing = WorkspaceFocusRingView()
    private var contentViews: [WorkspaceID: NSView] = [:]
    private var placeholders: [WorkspaceID: WorkspacePanePlaceholderView] = [:]
    private var dividerViews: [WorkspaceID: WorkspaceDividerView] = [:]
    private var pendingRatios: [WorkspaceID: Double] = [:]
    private var lastRatioDrain: TimeInterval = -.infinity
    private var resizeTimer: Timer?
    private var cards: [WorkspaceID: WorkspacePaneCardView] = [:]
    private var isDraggingDivider = false
    private var hasLaidOutCards = false
    private var trafficLightsPane: WorkspaceID?
    private var isFullScreen = false

    public init(
        frame: NSRect = .zero,
        splitLayout: SplitLayout,
        metricsProvider: @escaping (WorkspaceID) -> WorkspaceCellMetrics = { _ in .standard },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.splitLayout = splitLayout
        self.metricsProvider = metricsProvider
        self.now = now
        self.coalescer = PaneResizeCoalescer()
        super.init(frame: frame)
        coalescer.send = { [weak self] size in
            self?.resizeSink?(size)
        }
        wantsLayer = true
        applyGutterColor()
        addSubview(focusRing)
        updateFrames()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyGutterColor()
    }

    /// The gutter behind the cards is the window's own surface, so the pane
    /// gaps read as one continuous background.
    private func applyGutterColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }

    /// Full screen has no window edge, so the cards sit flush with the
    /// screen and the system owns the window buttons again.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didEnterFullScreenNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: nil)
        guard let window else { return }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowFullScreenChanged(_:)), name: name, object: window
            )
        }
        setFullScreen(window.styleMask.contains(.fullScreen))
    }

    @objc private func windowFullScreenChanged(_ note: Notification) {
        setFullScreen(window?.styleMask.contains(.fullScreen) ?? false)
    }

    private func setFullScreen(_ fullScreen: Bool) {
        guard fullScreen != isFullScreen else { return }
        isFullScreen = fullScreen
        updateFrames()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    public override var isFlipped: Bool { true }

    public override func layout() {
        super.layout()
        updateFrames()
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        _ = drainResizes(force: true)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            stopResizeTimer()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didEnterFullScreenNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: nil)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: - Public state

    public var focusedPaneID: WorkspaceID {
        splitLayout.focus
    }

    /// True when the focused pane is marked: the ring view, or in card mode
    /// the focused card, which other panes are veiled against.
    public var isFocusRingVisible: Bool {
        if cardStyle != nil {
            return splitLayout.visiblePaneCount > 1 && cards[splitLayout.focus]?.isHidden == false
        }
        return !focusRing.isHidden
    }

    /// The rectangle a pane's program is sized to: its placement, less the
    /// gutter and header in card mode.
    public func contentRect(for placement: WorkspacePanePlacement) -> WorkspaceRect {
        guard let style = cardStyle else { return placement.rect }
        return cardBodyRect(placement.rect, style: style)
    }

    public var focusRingFrame: NSRect {
        focusRing.frame
    }

    public func panePlacements() -> [WorkspacePanePlacement] {
        WorkspaceGeometry.panes(of: splitLayout, in: viewport)
    }

    public func dividerPlacements() -> [WorkspaceDividerPlacement] {
        WorkspaceGeometry.dividers(of: splitLayout, in: viewport)
    }

    public func paneContentView(_ pane: WorkspaceID) -> NSView? {
        contentViews[pane]
    }

    /// Replace the mirror after a daemon reply. This never reports an action.
    public func setLayout(_ newLayout: SplitLayout) {
        let previous = splitLayout
        splitLayout = newLayout
        discardRemovedPanes(previous: previous)
        prunePendingRatios()
        updateFrames(animated: isStructuralChange(from: previous))
        onLayoutChanged?(splitLayout)
    }

    public func setContentView(_ view: NSView?, for pane: WorkspaceID) {
        if let view {
            if let old = contentViews[pane], old !== view {
                old.removeFromSuperview()
            }
            contentViews[pane] = view
            placeholders[pane]?.removeFromSuperview()
            placeholders[pane] = nil
            if cardStyle != nil, let paneModel = splitLayout.pane(pane) {
                card(for: paneModel).setBody(view)
            } else {
                // Content sits behind every divider, even when it is installed
                // after the split view was laid out.
                addSubview(view, positioned: .below, relativeTo: nil)
            }
        } else {
            contentViews[pane]?.removeFromSuperview()
            contentViews[pane] = nil
        }
        updateFrames()
    }

    // MARK: - Actions

    @discardableResult
    public func splitPane(
        _ pane: WorkspaceID,
        direction: WorkspaceDirection,
        newPane: WorkspaceID,
        splitID: WorkspaceID = .random(),
        kind: WorkspacePaneKind = .terminal
    ) throws -> WorkspaceID {
        let previous = splitLayout
        let result = try splitLayout.split(
            pane,
            direction: direction,
            newPane: newPane,
            splitID: splitID,
            kind: kind
        )
        changed(from: previous, action: .split(
            pane: pane,
            direction: direction,
            newPane: newPane,
            split: splitID,
            kind: kind
        ))
        return result
    }

    public func closePane(_ pane: WorkspaceID) throws {
        let previous = splitLayout
        try splitLayout.close(pane)
        changed(from: previous, action: .close(pane: pane))
    }

    public func closeFocusedPane() throws {
        try closePane(splitLayout.focus)
    }

    public func focusPane(_ pane: WorkspaceID) {
        let previous = splitLayout
        guard (try? splitLayout.focus(pane)) != nil else { return }
        changed(from: previous, action: .focus(pane: pane))
    }

    @discardableResult
    public func focus(direction: WorkspaceDirection) -> Bool {
        let previous = splitLayout
        guard splitLayout.focus(direction: direction) else { return false }
        changed(from: previous, action: .focusDirection(direction))
        return true
    }

    public func setZoom(_ value: Bool) {
        let previous = splitLayout
        splitLayout.setZoom(value)
        guard splitLayout != previous else { return }
        changed(from: previous, action: .setZoom(splitLayout.zoomed))
    }

    public func equalize() {
        let previous = splitLayout
        splitLayout.equalize()
        guard splitLayout != previous else { return }
        changed(from: previous, action: .equalize)
    }

    // MARK: - Divider drag

    func beginDividerDrag() {
        // A drag tracks the pointer exactly, so it never animates frames.
        isDraggingDivider = true
    }

    func dragDivider(_ split: WorkspaceID, to point: NSPoint) {
        guard let divider = dividerPlacements().first(where: { $0.split == split }) else { return }
        let ratio: Double
        switch divider.axis {
        case .horizontal:
            guard divider.splitBounds.width > 0 else { return }
            ratio = (Double(point.x) - Double(divider.splitBounds.x))
                / Double(divider.splitBounds.width)
        case .vertical:
            guard divider.splitBounds.height > 0 else { return }
            ratio = (Double(point.y) - Double(divider.splitBounds.y))
                / Double(divider.splitBounds.height)
        }
        previewDividerRatio(split, ratio: ratio)
    }

    /// Clamps the model ratio and keeps the minimum pane extent on both sides.
    /// A view too small for two minimums falls back to the model range so the
    /// divider still moves.
    private func clampedRatio(_ split: WorkspaceID, ratio: Double) -> Double {
        let modelClamped = min(
            max(ratio.isFinite ? ratio : 0.5, WorkspaceLimits.minRatio),
            WorkspaceLimits.maxRatio
        )
        guard let divider = dividerPlacements().first(where: { $0.split == split }) else {
            return modelClamped
        }
        let extent = divider.axis == .horizontal
            ? CGFloat(divider.splitBounds.width)
            : CGFloat(divider.splitBounds.height)
        guard extent > 0, minimumPaneSize > 0 else { return modelClamped }
        let minimumRatio = Double(minimumPaneSize / extent)
        let lower = max(WorkspaceLimits.minRatio, minimumRatio)
        let upper = min(WorkspaceLimits.maxRatio, 1 - minimumRatio)
        guard lower <= upper else { return modelClamped }
        return min(max(modelClamped, lower), upper)
    }

    /// Moves a divider's local mirror immediately. Program-facing sizes and the
    /// ratio request stay coalesced, so a 120 Hz drag does not become a storm.
    public func previewDividerRatio(_ split: WorkspaceID, ratio: Double) {
        let clamped = clampedRatio(split, ratio: ratio)
        do {
            try splitLayout.setRatio(split, ratio: clamped)
        } catch {
            return
        }
        pendingRatios[split] = clamped
        updateFrames()
        scheduleResizeTimer()
    }

    public func endDividerDrag() {
        isDraggingDivider = false
        _ = drainResizes(force: true)
        onLayoutChanged?(splitLayout)
    }

    @discardableResult
    public func drainResizes(at time: TimeInterval? = nil, force: Bool = false) -> Int {
        let moment = time ?? now()
        let sent = coalescer.drain(at: moment, force: force)
        sendPendingRatios(at: moment, force: force)
        if coalescer.hasPending || !pendingRatios.isEmpty {
            scheduleResizeTimer()
        } else {
            stopResizeTimer()
        }
        return sent
    }

    public func flushResizes() {
        _ = drainResizes(force: true)
    }

    // MARK: - Frames and sizes

    private var viewport: WorkspaceViewport {
        WorkspaceViewport(
            width: Int(bounds.width.rounded(.down)),
            height: Int(bounds.height.rounded(.down))
        )
    }

    private func changed(from previous: SplitLayout, action: WorkspaceAction) {
        discardRemovedPanes(previous: previous)
        prunePendingRatios()
        updateFrames(animated: isStructuralChange(from: previous))
        onLayoutChanged?(splitLayout)
        onAction?(action)
    }

    /// A split can disappear while its drag is still coalescing. Drop that
    /// stale intent so a daemon reply never receives a ratio for a missing split.
    private func prunePendingRatios() {
        for split in pendingRatios.keys where splitLayout.splitNode(split) == nil {
            pendingRatios[split] = nil
        }
    }

    private func discardRemovedPanes(previous: SplitLayout) {
        let current = Set(splitLayout.paneIDs)
        for pane in previous.paneIDs where !current.contains(pane) {
            if let card = cards.removeValue(forKey: pane) {
                collapse(card)
            } else {
                contentViews[pane]?.removeFromSuperview()
                placeholders[pane]?.removeFromSuperview()
            }
            contentViews[pane] = nil
            placeholders[pane] = nil
            coalescer.forget(pane)
            onPaneRemoved?(pane)
        }
    }

    private func contentView(for pane: WorkspacePane) -> NSView {
        if let view = contentViews[pane.id] {
            return view
        }
        if let placeholder = placeholders[pane.id] {
            return placeholder
        }
        let placeholder = WorkspacePanePlaceholderView(pane: pane)
        placeholders[pane.id] = placeholder
        if cardStyle != nil {
            card(for: pane).setBody(placeholder)
        } else {
            addSubview(placeholder, positioned: .below, relativeTo: nil)
        }
        return placeholder
    }

    private func updateFrames(animated: Bool = false) {
        let size = viewport
        let placements = WorkspaceGeometry.panes(of: splitLayout, in: size)
        let visible = Set(placements.map(\.pane))

        if let style = effectiveCardStyle {
            updateCards(placements, style: style, animated: animated)
            finishUpdate(placements, size: size, sizeRect: { [self] placement in
                cardBodyRect(placement.rect, style: style)
            })
            return
        }

        for placement in placements {
            guard let pane = splitLayout.pane(placement.pane) else { continue }
            let view = contentView(for: pane)
            view.frame = nsRect(placement.rect)
            view.isHidden = false
        }
        for (pane, view) in contentViews where !visible.contains(pane) {
            view.isHidden = true
        }
        for (pane, view) in placeholders where !visible.contains(pane) {
            view.isHidden = true
        }

        finishUpdate(placements, size: size, sizeRect: { $0.rect })
    }

    private func finishUpdate(
        _ placements: [WorkspacePanePlacement],
        size: WorkspaceViewport,
        sizeRect: (WorkspacePanePlacement) -> WorkspaceRect
    ) {
        syncDividerViews(WorkspaceGeometry.dividers(of: splitLayout, in: size))

        if cardStyle != nil {
            focusRing.isHidden = true
        } else if let focused = placements.first(where: { $0.pane == splitLayout.focus }) {
            let rect = focused.rect
            focusRing.frame = NSRect(
                x: CGFloat(rect.x) + 1,
                y: CGFloat(rect.y) + 1,
                width: max(0, CGFloat(rect.width) - 2),
                height: max(0, CGFloat(rect.height) - 2)
            )
            focusRing.isHidden = splitLayout.visiblePaneCount <= 1
        } else {
            focusRing.isHidden = true
        }

        for placement in placements {
            let metrics = metricsProvider(placement.pane)
            guard metrics.cellWidth > 0, metrics.cellHeight > 0 else { continue }
            coalescer.request(
                WorkspacePaneSize(pane: placement.pane, rect: sizeRect(placement), metrics: metrics)
            )
        }
        for pane in coalescer.trackedPanes where !splitLayout.contains(pane) {
            coalescer.forget(pane)
        }
        if coalescer.hasPending || !pendingRatios.isEmpty {
            scheduleResizeTimer()
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Workspace")
        let count = placements.count
        setAccessibilityValue("\(count) pane\(count == 1 ? "" : "s")")
    }

    private func syncDividerViews(_ placements: [WorkspaceDividerPlacement]) {
        let ids = Set(placements.map(\.split))
        for (split, view) in dividerViews where !ids.contains(split) {
            view.removeFromSuperview()
            dividerViews[split] = nil
        }
        for placement in placements {
            let view: WorkspaceDividerView
            if let existing = dividerViews[placement.split] {
                view = existing
            } else {
                view = WorkspaceDividerView(placement: placement)
                view.isSlim = cardStyle != nil
                view.workspace = self
                dividerViews[placement.split] = view
                addSubview(view, positioned: .below, relativeTo: focusRing)
            }
            view.placement = placement
            view.frame = dividerFrame(placement)
            view.needsLayout = true
        }
    }

    private func dividerFrame(_ divider: WorkspaceDividerPlacement) -> NSRect {
        // The hit area spans the gutter between cards, at least the chrome's
        // hit width so the thin line is easy to grab.
        let hitArea = WorkspaceChrome.current.dividerHitArea
        let thickness: CGFloat = cardStyle.map { max($0.gap, hitArea) } ?? hitArea
        let region = divider.splitBounds
        switch divider.axis {
        case .horizontal:
            let width = min(thickness, CGFloat(max(region.width, 1)))
            let minX = CGFloat(region.x)
            let maxX = CGFloat(region.maxX)
            let origin = min(max(CGFloat(divider.frame.x) - width / 2, minX), max(minX, maxX - width))
            return NSRect(x: origin, y: CGFloat(region.y), width: width, height: CGFloat(region.height))
        case .vertical:
            let height = min(thickness, CGFloat(max(region.height, 1)))
            let minY = CGFloat(region.y)
            let maxY = CGFloat(region.maxY)
            let origin = min(max(CGFloat(divider.frame.y) - height / 2, minY), max(minY, maxY - height))
            return NSRect(x: CGFloat(region.x), y: origin, width: CGFloat(region.width), height: height)
        }
    }

    private func nsRect(_ rect: WorkspaceRect) -> NSRect {
        NSRect(x: CGFloat(rect.x), y: CGFloat(rect.y), width: CGFloat(rect.width), height: CGFloat(rect.height))
    }

    // MARK: - Cards

    public func refreshHeaders() {
        guard let headerProvider else { return }
        for (pane, card) in cards {
            card.apply(header: headerProvider(pane), zoomed: splitLayout.zoomed)
        }
    }

    private func isStructuralChange(from previous: SplitLayout) -> Bool {
        previous.paneIDs != splitLayout.paneIDs
            || previous.zoomed != splitLayout.zoomed
            || previous.focus != splitLayout.focus
            || previous.visiblePaneCount != splitLayout.visiblePaneCount
    }

    private var canAnimate: Bool {
        window != nil && !inLiveResize && !isDraggingDivider && hasLaidOutCards
    }

    /// Full screen drops the window edge inset so the cards reach the screen
    /// at the top, matching the system's full-screen titlebar reveal.
    private var effectiveCardStyle: WorkspacePaneCardStyle? {
        guard var style = cardStyle else { return nil }
        if isFullScreen { style.outerInset = 0 }
        return style
    }

    /// The card for a pane, for offscreen chrome checks.
    func paneCard(_ pane: WorkspaceID) -> WorkspacePaneCardView? {
        cards[pane]
    }

    private func card(for pane: WorkspacePane) -> WorkspacePaneCardView {
        if let card = cards[pane.id] {
            return card
        }
        let card = WorkspacePaneCardView(pane: pane.id, style: cardStyle ?? .standard)
        card.paneBackgroundColor = paneBackgroundColor
        let id = pane.id
        card.onActivate = { [weak self] in
            self?.activate(id)
        }
        card.onCommand = { [weak self] command in
            guard let self else { return }
            activate(id)
            onHeaderCommand?(id, command)
        }
        card.isHidden = true
        cards[pane.id] = card
        addSubview(card, positioned: .below, relativeTo: nil)
        if let headerProvider {
            card.apply(header: headerProvider(pane.id), zoomed: splitLayout.zoomed)
        } else {
            card.apply(header: WorkspacePaneHeader(title: "Pane \(pane.id.shortPrefix)"), zoomed: splitLayout.zoomed)
        }
        return card
    }

    /// Focus through the responder chain when the content can take it, so
    /// the host hears about the change exactly as it does for a click inside.
    private func activate(_ pane: WorkspaceID) {
        if let body = contentViews[pane], body.acceptsFirstResponder, let window {
            if window.firstResponder !== body {
                window.makeFirstResponder(body)
            }
        }
        if splitLayout.focus != pane {
            focusPane(pane)
        }
    }

    private func rebuildCards() {
        for card in cards.values {
            card.removeFromSuperview()
        }
        cards.removeAll()
        hasLaidOutCards = false
        for (pane, view) in contentViews {
            view.removeFromSuperview()
            if cardStyle != nil, let model = splitLayout.pane(pane) {
                card(for: model).setBody(view)
            } else {
                addSubview(view, positioned: .below, relativeTo: nil)
            }
        }
        for (pane, view) in placeholders {
            view.removeFromSuperview()
            if cardStyle != nil, let model = splitLayout.pane(pane) {
                card(for: model).setBody(view)
            } else {
                addSubview(view, positioned: .below, relativeTo: nil)
            }
        }
        for view in dividerViews.values {
            view.removeFromSuperview()
        }
        dividerViews.removeAll()
        updateFrames()
    }

    private func cardFrame(_ rect: WorkspaceRect, style: WorkspacePaneCardStyle) -> NSRect {
        let half = style.gap / 2
        let left = rect.x <= 0 ? style.outerInset : half
        let top = rect.y <= 0 ? style.outerInset : half
        let right = rect.maxX >= viewport.width ? style.outerInset : half
        let bottom = rect.maxY >= viewport.height ? style.outerInset : half
        return NSRect(
            x: CGFloat(rect.x) + left,
            y: CGFloat(rect.y) + top,
            width: max(0, CGFloat(rect.width) - left - right),
            height: max(0, CGFloat(rect.height) - top - bottom)
        )
    }

    private func cardBodyRect(_ rect: WorkspaceRect, style: WorkspacePaneCardStyle) -> WorkspaceRect {
        let frame = cardFrame(rect, style: style)
        let body = style.bodyRect(in: frame.size)
        return WorkspaceRect(
            x: Int(frame.minX + body.minX),
            y: Int(frame.minY + body.minY),
            width: Int(body.width.rounded(.down)),
            height: Int(body.height.rounded(.down))
        )
    }

    private func updateCards(
        _ placements: [WorkspacePanePlacement],
        style: WorkspacePaneCardStyle,
        animated requested: Bool
    ) {
        let animated = requested && canAnimate
        let visible = Set(placements.map(\.pane))
        let showsFocus = placements.count > 1
        var appearing: [(WorkspacePaneCardView, NSRect)] = []
        var moving: [(WorkspacePaneCardView, NSRect)] = []

        for placement in placements {
            guard let pane = splitLayout.pane(placement.pane) else { continue }
            let card = card(for: pane)
            if card.style != style { card.style = style }
            _ = contentView(for: pane)
            let target = cardFrame(placement.rect, style: style)
            if card.isHidden {
                card.isHidden = false
                if animated {
                    // A new or restored pane grows in from a smaller card.
                    card.frame = target.insetBy(dx: target.width * 0.08, dy: target.height * 0.08)
                    card.alphaValue = 0
                    appearing.append((card, target))
                } else {
                    card.frame = target
                    card.alphaValue = 1
                }
            } else if animated && card.frame != target {
                moving.append((card, target))
            } else {
                card.frame = target
                card.alphaValue = 1
            }
            card.setFocus(placement.pane == splitLayout.focus, showsFocus: showsFocus, animated: hasLaidOutCards && window != nil)
        }

        var hiding: [WorkspacePaneCardView] = []
        for (pane, card) in cards where !visible.contains(pane) && !card.isHidden {
            if animated {
                hiding.append(card)
            } else {
                card.isHidden = true
            }
        }

        if animated, !(appearing.isEmpty && moving.isEmpty && hiding.isEmpty) {
            WorkspaceMotion.animate(WorkspaceMotion.duration, {
                for (card, target) in appearing + moving {
                    card.animator().frame = target
                    card.animator().alphaValue = 1
                }
                for card in hiding {
                    card.animator().alphaValue = 0
                }
            }, completion: { [weak self] in
                guard let self else { return }
                for card in hiding where !Set(self.panePlacements().map(\.pane)).contains(card.pane) {
                    card.isHidden = true
                    card.alphaValue = 1
                }
            })
        }
        if window != nil && !placements.isEmpty {
            hasLaidOutCards = true
        }
        updateTrafficLightsHost(placements)
    }

    /// The buttons belong on the card whose rectangle starts at the window's
    /// top-left. In full screen the system owns them, so the host is detached
    /// until the window returns to its normal size.
    private func updateTrafficLightsHost(_ placements: [WorkspacePanePlacement]) {
        let topLeft = isFullScreen ? nil : placements.first { $0.rect.x <= 0 && $0.rect.y <= 0 }?.pane
        guard topLeft != trafficLightsPane else { return }
        if let previous = trafficLightsPane, let card = cards[previous] {
            card.detachTrafficLights(trafficLightsHost)
        }
        trafficLightsPane = topLeft
        if let topLeft, let card = cards[topLeft] {
            card.attachTrafficLights(trafficLightsHost)
        } else if trafficLightsHost.superview != nil {
            trafficLightsHost.removeFromSuperview()
        }
    }

    /// A closed pane shrinks and fades in place, then leaves the hierarchy.
    private func collapse(_ card: WorkspacePaneCardView) {
        guard canAnimate, !card.isHidden else {
            card.body?.removeFromSuperview()
            card.removeFromSuperview()
            return
        }
        let frame = card.frame
        WorkspaceMotion.animate(WorkspaceMotion.shortDuration, {
            card.animator().alphaValue = 0
            card.animator().frame = frame.insetBy(dx: frame.width * 0.06, dy: frame.height * 0.06)
        }, completion: {
            if let body = card.body, body.superview === card {
                body.removeFromSuperview()
            }
            card.removeFromSuperview()
        })
    }

    // MARK: - Timers

    private func scheduleResizeTimer() {
        guard isAutomaticResizeDraining, resizeTimer == nil,
              coalescer.hasPending || !pendingRatios.isEmpty else { return }
        let timer = Timer(
            timeInterval: coalescer.interval,
            target: self,
            selector: #selector(resizeTimerFired(_:)),
            userInfo: nil,
            repeats: true
        )
        resizeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopResizeTimer() {
        resizeTimer?.invalidate()
        resizeTimer = nil
    }

    @objc private func resizeTimerFired(_ timer: Timer) {
        _ = drainResizes()
    }

    private func sendPendingRatios(at time: TimeInterval, force: Bool) {
        guard !pendingRatios.isEmpty else { return }
        if !force && time - lastRatioDrain < coalescer.interval { return }
        for (split, ratio) in pendingRatios {
            onAction?(.setRatio(split: split, ratio: ratio))
        }
        pendingRatios.removeAll(keepingCapacity: true)
        lastRatioDrain = time
    }
}

@MainActor
private final class WorkspaceDividerView: NSView {
    var placement: WorkspaceDividerPlacement {
        didSet { needsLayout = true }
    }
    weak var workspace: SplitWorkspaceView?
    /// Kept for the host's two modes; both draw the same line.
    var isSlim = false
    /// Invisible at rest; a capsule along the whole split on hover
    /// or drag. No grab handle.
    private let line = CALayer()
    private var isHot = false {
        didSet { if isHot != oldValue { updateLine() } }
    }
    private var tracking: NSTrackingArea?

    init(placement: WorkspaceDividerPlacement) {
        self.placement = placement
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(line)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    var isHighlighted: Bool { isHot }
    var lineFrame: CGRect { line.frame }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: placement.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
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

    override func mouseEntered(with event: NSEvent) { isHot = true }
    override func mouseExited(with event: NSEvent) { isHot = false }

    override func layout() {
        super.layout()
        updateLine()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLine()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLine()
    }

    private func updateLine() {
        let chrome = WorkspaceChrome.current
        let scale = window?.backingScaleFactor ?? 2
        let width = isHot ? chrome.dividerHoverWidth : 1 / scale
        let rect: CGRect
        switch placement.axis {
        case .horizontal:
            rect = CGRect(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height)
        case .vertical:
            rect = CGRect(x: 0, y: (bounds.height - width) / 2, width: bounds.width, height: width)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(WorkspaceMotion.reduceMotion ? 0 : chrome.hoverDuration)
        line.frame = rect
        line.cornerRadius = isHot ? width / 2 : 0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // At rest the gap alone separates panes; the capsule shows only
            // under the pointer or during a drag.
            line.backgroundColor = (isHot ? NSColor.tertiaryLabelColor : NSColor.clear).cgColor
        }
        CATransaction.commit()
    }

    /// Where the pointer grabbed the divider, relative to its centre line, so
    /// the divider never jumps to the pointer on the first drag event.
    private var grabOffset: CGFloat = 0

    override func mouseDown(with event: NSEvent) {
        isHot = true
        guard let workspace else { return }
        let point = workspace.convert(event.locationInWindow, from: nil)
        grabOffset = placement.axis == .horizontal
            ? point.x - CGFloat(placement.frame.x)
            : point.y - CGFloat(placement.frame.y)
        workspace.beginDividerDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        drag(event)
    }

    override func mouseUp(with event: NSEvent) {
        drag(event)
        workspace?.endDividerDrag()
    }

    /// The workspace reads split bounds in its own coordinates, so the point
    /// must be converted there and not to this view, which moves with the drag.
    private func drag(_ event: NSEvent) {
        guard let workspace else { return }
        var point = workspace.convert(event.locationInWindow, from: nil)
        switch placement.axis {
        case .horizontal: point.x -= grabOffset
        case .vertical: point.y -= grabOffset
        }
        workspace.dragDivider(placement.split, to: point)
    }
}

/// Internal rather than private so the design render checks can show it.
@MainActor
final class WorkspacePanePlaceholderView: NSView {
    let pane: WorkspacePane

    init(pane: WorkspacePane) {
        self.pane = pane
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Pane \(pane.id.shortPrefix)")
        setAccessibilityHelp("\(pane.kind.rawValue) pane")
        wantsLayer = true
        let label = NSTextField(labelWithString: "Pane \(pane.id.shortPrefix)")
        let callout = NSFont.preferredFont(forTextStyle: .callout)
        label.font = callout.fontDescriptor.withDesign(.monospaced)
            .flatMap { NSFont(descriptor: $0, size: 0) } ?? callout
        label.textColor = .secondaryLabelColor
        label.setAccessibilityElement(false)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

}

@MainActor
private final class WorkspaceFocusRingView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 2
        layer?.cornerRadius = 2
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }
}
