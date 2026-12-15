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

/// A find result expressed in the frame's combined source rows, so it stays
/// on its text while output scrolls and history fills behind the screen.
public struct TerminalFindHighlight: Equatable, Sendable {
    public var row: Int
    public var column: Int
    public var length: Int
    public var isCurrent: Bool

    public init(row: Int, column: Int, length: Int, isCurrent: Bool) {
        self.row = row
        self.column = column
        self.length = max(0, length)
        self.isCurrent = isCurrent
    }
}

/// How the grid looks while find is open. The app passes its design tokens
/// in; the defaults draw square highlights and no dimming, so a standalone
/// view and the fixtures keep their plain output.
public struct TerminalFindStyle: Equatable, Sendable {
    /// Opacity of the paper laid over the whole grid while find is open, so
    /// the content recedes and each match's outline reads.
    public var dimAlpha: CGFloat
    /// Opacity of a match's outline, drawn in the pane controls' rest grey.
    public var matchAlpha: CGFloat
    /// Opacity of the current match's outline, in the same grey.
    public var currentMatchAlpha: CGFloat
    /// The match border's thickness. Matches are stroked, not filled.
    public var borderWidth: CGFloat
    /// Corner radius of a match's highlight, clamped to half its height.
    public var cornerRadius: CGFloat

    public init(
        dimAlpha: CGFloat,
        matchAlpha: CGFloat,
        currentMatchAlpha: CGFloat,
        cornerRadius: CGFloat,
        borderWidth: CGFloat = 1
    ) {
        self.dimAlpha = max(0, min(1, dimAlpha))
        self.matchAlpha = max(0, min(1, matchAlpha))
        self.currentMatchAlpha = max(0, min(1, currentMatchAlpha))
        self.cornerRadius = max(0, cornerRadius)
        self.borderWidth = max(0.5, borderWidth)
    }

    public static let plain = TerminalFindStyle(
        dimAlpha: 0,
        matchAlpha: 0.25,
        currentMatchAlpha: 0.5,
        cornerRadius: 0
    )
}

/// One painted run of a text selection, expressed in the frame's combined
/// source rows. `TerminalView` maps the row through scrollback to the viewport.
public struct TerminalSelectionHighlight: Equatable, Sendable {
    public var row: Int
    public var column: Int
    public var length: Int

    public init(row: Int, column: Int, length: Int) {
        self.row = row
        self.column = column
        self.length = max(0, length)
    }
}

/// One pointer region the view installs. Exposed so the pointer rules are
/// testable without the window server's cursor rectangles.
public struct TerminalCursorRegion: Equatable {
    public var rect: CGRect
    public var cursor: NSCursor

    public init(rect: CGRect, cursor: NSCursor) {
        self.rect = rect
        self.cursor = cursor
    }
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

    /// Find highlights are drawn above the text so they do not alter the
    /// renderer plan or fixture output. Row indices match `history + screen`.
    public var findHighlights: [TerminalFindHighlight] = [] {
        didSet { needsDisplay = true }
    }

    /// True while the find bar is open. The grid dims outside the matches;
    /// this is drawing only and never reaches the terminal or the daemon.
    public var isFindActive = false {
        didSet {
            guard isFindActive != oldValue else { return }
            needsDisplay = true
        }
    }

    public var findStyle = TerminalFindStyle.plain {
        didSet {
            guard findStyle != oldValue else { return }
            needsDisplay = true
        }
    }

    /// Selection runs are painted behind the glyphs as one tinted layer,
    /// keeping the renderer plan unchanged for fixtures.
    public var selectionHighlights: [TerminalSelectionHighlight] = [] {
        didSet { needsDisplay = true }
    }

    /// Moves the viewport by accumulated wheel lines. Positive means toward
    /// history, matching the pane's scroll model. Nil leaves the wheel to the
    /// responder chain.
    public var scrollLinesHandler: ((Double) -> Void)?

    /// True while the pane can scroll retained history. The alternate screen
    /// has none, so its wheel goes back up the responder chain and the input
    /// controller turns it into cursor keys.
    public var scrollsHistory = true

    /// The unused part of a precise scroll, kept across momentum events so a
    /// slow trackpad gesture never loses motion.
    private var scrollLineRemainder = 0.0

    /// False for a pane that does not have keyboard focus. Its cursor is a
    /// hollow block and never blinks; only the focused pane in a key window
    /// blinks.
    public var isCursorFocused = true {
        didSet {
            guard isCursorFocused != oldValue else { return }
            cursorBlink.reset()
            invalidateCursorCell()
            updateCursorAnimation()
        }
    }

    /// `terminal.cursor.blink`: how fast the focused cursor blinks unless the
    /// program asks for a steady one. Off keeps a steady cursor.
    public var cursorBlinkSpeed: TerminalCursorBlinkSpeed = .normal {
        didSet {
            guard cursorBlinkSpeed != oldValue else { return }
            cursorBlink.reset()
            invalidateCursorCell()
            updateCursorAnimation()
        }
    }

    /// The old boolean spelling of `cursor.blink`; true is Normal, false is
    /// Off. Callers that still set it keep working.
    public var cursorBlinkEnabled: Bool {
        get { cursorBlinkSpeed != .off }
        set { cursorBlinkSpeed = newValue ? .normal : .off }
    }

    /// `terminal.cursor.style`, drawn when the program has not chosen a shape
    /// or `terminal.cursor.forceStyle` is on.
    public var cursorStyleOverride: TerminalCursorStyle? {
        didSet {
            guard cursorStyleOverride != oldValue else { return }
            invalidateCursorCell()
            updateCursorAnimation()
        }
    }

    /// `terminal.cursor.forceStyle`: draw the chosen shape even when the
    /// program asked for another one. It is drawing only; the mirror still
    /// parses and reports the request.
    public var cursorForceStyle = false {
        didSet {
            guard cursorForceStyle != oldValue else { return }
            invalidateCursorCell()
            updateCursorAnimation()
        }
    }

    /// `terminal.colors.minimumContrast`: lift unreadable cell foregrounds.
    public var minimumContrastEnabled: Bool {
        get { renderer.minimumContrastEnabled }
        set {
            guard renderer.minimumContrastEnabled != newValue else { return }
            renderer.minimumContrastEnabled = newValue
            invalidateFrame()
        }
    }

    /// `terminal.colors.displayP3`: interpret colours in Display P3 and tag
    /// the drawn colours with the wide-gamut space.
    public var displayP3Enabled: Bool {
        get { renderer.displayP3Enabled }
        set {
            guard renderer.displayP3Enabled != newValue else { return }
            renderer.displayP3Enabled = newValue
            applyBackgroundAppearance()
            invalidateFrame()
        }
    }

    /// `terminal.colors.extendedPalette`: resolve 256-colour entries 16...255
    /// with the standard xterm cube or harmonized with the active theme.
    public var extendedPaletteMode: ExtendedPaletteMode {
        get { renderer.extendedPaletteMode }
        set {
            guard renderer.extendedPaletteMode != newValue else { return }
            renderer.extendedPaletteMode = newValue
            invalidateFrame()
        }
    }

    /// `terminal.cursor.color`: fill the cursor with the accent instead of
    /// the text colour.
    public var cursorUsesAccentColor: Bool {
        get { renderer.cursorUsesAccentColor }
        set {
            guard renderer.cursorUsesAccentColor != newValue else { return }
            renderer.cursorUsesAccentColor = newValue
            invalidateFrame()
        }
    }

    /// True while the program receives mouse reports. The pointer is an
    /// arrow then, because clicks reach the program instead of the text.
    public var mouseReportingEnabled = false {
        didSet {
            guard mouseReportingEnabled != oldValue else { return }
            scrollLineRemainder = 0
            window?.invalidateCursorRects(for: self)
        }
    }

    /// Nil asks the window. A test sets it to exercise the inactive
    /// appearance and selection colour without a key window.
    public var windowIsKeyOverride: Bool?

    /// A test or host may replace the blink periods; nil follows the chosen
    /// blink speed. It never reads or changes the user's defaults.
    public var cursorBlinkPeriods: (() -> (on: TimeInterval, off: TimeInterval))?

    /// A test can exercise Reduce Motion without changing the system setting.
    public var reduceMotionOverride: Bool?

    /// `pane.translucent`: draw the paper at this alpha; glyphs stay opaque.
    public var backgroundAlpha: CGFloat = 1 {
        didSet {
            guard backgroundAlpha != oldValue else { return }
            applyBackgroundAppearance()
        }
    }

    /// The paper behind the grid. Nil keeps the theme's background; a colour
    /// lets the pane card tint the terminal without changing text, ANSI,
    /// cursor or selection colours. The alpha is honoured, so a system
    /// material behind the view shows through the paper.
    public var surfaceColor: NSColor? {
        didSet { applyBackgroundAppearance() }
    }

    /// The paper this view paints, after the theme fallback.
    public var resolvedSurfaceColor: RGBAColor {
        guard let surfaceColor else { return renderer.palette.background }
        var resolved = RGBAColor(gray: 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let srgb = surfaceColor.usingColorSpace(.sRGB) ?? surfaceColor
            resolved = RGBAColor(
                red: srgb.redComponent,
                green: srgb.greenComponent,
                blue: srgb.blueComponent,
                alpha: srgb.alphaComponent
            )
        }
        return resolved
    }

    /// Tests can exercise the Reduce Transparency path without changing the
    /// system setting. The card reads the same override through Workspace.
    public var reduceTransparencyOverride: Bool? {
        didSet {
            guard reduceTransparencyOverride != oldValue else { return }
            applyBackgroundAppearance()
        }
    }

    public private(set) var lastPlan: TerminalRenderPlan?
    public private(set) var hoveredLink: TerminalLink?
    private var trackingArea: NSTrackingArea?
    public private(set) var renderGate = TerminalRenderGate()
    public private(set) var cursorBlink = TerminalCursorBlink()
    public private(set) var isCursorAnimationRunning = false

    private var cursorTimer: Timer?
    private var lastFrameCursor: TerminalCursor?
    private var lastCursorCellRect: CGRect?
    private var cursorOnlyRepaint = false
    private weak var keyObservedWindow: NSWindow?
    private var pacingDriver: TerminalPacingDriver?
    private var displayLink: (any TerminalDisplayLink)?
    private var isAsleep = false

    public init(
        frame: NSRect = .zero,
        renderer: CoreTextTerminalRenderer = CoreTextTerminalRenderer(),
        imageCache: TerminalImageCache = TerminalImageCache()
    ) {
        self.renderer = renderer
        self.imageCache = imageCache
        super.init(frame: frame)
        wantsLayer = true
        applyBackgroundAppearance()
        // Redraw at the new size during a resize instead of stretching the
        // previous bitmap, which reads as the text wobbling under a drag.
        layerContentsRedrawPolicy = .duringViewResize
        layerContentsPlacement = .topLeft

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self,
            selector: #selector(systemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        MainActor.assumeIsolated {
            displayLink?.invalidate()
        }
    }

    public override var isFlipped: Bool { false }

    public override var isOpaque: Bool { effectiveSurfaceColor.alpha >= 1 }

    /// A semantic surface tint must re-resolve when the view's appearance
    /// changes, even if the terminal palette did not.
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundAppearance()
    }

    /// A new size must show the latest frame at once; a pane that waited for
    /// output damage would keep its old bitmap through a divider drag.
    public override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { invalidateFrame() }
    }

    /// The gate value drives tests and window-state changes. Setting it
    /// coalesces any pending frame and starts or stops cursor animation.
    public var isRenderVisible: Bool {
        get { renderGate.isVisible }
        set {
            guard renderGate.isVisible != newValue else { return }
            renderGate.isVisible = newValue
            if let pacingDriver {
                _ = pacingDriver.setVisible(newValue)
            }
            gateDidChange()
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard renderGate.allowsDraw else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let cursorOnly = cursorOnlyRepaint
        cursorOnlyRepaint = false
        if cursorOnly {
            // A blink repaint touches one cell; a frame that arrived during it
            // still needs its own full pass.
            if renderGate.pending { needsDisplay = true }
        } else {
            renderGate.didDraw()
        }
        guard let source = frameSource, var frame = source.acquireFrame() else {
            if effectiveSurfaceColor.alpha >= 1 {
                context.setFillColor(renderer.cgColor(effectiveSurfaceColor))
                context.fill(bounds)
            }
            return
        }
        defer { source.releaseFrame() }

        imageCache.ingest(frame.images)
        let rawCursor = frame.cursor
        if let style = cursorStyleOverride, var cursor = frame.cursor, cursor.visible {
            // A block is the engine default, so a program that chose a bar or
            // underline keeps it unless Force style is on. Force style makes
            // the user's shape win; the mirror still reports the request.
            let programChoseShape = cursor.shape != .block
            if (cursorForceStyle || !programChoseShape), style.shape != cursor.shape {
                cursor.shape = style.shape
                frame.cursor = cursor
            }
        }
        if !isCursorFocused || !isWindowKey, var cursor = frame.cursor {
            // An unfocused pane or an inactive window shows a hollow block
            // whatever the program chose, and never blinks.
            cursor.shape = .hollowBlock
            cursor.blinking = false
            frame.cursor = cursor
        }
        if rawCursor != lastFrameCursor {
            cursorBlink.reset()
        }
        lastFrameCursor = rawCursor
        lastCursorCellRect = cursorCellRect(for: frame)
        let shouldBlink = blinkWanted(for: rawCursor)
        let showCursor = shouldBlink ? cursorBlink.isOn : true

        var plan = renderer.plan(frame, in: bounds, showCursor: showCursor)
        let surface = effectiveSurfaceColor
        // The layer already paints a translucent paper. Filling it again here
        // would composite the pane toward opaque; an opaque paper is cheap to
        // fill and keeps a standalone view correct without a layer.
        plan.background = surface.alpha < 1
            ? RGBAColor(red: surface.red, green: surface.green, blue: surface.blue, alpha: 0)
            : surface
        lastPlan = plan
        renderer.draw(
            plan,
            in: context,
            imageCache: imageCache,
            selections: selectionHighlightRects(for: frame, in: bounds)
        )
        drawFindHighlights(for: frame, in: context, bounds: bounds)
        drawHoverPreview(in: context)
        updateCursorAnimation()
    }

    /// Whether the receiving window is key. A view outside a window is not
    /// key, so a detached view never blinks or shows a focused fill.
    private var isWindowKey: Bool {
        windowIsKeyOverride ?? (window?.isKeyWindow == true)
    }

    /// Blink policy: focus and a key window gate it, then the program's
    /// explicit choice wins over the client setting.
    private func blinkWanted(for cursor: TerminalCursor?) -> Bool {
        guard !reduceMotion else { return false }
        guard isCursorFocused, isWindowKey, renderGate.allowsDraw,
              let cursor, cursor.visible
        else { return false }
        switch cursor.blinkOverride {
        case .blinking:
            return true
        case .steady:
            return false
        case nil:
            return cursor.blinking || cursorBlinkSpeed.isBlinking
        }
    }

    /// Reduce Motion drops every frame animation, and the cursor blink is the
    /// view's only recurring one.
    private var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func cursorCellRect(for frame: TerminalFrame) -> CGRect? {
        guard let cursor = frame.cursor, cursor.visible else { return nil }
        let resolved = frame.resolve()
        guard let row = resolved.cursorRow,
              cursor.column >= 0,
              cursor.column < frame.columns
        else { return nil }
        return renderer.metrics.cellRect(column: cursor.column, row: row, in: bounds)
    }

    /// Repaint only the cursor cell. A blink is one cell of change; the rest
    /// of the grid is unchanged and stays in the layer.
    private func invalidateCursorCell() {
        guard let rect = lastCursorCellRect else {
            invalidateFrame()
            return
        }
        cursorOnlyRepaint = true
        setNeedsDisplay(rect)
    }

    /// Restart the visible phase when the user types so the cursor is on
    /// while input arrives.
    public func noteInputActivity() {
        cursorBlink.reset()
        guard isCursorAnimationRunning else { return }
        scheduleCursorTimer()
        invalidateCursorCell()
    }

    /// Rectangles for the current find highlights, clipped to the viewport.
    /// Exposed so the geometry is testable without a display pass.
    public func findHighlightRects(
        for frame: TerminalFrame,
        in bounds: CGRect? = nil
    ) -> [PaintedRect] {
        let area = bounds ?? self.bounds
        guard frame.columns > 0, frame.rows > 0, !findHighlights.isEmpty else { return [] }
        let resolved = frame.resolve()
        var rects: [PaintedRect] = []
        for highlight in findHighlights {
            let visibleRow = highlight.row - resolved.firstSourceRow
            guard visibleRow >= 0, visibleRow < frame.rows else { continue }
            let column = max(0, highlight.column)
            let available = frame.columns - column
            guard available > 0, highlight.length > 0 else { continue }
            let length = min(highlight.length, available)
            let rect = renderer.metrics.cellRect(
                column: column,
                row: visibleRow,
                width: length,
                in: area
            )
            rects.append(
                PaintedRect(
                    rect: rect,
                    color: highlight.isCurrent
                        ? currentFindHighlightColor
                        : findHighlightColor
                )
            )
        }
        return rects
    }

    /// Rectangles for the current selection, clipped to the viewport. Rows are
    /// combined source rows so a selection stays on its text while output
    /// scrolls; a wide glyph is never split because the app resolves the
    /// column range before it reaches the view.
    public func selectionHighlightRects(
        for frame: TerminalFrame,
        in bounds: CGRect? = nil
    ) -> [PaintedRect] {
        let area = bounds ?? self.bounds
        guard frame.columns > 0, frame.rows > 0, !selectionHighlights.isEmpty else { return [] }
        let resolved = frame.resolve()
        var rects: [PaintedRect] = []
        for highlight in selectionHighlights {
            let visibleRow = highlight.row - resolved.firstSourceRow
            guard visibleRow >= 0, visibleRow < frame.rows else { continue }
            let column = max(0, highlight.column)
            let available = frame.columns - column
            guard available > 0, highlight.length > 0 else { continue }
            let length = min(highlight.length, available)
            rects.append(
                PaintedRect(
                    rect: renderer.metrics.cellRect(
                        column: column,
                        row: visibleRow,
                        width: length,
                        in: area
                    ),
                    color: selectionColor
                )
            )
        }
        return rects
    }

    /// The key window uses the emphasised selection fill; an inactive window
    /// uses the unemphasised one, as every macOS text view does.
    private var selectionColor: RGBAColor {
        isWindowKey ? renderer.palette.selection : renderer.palette.selectionInactive
    }

    private func drawFindHighlights(
        for frame: TerminalFrame,
        in context: CGContext,
        bounds: CGRect
    ) {
        let painted = findHighlightRects(for: frame, in: bounds)
        context.saveGState()
        defer { context.restoreGState() }
        if isFindActive, findStyle.dimAlpha > 0 {
            // The paper covers the whole grid, matches included, so no cell
            // stays at full contrast: a match reads as its outline instead of
            // as a bright patch cut out of the dim.
            let surface = effectiveSurfaceColor
            let dim = RGBAColor(
                red: surface.red,
                green: surface.green,
                blue: surface.blue,
                alpha: findStyle.dimAlpha
            )
            context.setFillColor(renderer.cgColor(dim))
            context.fill(bounds)
        }
        // A stroked rounded path: the border's corners are round and the
        // glyphs keep their own colour underneath the dim.
        context.setLineWidth(findStyle.borderWidth)
        for match in painted {
            context.addPath(findHighlightPath(match.rect))
            context.setStrokeColor(renderer.cgColor(match.color))
            context.strokePath()
        }
    }

    /// A match's rounded highlight. The radius never exceeds half the run's
    /// shorter side, so a one-cell match stays a pill rather than a circle.
    func findHighlightPath(_ rect: CGRect) -> CGPath {
        let radius = min(findStyle.cornerRadius, rect.width / 2, rect.height / 2)
        guard radius > 0 else { return CGPath(rect: rect, transform: nil) }
        return CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
    }

    /// A match is outlined in the pane header controls' rest grey, so find
    /// chrome and pane chrome read as one. The current match is a touch
    /// stronger so the arrows always have a visible target.
    private var findHighlightColor: RGBAColor {
        controlTint(alpha: findStyle.matchAlpha)
    }

    private var currentFindHighlightColor: RGBAColor {
        controlTint(alpha: findStyle.currentMatchAlpha)
    }

    /// The tertiary label is the grey a pane header control uses at rest. It is
    /// resolved for the view's appearance, so light, dark and Increase
    /// Contrast all match the header, and the style's alpha replaces the
    /// colour's own.
    private func controlTint(alpha: CGFloat) -> RGBAColor {
        var resolved = NSColor.tertiaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = NSColor.tertiaryLabelColor.usingColorSpace(.sRGB)
                ?? NSColor.tertiaryLabelColor
        }
        return RGBAColor(
            red: resolved.redComponent,
            green: resolved.greenComponent,
            blue: resolved.blueComponent,
            alpha: alpha
        )
    }

    private func tintedAccent(alpha: CGFloat) -> RGBAColor {
        let accent = renderer.palette.cursor
        return RGBAColor(
            red: accent.red,
            green: accent.green,
            blue: accent.blue,
            alpha: alpha
        )
    }

    /// Request one latest frame after damage. Coalesces with any pending
    /// AppKit display pass; the renderer never builds a frame queue.
    ///
    /// Once the view is in a window a paused display link drives presents. If
    /// it is idle the pacer draws now; while a burst is already in flight the
    /// latest state waits for the next tick. Damage that arrives before the
    /// link exists falls back to AppKit's own display pass.
    public func invalidateFrame() {
        renderGate.invalidate()
        if let pacingDriver {
            _ = pacingDriver.requestFrame()
        } else {
            scheduleDrawIfAllowed()
        }
    }

    /// Apply the theme selected for this appearance in Settings. The active
    /// palette resolves through `TerminalThemeSelection`, so a custom theme
    /// paints open panes as soon as it is chosen.
    public func apply(theme variant: TerminalThemeVariant) {
        apply(TerminalThemeSelection.palette(for: variant))
    }

    public func apply(_ palette: TerminalPalette) {
        guard renderer.palette != palette else { return }
        renderer.palette = palette
        applyBackgroundAppearance()
        invalidateFrame()
    }

    /// Replace the terminal font in one pass. Metrics change, so every row is
    /// invalidated; the next frame relayouts at the new cell size.
    public func apply(font: TerminalFont) {
        renderer.setFont(font)
        invalidateFrame()
    }

    /// Synchronized output holds intermediate frames until the program
    /// releases the hold, then draws the latest state exactly once.
    public func setSynchronizedOutput(_ held: Bool) {
        guard renderGate.isSynchronized != held else { return }
        renderGate.isSynchronized = held
        if let pacingDriver {
            _ = pacingDriver.setSynchronized(held)
        }
        gateDidChange()
    }

    /// Mark the whole system asleep. A sleeping view holds its pending frame
    /// but keeps the display link paused so no recurring frame reaches the GPU.
    /// The app calls this from its sleep/wake handling.
    public func setAsleep(_ asleep: Bool) {
        guard isAsleep != asleep else { return }
        isAsleep = asleep
        if let pacingDriver {
            _ = pacingDriver.setAsleep(asleep)
        }
        if asleep {
            stopCursorAnimation()
        } else {
            updateCursorAnimation()
        }
    }

    /// Advance the cursor phase. Exposed so a test can drive a frame without
    /// waiting on the run loop.
    @discardableResult
    public func advanceCursorBlink() -> Bool {
        guard isCursorAnimationRunning else { return false }
        cursorBlink.advance()
        scheduleCursorTimer()
        invalidateCursorCell()
        return true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        updateDisplayScale()
        if window != nil {
            installDisplayLinkIfNeeded()
        }
        updateOcclusionObservation()
        updateWindowKeyObservation()
        refreshVisibility()
        if window != nil {
            imageCache.startMemoryPressureMonitoring()
        }
    }

    /// Observe only the view's own window. A key change flips the hollow
    /// cursor and the selection fill, so those cells repaint at once.
    private func updateWindowKeyObservation() {
        let center = NotificationCenter.default
        if let observed = keyObservedWindow {
            center.removeObserver(
                self,
                name: NSWindow.didBecomeKeyNotification,
                object: observed
            )
            center.removeObserver(
                self,
                name: NSWindow.didResignKeyNotification,
                object: observed
            )
        }
        keyObservedWindow = window
        guard let window else { return }
        center.addObserver(
            self,
            selector: #selector(windowKeyStateChanged),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowKeyStateChanged),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
    }

    @objc private func windowKeyStateChanged(_ notification: Notification) {
        cursorBlink.reset()
        updateCursorAnimation()
        if selectionHighlights.isEmpty {
            invalidateCursorCell()
        } else {
            invalidateFrame()
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDisplayScale()
    }

    /// Cell edges round to the window's backing grid. A new scale re-measures
    /// the cells, so the host is asked to lay out and report the pane size.
    private func updateDisplayScale() {
        guard let scale = window?.backingScaleFactor else { return }
        guard renderer.setDisplayScale(scale) else { return }
        invalidateFrame()
        // The surface sits inside a container, so mark every host up to the
        // pane; only the pane re-measures and reports the new grid to the daemon.
        var host = superview
        while let view = host {
            view.needsLayout = true
            host = view.superview
        }
    }

    /// Install a substitute link. Tests and the pacing benchmark use this to
    /// drive the same state machine as production without a display.
    public func installDisplayLink(_ link: any TerminalDisplayLink) {
        displayLink?.invalidate()
        displayLink = link
        pacingDriver = TerminalPacingDriver(
            link: link,
            pacer: TerminalFramePacer(
                isVisible: renderGate.isVisible,
                isAsleep: isAsleep,
                isSynchronized: renderGate.isSynchronized
            )
        ) { [weak self] in
            self?.presentPacedFrame() ?? false
        }
    }

    /// The display-link tick. Exposed so a host that owns its own link can
    /// forward ticks instead of letting the view build one.
    @discardableResult
    public func displayLinkFired() -> TerminalFrameAction {
        guard let pacingDriver else { return .none }
        return pacingDriver.displayLinkFired()
    }

    private func installDisplayLinkIfNeeded() {
        guard pacingDriver == nil else { return }
        let link = ViewDisplayLink(view: self) { [weak self] in
            guard let self else { return }
            _ = self.displayLinkFired()
        }
        installDisplayLink(link)
    }

    /// Draw one frame synchronously for an idle echo. Returning false leaves
    /// the frame pending when there is no window to draw into yet.
    private func presentPacedFrame() -> Bool {
        guard renderGate.allowsDraw else { return false }
        needsDisplay = true
        displayIfNeeded()
        return !renderGate.pending
    }

    /// The system setting wins over the pane setting and any card tint: text
    /// keeps a solid background for legibility.
    private var reducesTransparency: Bool {
        reduceTransparencyOverride
            ?? NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// The theme paper or the pane's tint, with the pane's translucency
    /// applied. A surface colour keeps its own alpha, so a card can let the
    /// window material show through without changing the text colours.
    private var effectiveSurfaceColor: RGBAColor {
        var paper = resolvedSurfaceColor
        guard !reducesTransparency else {
            paper.alpha = 1
            return paper
        }
        paper.alpha *= min(max(backgroundAlpha, 0), 1)
        return paper
    }

    private func applyBackgroundAppearance() {
        let color = effectiveSurfaceColor
        layer?.backgroundColor = renderer.cgColor(color)
        layer?.isOpaque = color.alpha >= 1
        needsDisplay = true
    }

    @objc private func accessibilityDisplayOptionsChanged() {
        applyBackgroundAppearance()
        invalidateCursorCell()
        updateCursorAnimation()
    }

    @objc private func systemWillSleep() {
        setAsleep(true)
    }

    @objc private func systemDidWake() {
        setAsleep(false)
    }

    /// Counts AppKit's visibility callbacks in debug builds. The render gate
    /// depends on them, so a check can prove an ancestor hide and show reach
    /// this nested view without introducing a view subclass.
    #if DEBUG
        public private(set) var visibilityHideCount = 0
        public private(set) var visibilityUnhideCount = 0
    #endif

    public override func viewDidHide() {
        super.viewDidHide()
        #if DEBUG
            visibilityHideCount += 1
        #endif
        refreshVisibility()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        #if DEBUG
            visibilityUnhideCount += 1
        #endif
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
            if pacingDriver == nil {
                scheduleDrawIfAllowed()
            }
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

    /// A program that asked for mouse reporting owns the wheel: the event
    /// goes back up the responder chain so its wheel buttons reach the
    /// program. Otherwise the gesture moves the viewport through the pane's
    /// scroll model.
    public override func scrollWheel(with event: NSEvent) {
        guard !mouseReportingEnabled, scrollsHistory, let scrollLinesHandler else {
            super.scrollWheel(with: event)
            return
        }
        if event.phase.contains(.cancelled) {
            scrollLineRemainder = 0
            return
        }
        if event.phase.contains(.began) {
            // A new gesture never inherits a stale fraction.
            scrollLineRemainder = 0
        }
        let deltaY = Double(event.scrollingDeltaY)
        guard deltaY.isFinite else { return }
        let lines = event.hasPreciseScrollingDeltas
            ? deltaY / Double(max(1, renderer.metrics.cellHeight))
            : deltaY
        let accumulated = scrollLineRemainder + lines
        let whole = accumulated.rounded(.towardZero)
        scrollLineRemainder = accumulated - whole
        guard whole != 0 else { return }
        scrollLinesHandler(whole)
    }

    public override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        window?.invalidateCursorRects(for: self)
    }

    public override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        window?.invalidateCursorRects(for: self)
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        for region in installedCursorRegions() {
            addCursorRect(region.rect, cursor: region.cursor)
        }
    }

    /// `cursorRegions()` with every `TerminalCursorCover` frame and every
    /// visible subview cut out, so a toast or the find bar over the grid keeps
    /// its own pointer. AppKit does not clip a view's cursor rects to the
    /// views drawn above it, and the grid draws no subviews of its own: each
    /// one is chrome floating over the text.
    public func installedCursorRegions() -> [TerminalCursorRegion] {
        let covers = TerminalCursorCovers.frames(over: self)
            + subviews.filter { !$0.isHidden }.map(\.frame)
        return cursorRegions().flatMap { region in
            TerminalCursorCovers.subtract(covers, from: region.rect).map {
                TerminalCursorRegion(rect: $0, cursor: region.cursor)
            }
        }
    }

    /// The pointer over the grid: a hand over a Command-hovered link, an
    /// arrow while the program receives mouse reports, and the text I-beam
    /// otherwise.
    public func cursorRegions() -> [TerminalCursorRegion] {
        if let link = hoveredLink {
            return [TerminalCursorRegion(rect: linkRect(for: link), cursor: .pointingHand)]
        }
        return [
            TerminalCursorRegion(
                rect: bounds,
                cursor: mouseReportingEnabled ? .arrow : .iBeam
            )
        ]
    }

    private func linkRect(for link: TerminalLink) -> CGRect {
        let metrics = renderer.metrics
        let firstRow = max(0, min(link.row, link.endRow))
        let lastRow = max(firstRow, min(link.row, link.endRow))
        let firstColumn = max(0, min(link.column, link.endColumn))
        let lastColumn = max(firstColumn, max(link.column, link.endColumn))
        let rect = CGRect(
            x: bounds.minX + CGFloat(firstColumn) * metrics.cellWidth,
            y: metrics.rowMinY(firstRow, in: bounds),
            width: CGFloat(lastColumn - firstColumn + 1) * metrics.cellWidth,
            height: CGFloat(lastRow - firstRow + 1) * metrics.cellHeight
        )
        let clipped = rect.intersection(bounds)
        return clipped.isNull || clipped.isEmpty ? bounds : clipped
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

        let inset = TerminalTheme.hoverPreviewInset
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let attributes: [NSAttributedString.Key: Any] = [
            .font: TerminalTheme.hoverPreviewFont,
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
        TerminalTheme.hoverPreviewBackground.setFill()
        let path = NSBezierPath(
            roundedRect: rect,
            xRadius: TerminalTheme.hoverPreviewCornerRadius,
            yRadius: TerminalTheme.hoverPreviewCornerRadius
        )
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        (text as NSString).draw(in: rect.insetBy(dx: inset, dy: inset), withAttributes: attributes)
    }

    private func updateCursorAnimation() {
        let wanted = renderGate.allowsDraw && blinkWanted(for: lastFrameCursor)
        if wanted {
            startCursorAnimation()
        } else {
            stopCursorAnimation()
        }
    }

    private func startCursorAnimation() {
        guard cursorTimer == nil else { return }
        let periods = cursorBlinkPeriods?() ?? cursorBlinkSpeed.periods
        cursorBlink.onInterval = periods.on
        cursorBlink.offInterval = periods.off
        isCursorAnimationRunning = true
        scheduleCursorTimer()
    }

    /// One one-shot timer per phase, because the on and off periods differ.
    private func scheduleCursorTimer() {
        cursorTimer?.invalidate()
        guard isCursorAnimationRunning else { return }
        let interval = cursorBlink.phaseInterval
        let timer = Timer(
            timeInterval: interval,
            target: self,
            selector: #selector(cursorBlinkFired(_:)),
            userInfo: nil,
            repeats: false
        )
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        cursorTimer = timer
    }

    private func stopCursorAnimation() {
        cursorTimer?.invalidate()
        cursorTimer = nil
        isCursorAnimationRunning = false
        cursorBlink.reset()
    }

    @objc private func cursorBlinkFired(_ timer: Timer) {
        guard cursorTimer === timer else { return }
        advanceCursorBlink()
    }

    /// The system insertion-point periods, in milliseconds, with the
    /// terminal's fallback when the system reports zero.
    nonisolated public static func systemCursorBlinkPeriods() -> (on: TimeInterval, off: TimeInterval) {
        let defaults = UserDefaults.standard
        func period(_ key: String) -> TimeInterval {
            let milliseconds = defaults.double(forKey: key)
            return milliseconds > 0 ? milliseconds / 1000 : TerminalTheme.cursorBlinkFallback
        }
        return (
            period("NSTextInsertionPointBlinkPeriodOn"),
            period("NSTextInsertionPointBlinkPeriodOff")
        )
    }
}
