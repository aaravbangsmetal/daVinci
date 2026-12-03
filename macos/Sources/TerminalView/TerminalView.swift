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
@MainActor
public final class TerminalView: NSView {
    public let renderer: CoreTextTerminalRenderer
    public weak var frameSource: (any TerminalFrameSource)?
    public weak var linkSource: (any TerminalLinkSource)?
    public var linkResolver = LinkResolver()
    public var linkOpener: (any LinkOpening)? = WorkspaceLinkOpener()

    public private(set) var lastPlan: TerminalRenderPlan?
    public private(set) var hoveredLink: TerminalLink?
    private var trackingArea: NSTrackingArea?

    public init(
        frame: NSRect = .zero,
        renderer: CoreTextTerminalRenderer = CoreTextTerminalRenderer()
    ) {
        self.renderer = renderer
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = renderer.palette.background.cgColor
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    public override var isFlipped: Bool { false }

    public override var isOpaque: Bool { true }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        guard let source = frameSource, let frame = source.acquireFrame() else {
            context.setFillColor(renderer.palette.background.cgColor)
            context.fill(bounds)
            return
        }
        defer { source.releaseFrame() }
        let plan = renderer.plan(frame, in: bounds)
        lastPlan = plan
        renderer.draw(frame, in: context, bounds: bounds)
        drawHoverPreview(in: context)
    }

    /// Request one latest frame after damage. Coalesces with any pending
    /// AppKit display pass; the renderer never builds a frame queue.
    public func invalidateFrame() {
        needsDisplay = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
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
}
