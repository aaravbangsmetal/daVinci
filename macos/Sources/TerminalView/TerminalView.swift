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

/// AppKit host for the CoreText reference renderer. It draws one frame per
/// display pass, never queues frames, and asks the source for a fresh snapshot
/// each time AppKit needs pixels.
@MainActor
public final class TerminalView: NSView {
    public let renderer: CoreTextTerminalRenderer
    public weak var frameSource: (any TerminalFrameSource)?

    public private(set) var lastPlan: TerminalRenderPlan?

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
    }

    /// Request one latest frame after damage. Coalesces with any pending
    /// AppKit display pass; the renderer never builds a frame queue.
    public func invalidateFrame() {
        needsDisplay = true
    }
}
