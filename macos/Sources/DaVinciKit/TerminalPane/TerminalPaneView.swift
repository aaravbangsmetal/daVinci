import AppKit
import CDavinci
import Foundation
import Input
import TerminalView
import Workspace

/// The pane surface: it owns the frame source, forwards committed text and
/// keys to the C client, and reports its measured size back to the daemon.
/// It also adapts the frame stream to the interaction models: local selection,
/// clipboard, incremental find and scrollback all resolve against stable row
/// identities from the mirror.
@MainActor
public final class TerminalPaneView: TerminalInputView, TerminalFrameSource, TerminalInputSink,
    TerminalMouseSelectionSink, TerminalMouseScrollSink, PasteSink,
    FindContentSource, NSMenuItemValidation {
    public let client: DavinciClient
    public let surface: TerminalView
    public private(set) var streamID: UInt64 = 0
    public private(set) var dirtyRows: [UInt32] = []
    public var onError: ((DavinciClientError) -> Void)?
    /// The split host sends one coalesced size for every pane. A pane inside
    /// that host must not also report its own layout size.
    public var automaticallyReportsViewSize = true
    /// Called when a click or programmatic focus makes this pane first
    /// responder, so the workspace can follow focus in its model.
    public var onFocus: (() -> Void)?
    /// True while the foreground program is producing output continuously.
    /// The header shows its spinner from this flag.
    public private(set) var isBusy = false
    /// Called when `isBusy` changes.
    var onBusyChange: (() -> Void)?

    /// Latest frame projected onto the interaction models. Row identities are
    /// the engine's, so a selection survives output arriving above it.
    public private(set) var content = TerminalFrameContent.empty
    public private(set) var contentVersion: UInt64 = 0

    private var retained = TerminalRetainedContent()
    private var selection = SelectionModel()
    private var scroll = ScrollModel(viewportLines: 0, totalLines: 0)
    private var lastSentScroll = 0
    private var findController: FindBarController?
    private var pendingFindRefresh = false
    private var lastSize: PaneViewSize?
    private var activity = PaneActivityState()
    private var activityIdleWork: DispatchWorkItem?
    /// The clock before which frames are not program output: a resize, a
    /// scroll or a font change reflows the grid without the program writing.
    private var activityMutedUntil: TimeInterval = 0

    public init(client: DavinciClient) {
        WorkspaceChrome.installDesignTokens()
        self.client = client
        self.surface = TerminalView(frame: .zero)
        super.init(frame: .zero, sink: nil, optionAsAlt: .none, contentView: surface)
        sink = self
        surface.frameSource = self
        surface.autoresizingMask = [.width, .height]
        surface.scrollLinesHandler = { [weak self] lines in
            self?.scrollTerminal(byLines: lines)
        }
        mouseGeometryProvider = { [weak self] in self?.mouseGeometry() }
        selectionSink = self
        scrollSink = self
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    /// Apply font and palette values from the settings file. The daemon is told
    /// the new view size after the cell metrics change.
    public func apply(
        fontFamily: String,
        fontSize: Double,
        weight: TerminalFontWeight,
        theme: TerminalThemeVariant
    ) {
        let family = fontFamily
        let size = CGFloat(min(72, max(8, fontSize)))
        surface.apply(font: TerminalFont(family: family, size: size, weight: weight))
        surface.apply(theme: theme)
        lastSize = nil
        muteActivity()
        layout()
    }

    public func apply(theme: TerminalThemeVariant) {
        surface.apply(theme: theme)
    }

    /// The fill the surface paints behind text, for the card around it.
    public var backgroundColor: NSColor {
        NSColor(cgColor: surface.renderer.palette.background.cgColor) ?? .textBackgroundColor
    }

    public func begin(streamID: UInt64) {
        self.streamID = streamID
        lastSize = measuredViewSize()
        resetActivity()
        resetInteraction()
        surface.invalidateFrame()
    }

    public func refresh() {
        surface.invalidateFrame()
    }

    public func measuredViewSize() -> PaneViewSize {
        let metrics = surface.renderer.metrics
        let scale = max(1, window?.backingScaleFactor ?? 2)
        let bounds = surface.bounds.isEmpty ? frame : surface.bounds
        let columns = max(2, min(2000, Int(bounds.width / metrics.cellWidth)))
        let rows = max(1, min(1000, Int(bounds.height / metrics.cellHeight)))
        return PaneViewSize(
            cols: columns,
            rows: rows,
            cellWidth: Int((metrics.cellWidth * scale).rounded(.up)),
            cellHeight: Int((metrics.cellHeight * scale).rounded(.up))
        )
    }

    public override func layout() {
        super.layout()
        reportMeasuredSizeIfNeeded()
    }

    /// A resize changes how many rows fit. Clamp the scroll position to the
    /// new viewport, then invalidate and report the size so a fresh frame
    /// arrives without waiting for output. A blank grid after a resize must
    /// never need a relaunch to recover. A frame change during a resize is a
    /// reflow, not program output.
    public override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        muteActivity()
        clampScrollAfterResize(height: newSize.height)
        surface.invalidateFrame()
        reportMeasuredSizeIfNeeded()
    }

    private func reportMeasuredSizeIfNeeded() {
        guard automaticallyReportsViewSize, streamID != 0 else { return }
        let size = measuredViewSize()
        guard size != lastSize else { return }
        lastSize = size
        do {
            try client.setViewSize(streamID: streamID, size: size)
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    /// The window this pane last focused itself in. Moving a pane between
    /// split views removes and re-adds it inside the same window; that must
    /// not make an old pane grab focus back from the pane the user split.
    private weak var focusedWindow: NSWindow?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window !== focusedWindow else { return }
        focusedWindow = window
        if window.firstResponder == nil || window.firstResponder === window {
            window.makeFirstResponder(self)
        }
    }

    // MARK: - Clipboard

    /// `terminal.copyOnSelect`: finishing a mouse selection also copies it.
    public var copiesOnSelect = false

    /// Edit > Copy. The selection text is computed from retained rows, so it
    /// stays exact across soft wraps and wide cells.
    @objc public func copy(_ sender: Any?) {
        guard let text = selectionText(), !text.isEmpty else { return }
        Clipboard.setString(text)
    }

    /// Edit > Paste. `Paste` chunks on grapheme boundaries; the daemon wraps
    /// the run in bracketed paste when the program enabled it.
    @objc public func paste(_ sender: Any?) {
        guard streamID != 0, let text = Clipboard.string(), !text.isEmpty else { return }
        jumpToBottomIfNeeded()
        let firstID = UInt32.random(in: 1...UInt32.max)
        Paste.send(text, to: self, startingAt: firstID)
    }

    @objc public override func selectAll(_ sender: Any?) {
        guard streamID != 0 else { return }
        selection.selectAll(in: retained.lines)
        updateSelectionHighlights()
    }

    @objc public func showFind(_ sender: Any?) {
        findBarIfNeeded()?.toggle()
    }

    /// Edit > Find > Find Next. A closed bar opens first, so the command works
    /// from the menu without a separate Find step.
    @objc public func findNext(_ sender: Any?) {
        guard let controller = findBarIfNeeded() else { return }
        if controller.isVisible {
            controller.nextMatch()
        } else {
            controller.show()
        }
    }

    @objc public func findPrevious(_ sender: Any?) {
        guard let controller = findBarIfNeeded() else { return }
        if controller.isVisible {
            controller.previousMatch()
        } else {
            controller.show()
        }
    }

    /// Edit > Find > Use Selection for Find.
    @objc public func useSelectionForFind(_ sender: Any?) {
        guard let text = selectionText(), !text.isEmpty,
              let controller = findBarIfNeeded()
        else { return }
        controller.show()
        controller.setQuery(text)
    }

    private func findBarIfNeeded() -> FindBarController? {
        guard streamID != 0 else { return nil }
        if findController == nil {
            let controller = FindBarController(host: surface, source: self)
            controller.onHighlightsChanged = { [weak self] session in
                self?.applyFind(session)
            }
            findController = controller
        }
        return findController
    }

    /// True when the selection has at least one character. The Edit menu uses
    /// it to decide whether Copy is available.
    public var hasSelection: Bool {
        !(selectionText()?.isEmpty ?? true)
    }

    /// View > Scroll to Top. The daemon clamps to the retained history, so the
    /// app never invents a scroll position.
    public func scrollToTop() {
        guard streamID != 0 else { return }
        scroll.update(
            viewportLines: viewportRows,
            totalLines: Self.scrollbackLineCeiling
        )
        scroll.jumpToTop()
        do {
            try client.scroll(streamID: streamID, kind: .top)
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
        lastSentScroll = Int(scroll.target.rounded())
    }

    /// View > Scroll to Bottom. Typing and new output also return here.
    public func scrollToBottom() {
        guard streamID != 0 else { return }
        do {
            try client.scroll(streamID: streamID, kind: .bottom)
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
        scroll.jumpToBottom()
        lastSentScroll = 0
    }

    /// View > Scroll Page Up and Scroll Page Down.
    public func scrollPage(up: Bool) {
        scrollTerminal(byLines: Double(viewportRows) * (up ? 1 : -1))
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)):
            return !(selectionText()?.isEmpty ?? true)
        case #selector(paste(_:)):
            return streamID != 0 && !(Clipboard.string()?.isEmpty ?? true)
        case #selector(selectAll(_:)):
            return streamID != 0 && !retained.lines.isEmpty
        case #selector(showFind(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)):
            return streamID != 0
        case #selector(useSelectionForFind(_:)):
            return streamID != 0 && !(selectionText()?.isEmpty ?? true)
        default:
            return true
        }
    }

    // MARK: - Selection

    public func beginSelection(at cell: TerminalMouseCell, clickCount: Int) {
        beginSelection(at: cell, clickCount: clickCount, modifiers: [])
    }

    public func beginSelection(
        at cell: TerminalMouseCell,
        clickCount: Int,
        modifiers: TerminalModifiers
    ) {
        guard let point = content.point(at: cell) else { return }
        var gestureModifiers: SelectionGestureModifiers = []
        if modifiers.contains(.shift) { gestureModifiers.insert(.shift) }
        if modifiers.contains(.option) { gestureModifiers.insert(.block) }
        selection.begin(
            at: point,
            clickCount: clickCount,
            modifiers: gestureModifiers,
            in: retained.lines
        )
        updateSelectionHighlights()
    }

    public func extendSelection(to cell: TerminalMouseCell) {
        guard let point = content.point(at: cell) else { return }
        selection.drag(to: point, in: retained.lines)
        updateSelectionHighlights()
    }

    public func endSelection(at cell: TerminalMouseCell) {
        if let point = content.point(at: cell) {
            selection.drag(to: point, in: retained.lines)
        }
        selection.endDrag()
        updateSelectionHighlights()
        if copiesOnSelect {
            copy(nil)
        }
    }

    private func selectionText() -> String? {
        selection.text(in: retained.lines)
    }

    private func updateSelectionHighlights() {
        let ranges = selection.ranges(in: retained.lines)
        let highlights = content.selectionHighlights(forRanges: ranges)
        if surface.selectionHighlights != highlights {
            surface.selectionHighlights = highlights
        }
    }

    // MARK: - Scrollback

    /// How far above the live bottom the viewport sits, in lines. Zero means
    /// the view follows live output.
    public var scrollbackDistance: Double { scroll.target }

    /// The scroll model's line ceiling. The mirror clamps every request to
    /// its real scrollback; the model needs a roomy upper bound so a wheel
    /// can cross history the mirror has not delivered as a frame yet. The
    /// grid never draws a scrollbar, so this is bookkeeping only.
    private static let scrollbackLineCeiling = 1_000_000

    /// The rows a wheel step counts against. A frame reports the live grid;
    /// before the first frame the measured view is the best estimate.
    private var viewportRows: Int {
        if content.viewportRows > 0 { return content.viewportRows }
        return measuredViewSize().rows
    }

    public func scrollTerminal(byLines lines: Double) {
        guard lines.isFinite, !mouse.alternateScreen else { return }
        scroll.update(
            viewportLines: viewportRows,
            totalLines: Self.scrollbackLineCeiling
        )
        scroll.scroll(byLines: lines)
        muteActivity()
        guard streamID != 0 else { return }
        applyScrollTarget()
    }

    /// The offset a resize keeps: a live view stays pinned to the bottom, a
    /// scrolled view keeps its top line, and the result never passes the
    /// content limit. Exposed so the resize contract is testable without a
    /// daemon.
    public static func resizedScrollOffset(
        target: Double,
        oldViewportRows: Int,
        newViewportRows: Int,
        maxOffset: Double
    ) -> Double {
        guard target.isFinite, maxOffset.isFinite else { return 0 }
        guard target > 0.000_001 else { return 0 }
        let oldRows = max(1, oldViewportRows)
        let newRows = max(1, newViewportRows)
        // The top line stays put, so a taller viewport hides fewer lines
        // below it and a shorter one hides more.
        let anchored = target + Double(oldRows - newRows)
        return min(max(0, anchored), max(0, maxOffset))
    }

    private func clampScrollAfterResize(height: CGFloat) {
        let metrics = surface.renderer.metrics
        let newRows = max(1, Int(height / max(1, metrics.cellHeight)))
        let oldRows = max(1, scroll.viewportLines)
        let ceiling = Self.scrollbackLineCeiling
        let resized = Self.resizedScrollOffset(
            target: scroll.target,
            oldViewportRows: oldRows,
            newViewportRows: newRows,
            maxOffset: Double(max(0, ceiling - newRows))
        )
        scroll.reset(viewportLines: newRows, totalLines: ceiling)
        scroll.scroll(toOffset: resized)
        // The mirror keeps its own position across a resize; from here the
        // next wheel step is measured from the same anchored row.
        lastSentScroll = Int(resized.rounded())
    }

    private func applyScrollTarget() {
        let desired = Int(scroll.target.rounded())
        guard desired != lastSentScroll else { return }
        let delta = desired - lastSentScroll
        let direction: TerminalScrollKind = delta > 0 ? .up : .down
        do {
            try client.scroll(
                streamID: streamID,
                kind: direction,
                value: Int32(clamping: abs(delta))
            )
            lastSentScroll = desired
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }

    private func jumpToBottomIfNeeded() {
        guard streamID != 0, !scroll.isAtBottom else { return }
        muteActivity()
        do {
            try client.scroll(streamID: streamID, kind: .bottom)
            scroll.jumpToBottom()
            lastSentScroll = 0
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }

    // MARK: - Find

    public var findContentVersion: UInt64 { contentVersion }

    public func findContentLines() -> [FindLine] {
        retained.lines.map(FindLine.init(line:))
    }

    private func applyFind(_ session: FindSession) {
        let highlights = content.findHighlights(for: session)
        if surface.findHighlights != highlights {
            surface.findHighlights = highlights
        }
    }

    private func scheduleFindRefresh() {
        guard findController?.isVisible == true, !pendingFindRefresh else { return }
        pendingFindRefresh = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingFindRefresh = false
            self.findController?.contentDidChange()
        }
    }

    // MARK: - PasteSink

    public func sendPaste(_ chunk: PasteChunk) {
        guard streamID != 0 else { return }
        surface.noteInputActivity()
        do {
            try client.sendPaste(
                streamID: streamID,
                pasteID: chunk.id,
                text: chunk.text,
                isLast: chunk.isLast
            )
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }

    // MARK: - TerminalFrameSource

    public func acquireFrame() -> TerminalFrame? {
        guard streamID != 0,
              let acquired = client.acquireTerminalFrame(streamID: streamID)
        else { return nil }
        dirtyRows = acquired.1
        apply(frame: acquired.0)
        return acquired.0
    }

    public func releaseFrame() {}

    private func apply(frame: TerminalFrame) {
        let next = TerminalFrameContent(frame: frame)
        mouse.alternateScreen = frame.screen == .alternate
        surface.scrollsHistory = frame.screen != .alternate
        surface.mouseReportingEnabled = mouse.tracking.reportsButtons
        guard next != content else { return }
        content = next
        noteOutputActivity()
        if retained.merge(next.lines) {
            contentVersion &+= 1
        }
        scroll.update(
            viewportLines: max(1, next.viewportRows),
            totalLines: Self.scrollbackLineCeiling
        )
        updateSelectionHighlights()
        scheduleFindRefresh()
    }

    private func resetInteraction() {
        content = .empty
        contentVersion &+= 1
        retained.removeAll()
        selection.clear()
        scroll = ScrollModel(viewportLines: 0, totalLines: 0)
        lastSentScroll = 0
        surface.selectionHighlights = []
        surface.findHighlights = []
        surface.scrollsHistory = true
        findController?.hide()
    }

    private func mouseGeometry() -> TerminalMouseGeometry? {
        let bounds = surface.bounds
        guard !bounds.isEmpty else { return nil }
        let metrics = surface.renderer.metrics
        let columns = content.columns > 0
            ? content.columns
            : max(1, Int(bounds.width / metrics.cellWidth))
        let rows = content.viewportRows > 0
            ? content.viewportRows
            : max(1, Int(bounds.height / metrics.cellHeight))
        return TerminalMouseGeometry(
            bounds: bounds,
            columns: columns,
            rows: rows,
            cellWidth: metrics.cellWidth,
            cellHeight: metrics.cellHeight
        )
    }

    // MARK: - Activity

    /// A frame can change because the program wrote, or because the grid
    /// reflowed under a resize, scroll or font change. Only the first is
    /// program activity; the others mute the signal briefly.
    private func muteActivity() {
        activityMutedUntil = Self.activityClock() + PaneActivityState.muteInterval
    }

    private func noteOutputActivity() {
        let now = Self.activityClock()
        guard now >= activityMutedUntil else { return }
        if activity.noteOutput(at: now) {
            publishActivity()
        }
        if activity.isBusy {
            scheduleActivityIdleCheck()
        }
    }

    private func scheduleActivityIdleCheck() {
        activityIdleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.activityIdleWork = nil
                if self.activity.idleTick() {
                    self.publishActivity()
                }
            }
        }
        activityIdleWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + PaneActivityState.idleInterval,
            execute: work
        )
    }

    private func publishActivity() {
        guard isBusy != activity.isBusy else { return }
        isBusy = activity.isBusy
        if !isBusy {
            activityIdleWork?.cancel()
            activityIdleWork = nil
        }
        onBusyChange?()
    }

    private func resetActivity() {
        activityIdleWork?.cancel()
        activityIdleWork = nil
        activityMutedUntil = 0
        if activity.reset() {
            publishActivity()
        }
    }

    private static func activityClock() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: - TerminalInputSink

    public func send(_ event: TerminalInputEvent) {
        guard streamID != 0 else { return }
        surface.noteInputActivity()
        jumpToBottomIfNeeded()
        do {
            switch event {
            case .text(let text):
                try client.sendText(streamID: streamID, text: text)
            case .key(let key):
                try client.sendKey(streamID: streamID, event: key)
            }
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }
}

extension TerminalPaneView: WorkspacePaneFocusable {
    public func workspacePaneFocusChanged(_ focused: Bool) {
        surface.isCursorFocused = focused
    }

    /// The card draws the paper for the whole card; the grid stays clear so
    /// the header and the cells read as one surface. Text, ANSI, cursor and
    /// selection colours do not change.
    public func workspacePanePaperChanged(_ paper: NSColor, bodyAlpha: CGFloat) {
        if surface.surfaceColor != paper {
            surface.surfaceColor = paper
        }
        if surface.backgroundAlpha != bodyAlpha {
            surface.backgroundAlpha = bodyAlpha
        }
    }
}

/// Debounces terminal output frames into a busy flag. One frame, such as a
/// shell prompt, never counts; the pane reads busy once output has continued
/// for `sustainInterval`, and idle after `idleInterval` without a frame. Times
/// are monotonic uptime seconds; the view schedules the idle tick.
struct PaneActivityState {
    /// How long output must keep arriving before the pane reads busy.
    static let sustainInterval: TimeInterval = 0.25
    /// How long after the last frame the program reads idle.
    static let idleInterval: TimeInterval = 0.4
    /// How long a resize, scroll or font change keeps frames from counting as
    /// program output.
    static let muteInterval: TimeInterval = 0.3

    private(set) var isBusy = false
    private var candidateStart: TimeInterval?
    private var lastOutput: TimeInterval?

    /// Records one output frame. Returns true when busy begins.
    mutating func noteOutput(at time: TimeInterval) -> Bool {
        defer { lastOutput = time }
        guard !isBusy else { return false }
        if let start = candidateStart, let last = lastOutput,
           time - last <= Self.idleInterval
        {
            guard time - start >= Self.sustainInterval else { return false }
            isBusy = true
            candidateStart = nil
            return true
        }
        candidateStart = time
        return false
    }

    /// Records that the idle interval passed. Returns true when busy ends.
    mutating func idleTick() -> Bool {
        guard isBusy else { return false }
        isBusy = false
        candidateStart = nil
        lastOutput = nil
        return true
    }

    mutating func reset() -> Bool {
        candidateStart = nil
        lastOutput = nil
        guard isBusy else { return false }
        isBusy = false
        return true
    }
}

extension WorkspaceChrome {
    /// Workspace cannot import the tokens, so the app hands them over before
    /// the first pane card is built. A pane exists before its workspace, so
    /// the pane is where that happens; repeat calls are cheap and idempotent.
    @MainActor static func installDesignTokens() {
        guard !installed else { return }
        installed = true
        let tokens = DesignTokens.self
        current = WorkspaceChrome(
            headerFont: tokens.Font.paneTitle,
            subtitleFont: tokens.Font.body,
            titleToPath: tokens.Space.titleToPath,
            textGap: tokens.Space.s,
            titleMark: tokens.Space.paneTitleMark,
            headerControls: tokens.Space.headerControls,
            controlSize: tokens.Height.paneControl,
            symbolPointSize: tokens.Icon.paneControl,
            headerControlRadius: tokens.Radius.control,
            windowButtonGap: tokens.Space.windowButtonClearance,
            paneInset: tokens.Space.paneInset,
            paneGap: tokens.Space.paneGap,
            paneRadius: tokens.Radius.pane,
            paneHeaderHeight: tokens.Height.paneHeader,
            panePadding: tokens.Space.panePadding,
            paneContentGap: tokens.Space.paneContentGap,
            focusDim: tokens.Focus.inactiveDim,
            focusDuration: tokens.Motion.focus.duration,
            structuralDuration: tokens.Motion.structural.duration,
            focusVeil: tokens.Focus.veil,
            panePaper: tokens.Surface.pane,
            focusedPaper: tokens.Surface.paneFocused,
            paneTintAlpha: tokens.Surface.paneGlassTint,
            makePaneSurface: { content, radius, tint in
                GlassSurface.makePane(content: content, cornerRadius: radius, tint: tint)
            },
            headerControlHover: tokens.Fill.headerControlHover,
            headerControlPressed: tokens.Fill.headerControlPressed,
            applyEdge: { view, shows in tokens.applyPaneEdge(to: view, showsEdge: shows) }
        )
    }

    @MainActor private static var installed = false
}
