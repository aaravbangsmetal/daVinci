import AppKit

/// The narrow seam between the C client and the view. P6.2's `acquire_frame`
/// borrows the mirror's immutable render state until `release_frame`; this
/// protocol keeps that lifetime explicit even though the current adapter has
/// no C ABI yet. A source must return the same immutable frame until released.
@MainActor
public protocol TerminalFrameSource: AnyObject {
    func acquireFrame() -> TerminalFrame?
    func releaseFrame()
}

/// The read-only hyperlink seam. The client mirror owns OSC 8 targets, so the
/// view asks for the URI of a viewport cell instead of inventing one from the
/// text it painted.
@MainActor
public protocol TerminalLinkSource: AnyObject {
    func hyperlinkURI(column: Int, row: Int) -> String?
}

/// AppKit host for the CoreText reference renderer. It draws one frame per
/// display pass, never queues frames, and asks the source for a fresh snapshot
/// each time AppKit needs pixels.
///
/// Drawing is gated so a hidden, occluded or synchronized view does no render
/// work at all. Cursor blinking is the only recurring animation and it runs
/// only while the view is visible, so an animation in a hidden pane never
/// reaches the GPU.
@MainActor
public final class TerminalView: NSView {
    public let renderer: CoreTextTerminalRenderer
    public let imageCache: TerminalImageCache
    public weak var frameSource: (any TerminalFrameSource)?
    public weak var linkSource: (any TerminalLinkSource)?
    public var linkResolver = LinkResolver()
    public var linkOpener: (any LinkOpening)? = WorkspaceLinkOpener()

    public private(set) var lastPlan: TerminalRenderPlan?
    public private(set) var hoveredLink: TerminalLink?
    private var trackingArea: NSTrackingArea?
    public private(set) var renderGate = TerminalRenderGate()
    public private(set) var cursorBlink = TerminalCursorBlink()
    public private(set) var isCursorAnimationRunning = false

    private var cursorTimer: Timer?
    private var lastFrameHasBlinkingCursor = false

    public init(
        frame: NSRect = .zero,
        renderer: CoreTextTerminalRenderer = CoreTextTerminalRenderer(),
        imageCache: TerminalImageCache = TerminalImageCache()
    ) {
        self.renderer = renderer
        self.imageCache = imageCache
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = renderer.palette.background.cgColor
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public override var isFlipped: Bool { false }

    public override var isOpaque: Bool { true }

    /// The gate value drives tests and window-state changes. Setting it
    /// coalesces any pending frame and starts or stops cursor animation.
    public var isRenderVisible: Bool {
        get { renderGate.isVisible }
        set {
            guard renderGate.isVisible != newValue else { return }
            renderGate.isVisible = newValue
            gateDidChange()
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard renderGate.allowsDraw else { return }
        defer { renderGate.didDraw() }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        guard let source = frameSource, let frame = source.acquireFrame() else {
            context.setFillColor(renderer.palette.background.cgColor)
            context.fill(bounds)
            return
        }
        defer { source.releaseFrame() }

        imageCache.ingest(frame.images)
        lastFrameHasBlinkingCursor = frame.cursor?.blinking ?? false
        if !lastFrameHasBlinkingCursor {
            cursorBlink.reset()
        }

        let plan = renderer.plan(frame, in: bounds, showCursor: cursorBlink.isOn)
        lastPlan = plan
        renderer.draw(
            frame,
            in: context,
            bounds: bounds,
            showCursor: cursorBlink.isOn,
            imageCache: imageCache
        )
        drawHoverPreview(in: context)
        updateCursorAnimation()
    }

    /// Request one latest frame after damage. Coalesces with any pending
    /// AppKit display pass; the renderer never builds a frame queue.
    public func invalidateFrame() {
        renderGate.invalidate()
        scheduleDrawIfAllowed()
    }

    /// Synchronized output holds intermediate frames until the program
    /// releases the hold, then draws the latest state exactly once.
    public func setSynchronizedOutput(_ held: Bool) {
        guard renderGate.isSynchronized != held else { return }
        renderGate.isSynchronized = held
        gateDidChange()
    }

    /// Advance the cursor phase. Exposed so a test can drive a frame without
    /// waiting on the run loop.
    @discardableResult
    public func advanceCursorBlink() -> Bool {
        guard isCursorAnimationRunning else { return false }
        cursorBlink.advance()
        renderGate.invalidate()
        scheduleDrawIfAllowed()
        return true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        updateOcclusionObservation()
        refreshVisibility()
        if window != nil {
            imageCache.startMemoryPressureMonitoring()
        }
    }

    public override func viewDidHide() {
        super.viewDidHide()
        refreshVisibility()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshVisibility()
    }

    private func updateOcclusionObservation() {
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didChangeOcclusionStateNotification,
            object: nil
        )
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowOcclusionChanged),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: window
        )
    }

    @objc private func windowOcclusionChanged(_ notification: Notification) {
        refreshVisibility()
    }

    /// A view is visible when its window shows it and the system does not
    /// report the window as occluded or minimized.
    private func refreshVisibility() {
        let windowVisible = window.map {
            !$0.isMiniaturized && $0.occlusionState.contains(.visible)
        } ?? false
        isRenderVisible = !isHiddenOrHasHiddenAncestor && windowVisible
    }

    private func gateDidChange() {
        if renderGate.allowsDraw {
            scheduleDrawIfAllowed()
        } else {
            stopCursorAnimation()
        }
        updateCursorAnimation()
    }

    private func scheduleDrawIfAllowed() {
        guard renderGate.displayRequested() else { return }
        needsDisplay = true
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
        _ = updateHover(
            at: convert(event.locationInWindow, from: nil),
            commandHeld: event.modifierFlags.contains(.command)
        )
    }

    public override func mouseExited(with event: NSEvent) {
        _ = updateHover(at: nil, commandHeld: false)
    }

    public override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let point = convert(event.locationInWindow, from: nil)
            if openLink(at: point) { return }
        }
        super.mouseDown(with: event)
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard hoveredLink != nil else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// Update the Command-hover preview. Exposed for tests and for hosts that
    /// track modifiers without a mouse move.
    @discardableResult
    public func updateHover(at point: CGPoint?, commandHeld: Bool = true) -> TerminalLink? {
        let link = commandHeld ? point.flatMap { resolveLink(at: $0) } : nil
        guard link != hoveredLink else { return link }
        hoveredLink = link
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        return link
    }

    /// Resolve and open the link under a point. The caller decides whether the
    /// Command modifier is held; mouse handling checks the event flags.
    @discardableResult
    public func openLink(at point: CGPoint) -> Bool {
        guard let link = resolveLink(at: point) else { return false }
        return linkOpener?.open(link.target) ?? false
    }

    private func resolveLink(at point: CGPoint) -> TerminalLink? {
        guard let source = frameSource, let frame = source.acquireFrame() else {
            return nil
        }
        defer { source.releaseFrame() }

        let links = linkSource
        let provider: ((Int, Int) -> String?)? = links.map { link in
            { column, row in link.hyperlinkURI(column: column, row: row) }
        }
        return linkResolver.link(
            at: point,
            in: bounds,
            frame: frame,
            metrics: renderer.metrics,
            hyperlinkURI: provider
        )
    }

    private func drawHoverPreview(in context: CGContext) {
        guard let link = hoveredLink else { return }
        let text = link.target.displayString
        guard !text.isEmpty else { return }

        let inset: CGFloat = 6
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let measured = (text as NSString).size(withAttributes: attributes)
        let width = min(measured.width + inset * 2, max(0, bounds.width - inset * 2))
        let height = measured.height + inset * 2
        let rect = CGRect(
            x: bounds.minX + inset,
            y: bounds.minY + inset,
            width: width,
            height: height
        )

        context.saveGState()
        defer { context.restoreGState() }
        NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
        let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        (text as NSString).draw(in: rect.insetBy(dx: inset, dy: inset), withAttributes: attributes)
    }

    private func updateCursorAnimation() {
        let wanted = renderGate.allowsDraw && lastFrameHasBlinkingCursor
        if wanted {
            startCursorAnimation()
        } else {
            stopCursorAnimation()
        }
    }

    private func startCursorAnimation() {
        guard cursorTimer == nil else { return }
        let timer = Timer(
            timeInterval: cursorBlink.interval,
            target: self,
            selector: #selector(cursorBlinkFired(_:)),
            userInfo: nil,
            repeats: true
        )
        timer.tolerance = cursorBlink.interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        cursorTimer = timer
        isCursorAnimationRunning = true
    }

    private func stopCursorAnimation() {
        cursorTimer?.invalidate()
        cursorTimer = nil
        isCursorAnimationRunning = false
        cursorBlink.reset()
    }

    @objc private func cursorBlinkFired(_ timer: Timer) {
        advanceCursorBlink()
    }
}
