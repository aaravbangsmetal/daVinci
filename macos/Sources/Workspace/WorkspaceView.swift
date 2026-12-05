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

    private let coalescer: PaneResizeCoalescer
    private let focusRing = WorkspaceFocusRingView()
    private var contentViews: [WorkspaceID: NSView] = [:]
    private var placeholders: [WorkspaceID: WorkspacePanePlaceholderView] = [:]
    private var dividerViews: [WorkspaceID: WorkspaceDividerView] = [:]
    private var pendingRatios: [WorkspaceID: Double] = [:]
    private var lastRatioDrain: TimeInterval = -.infinity
    private var resizeTimer: Timer?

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
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        addSubview(focusRing)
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
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: - Public state

    public var focusedPaneID: WorkspaceID {
        splitLayout.focus
    }

    public var isFocusRingVisible: Bool {
        !focusRing.isHidden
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
        updateFrames()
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
            // Content sits behind every divider, even when it is installed
            // after the split view was laid out.
            addSubview(view, positioned: .below, relativeTo: nil)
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
        // The drag itself is stateless; the flag documents the phase for the
        // resize timer and future cancellation.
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
        updateFrames()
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
            contentViews[pane]?.removeFromSuperview()
            contentViews[pane] = nil
            placeholders[pane]?.removeFromSuperview()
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
        addSubview(placeholder, positioned: .below, relativeTo: nil)
        return placeholder
    }

    private func updateFrames() {
        let size = viewport
        let placements = WorkspaceGeometry.panes(of: splitLayout, in: size)
        let visible = Set(placements.map(\.pane))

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

        syncDividerViews(WorkspaceGeometry.dividers(of: splitLayout, in: size))

        if let focused = placements.first(where: { $0.pane == splitLayout.focus }) {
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
                WorkspacePaneSize(pane: placement.pane, rect: placement.rect, metrics: metrics)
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
                view.workspace = self
                dividerViews[placement.split] = view
                addSubview(view, positioned: .below, relativeTo: focusRing)
            }
            view.placement = placement
            view.frame = dividerFrame(placement)
            view.needsDisplay = true
        }
    }

    private func dividerFrame(_ divider: WorkspaceDividerPlacement) -> NSRect {
        let thickness: CGFloat = 7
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
    var placement: WorkspaceDividerPlacement
    weak var workspace: SplitWorkspaceView?

    init(placement: WorkspaceDividerPlacement) {
        self.placement = placement
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        let line: NSRect
        switch placement.axis {
        case .horizontal:
            line = NSRect(x: floor((bounds.width - 1) / 2), y: 0, width: 1, height: bounds.height)
        case .vertical:
            line = NSRect(x: 0, y: floor((bounds.height - 1) / 2), width: bounds.width, height: 1)
        }
        NSBezierPath(rect: line).fill()
    }

    override func mouseDown(with event: NSEvent) {
        workspace?.beginDividerDrag()
        drag(event)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(event)
    }

    override func mouseUp(with event: NSEvent) {
        drag(event)
        workspace?.endDividerDrag()
    }

    private func drag(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        workspace?.dragDivider(placement.split, to: point)
    }
}

@MainActor
private final class WorkspacePanePlaceholderView: NSView {
    let pane: WorkspacePane

    init(pane: WorkspacePane) {
        self.pane = pane
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Pane \(pane.id.shortPrefix)")
        setAccessibilityHelp("\(pane.kind.rawValue) pane")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        NSBezierPath(rect: bounds).fill()

        let text = "Pane \(pane.id.shortPrefix)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let size = text.size(withAttributes: attributes)
        let origin = NSPoint(
            x: max(8, (bounds.width - size.width) / 2),
            y: max(8, (bounds.height - size.height) / 2)
        )
        text.draw(at: origin, withAttributes: attributes)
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
