import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// The borderless click-through panel above every app and space. It never
/// becomes key and is excluded from screen capture.
final class CompanionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Draws the companion pointer, its glass capsules, marks and the click
/// ripple. Every point and rect is in global AppKit screen coordinates.
@MainActor
public final class CompanionOverlay: NSObject, Companion {
    public static let shared = CompanionOverlay()

    public let panel: NSPanel
    public var settings: AskDisplaySettings {
        didSet { settingsChanged() }
    }
    /// Tests can provide the system's Reduce Motion state.
    public var reduceMotionProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    /// Tests can provide the system's Increase Contrast state.
    public var increaseContrastProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
    /// The target window rect marks are clipped to, in screen coordinates.
    public var markClipRect: CGRect? {
        didSet { updateMarkMask() }
    }

    private let rootView = NSView()
    private let marksContainer = NSView()
    private let rippleContainer = NSView()
    private let pointerImageView = NSImageView()
    private let marksMaskLayer = CALayer()
    private let markFadeOverride: TimeInterval?

    private(set) var stepList: AskStepList?
    private var labelGlass: NSView?
    private var labelText: NSTextField?
    private var labelSize: CGSize = .zero
    private var bubbleGlass: NSView?
    private var bubbleText: NSTextField?
    private var bubbleSize: CGSize = .zero
    private var bubbleTask: Task<Void, Never>?

    private var pointerPoint: CGPoint = .zero
    private var moveGeneration = 0

    private var marksOrder: [String] = []
    private var marksByID: [String: (mark: CompanionMark, pinned: Bool)] = [:]
    private var markVisuals: [String: MarkVisual] = [:]
    private var markFadeTasks: [String: Task<Void, Never>] = [:]

    private var rippleLayers: [CAShapeLayer] = []
    private var settingsObserver: UUID?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    nonisolated(unsafe) private var accessibilityObserver: NSObjectProtocol?
    nonisolated(unsafe) private var appearanceObservation: NSKeyValueObservation?

    public init(
        settings: AskDisplaySettings = AskDisplaySettings(),
        markFade: TimeInterval? = nil
    ) {
        self.settings = settings
        self.markFadeOverride = markFade
        let panel = CompanionPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        super.init()
        configurePanel()
        configureViews()
        observeEnvironment()
        updatePanelFrame()
    }

    private func observeEnvironment() {
        appearanceObservation = NSApplication.shared.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.environmentChanged()
            }
        }
        accessibilityObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.environmentChanged()
            }
        }
    }

    private func environmentChanged() {
        applyPointerColor()
        rerenderMarks()
        updateMarkMask()
        layoutOverlay()
    }

    /// Start following the person's config and screen changes. Called once at
    /// launch; tests pass settings directly instead.
    public func start() {
        guard settingsObserver == nil else { return }
        settingsObserver = AskSettingsStore.shared.observe { [weak self] next in
            self?.settings = next
        }
        AskSettingsStore.shared.start()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updatePanelFrame()
                }
            }
        }
    }

    // MARK: Panel

    private func configurePanel() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.title = "Ask Companion"
        panel.acceptsMouseMovedEvents = false
    }

    private func configureViews() {
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        rootView.autoresizingMask = [.width, .height]
        panel.contentView = rootView

        marksContainer.wantsLayer = true
        marksContainer.frame = rootView.bounds
        marksContainer.autoresizingMask = [.width, .height]
        marksContainer.layer?.masksToBounds = true
        rootView.addSubview(marksContainer)

        rippleContainer.wantsLayer = true
        rippleContainer.frame = rootView.bounds
        rippleContainer.autoresizingMask = [.width, .height]
        rootView.addSubview(rippleContainer)

        pointerImageView.image = NSImage(
            systemSymbolName: "cursorarrow",
            accessibilityDescription: "Ask pointer"
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: DesignTokens.Companion.pointerSize, weight: .regular)
        )
        pointerImageView.imageScaling = .scaleNone
        pointerImageView.wantsLayer = true
        pointerImageView.frame = NSRect(
            x: 0,
            y: 0,
            width: DesignTokens.Companion.pointerSize,
            height: DesignTokens.Companion.pointerSize
        )
        pointerImageView.isHidden = true
        pointerImageView.setAccessibilityLabel("Ask pointer")
        if let layer = pointerImageView.layer {
            layer.shadowOpacity = DesignTokens.Companion.pointerShadowOpacity
            layer.shadowRadius = DesignTokens.Companion.pointerShadowRadius
            layer.shadowOffset = DesignTokens.Companion.pointerShadowOffset
        }
        rootView.addSubview(pointerImageView)
        applyPointerColor()
    }

    private func updatePanelFrame() {
        let screens = NSScreen.screens
        var union = screens.first?.frame ?? .zero
        for screen in screens.dropFirst() {
            union = union.union(screen.frame)
        }
        if panel.frame != union {
            panel.setFrame(union, display: false)
            rootView.frame = CGRect(origin: .zero, size: union.size)
            marksContainer.frame = rootView.bounds
            rippleContainer.frame = rootView.bounds
        }
        layoutOverlay()
        rerenderMarks()
    }

    /// Order the panel in front of normal and floating windows without
    /// activating the app or taking a click.
    public func show() {
        updatePanelFrame()
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    // MARK: Settings

    private func settingsChanged() {
        applyPointerColor()
        rerenderMarks()
        layoutOverlay()
    }

    private func applyPointerColor() {
        let name = SurfaceColorPalette.configured(settings.companionColor)
        pointerImageView.contentTintColor = SurfaceColorPalette.color(named: name)
        guard let layer = pointerImageView.layer else { return }
        var shadow = NSColor.shadowColor.cgColor
        rootView.effectiveAppearance.performAsCurrentDrawingAppearance {
            shadow = DesignTokens.Companion.pointerShadowColor.cgColor
        }
        layer.shadowColor = shadow
    }

    private func effectiveColorName(_ explicit: String?) -> String? {
        if let explicit, !explicit.isEmpty { return explicit }
        return SurfaceColorPalette.configured(settings.companionColor)
    }

    private func cgColor(_ name: String?) -> CGColor {
        let color = SurfaceColorPalette.color(named: name)
        var result = NSColor.controlAccentColor.cgColor
        rootView.effectiveAppearance.performAsCurrentDrawingAppearance {
            result = color.cgColor
        }
        return result
    }

    private var markLineWidth: CGFloat {
        increaseContrastProvider()
            ? DesignTokens.Companion.markLineWidthIncreaseContrast
            : DesignTokens.Companion.markLineWidth
    }

    // MARK: Geometry

    private var panelOrigin: CGPoint { panel.frame.origin }

    private func localPoint(_ screenPoint: CGPoint) -> CGPoint {
        CGPoint(x: screenPoint.x - panelOrigin.x, y: screenPoint.y - panelOrigin.y)
    }

    private func localRect(_ screenRect: CGRect) -> CGRect {
        screenRect.offsetBy(dx: -panelOrigin.x, dy: -panelOrigin.y)
    }

    private func capsuleSize(
        text: String,
        font: NSFont,
        maxWidth: CGFloat,
        singleLine: Bool
    ) -> CGSize {
        let padX = DesignTokens.Companion.capsulePaddingX
        let padY = DesignTokens.Companion.capsulePaddingY
        let contentWidth = max(1, maxWidth - 2 * padX)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = singleLine ? .byTruncatingTail : .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
        let naturalWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let width: CGFloat
        let height: CGFloat
        if singleLine {
            width = min(
                maxWidth,
                max(
                    DesignTokens.Companion.capsuleHeight,
                    naturalWidth + 2 * padX + DesignTokens.Space.xs
                )
            )
            let line = ceil((text as NSString).size(withAttributes: [.font: font]).height)
            height = max(DesignTokens.Companion.capsuleHeight, line + 2 * padY)
        } else {
            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attributes,
                context: nil
            )
            width = min(
                maxWidth,
                max(
                    DesignTokens.Companion.capsuleHeight,
                    ceil(bounds.width) + 2 * padX + DesignTokens.Space.xs
                )
            )
            height = max(DesignTokens.Companion.capsuleHeight, ceil(bounds.height) + 2 * padY)
        }
        return CGSize(width: width, height: height)
    }

    private struct CapsuleParts {
        let glass: NSView
        let label: NSTextField
        let content: NSView
        let size: CGSize
    }

    private func makeCapsule(
        text: String,
        font: NSFont,
        maxWidth: CGFloat,
        singleLine: Bool
    ) -> CapsuleParts {
        let size = capsuleSize(text: text, font: font, maxWidth: maxWidth, singleLine: singleLine)
        let content = NSView(frame: CGRect(origin: .zero, size: size))
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = DesignTokens.Text.primary
        label.backgroundColor = .clear
        label.isBordered = false
        label.drawsBackground = false
        label.lineBreakMode = singleLine ? .byTruncatingTail : .byWordWrapping
        label.maximumNumberOfLines = singleLine ? 1 : 0
        label.usesSingleLineMode = singleLine
        label.cell?.wraps = !singleLine
        label.cell?.truncatesLastVisibleLine = singleLine
        label.frame = CGRect(
            x: DesignTokens.Companion.capsulePaddingX,
            y: DesignTokens.Companion.capsulePaddingY,
            width: size.width - 2 * DesignTokens.Companion.capsulePaddingX,
            height: size.height - 2 * DesignTokens.Companion.capsulePaddingY
        )
        label.autoresizingMask = [.width, .height]
        content.addSubview(label)
        let glass = GlassSurface.makePanel(
            content: content,
            cornerRadius: DesignTokens.Radius.capsule(height: DesignTokens.Companion.capsuleHeight),
            style: .regular
        )
        glass.frame = CGRect(origin: .zero, size: size)
        glass.setAccessibilityLabel(text)
        return CapsuleParts(glass: glass, label: label, content: content, size: size)
    }

    private func resizeCapsule(
        _ parts: CapsuleParts,
        text: String,
        font: NSFont,
        maxWidth: CGFloat,
        singleLine: Bool
    ) -> CGSize {
        let size = capsuleSize(text: text, font: font, maxWidth: maxWidth, singleLine: singleLine)
        parts.label.stringValue = text
        parts.label.frame = CGRect(
            x: DesignTokens.Companion.capsulePaddingX,
            y: DesignTokens.Companion.capsulePaddingY,
            width: size.width - 2 * DesignTokens.Companion.capsulePaddingX,
            height: size.height - 2 * DesignTokens.Companion.capsulePaddingY
        )
        parts.glass.frame = CGRect(origin: parts.glass.frame.origin, size: size)
        parts.glass.setAccessibilityLabel(text)
        return size
    }

    private func clampedOrigin(
        size: CGSize,
        preferred: CGPoint,
        in bounds: CGRect
    ) -> CGPoint {
        let margin = DesignTokens.Space.m
        let maxX = max(margin, bounds.maxX - size.width - margin)
        let maxY = max(margin, bounds.maxY - size.height - margin)
        return CGPoint(
            x: min(max(margin, preferred.x), maxX),
            y: min(max(margin, preferred.y), maxY)
        )
    }

    private func layoutOverlay() {
        let local = localPoint(pointerPoint)
        let pointerSize = DesignTokens.Companion.pointerSize
        pointerImageView.frame = CGRect(
            x: local.x,
            y: local.y - pointerSize + DesignTokens.Companion.pointerTipInset,
            width: pointerSize,
            height: pointerSize
        )
        let bounds = rootView.bounds
        let gap = DesignTokens.Companion.pointerToCapsule
        if let labelGlass, labelText != nil {
            let size = labelSize
            let preferred = CGPoint(
                x: local.x + pointerSize * 0.5 + gap,
                y: local.y - size.height / 2
            )
            labelGlass.frame = CGRect(
                origin: clampedOrigin(size: size, preferred: preferred, in: bounds),
                size: size
            )
        }
        if let bubbleGlass, bubbleText != nil {
            let size = bubbleSize
            let preferred = CGPoint(
                x: local.x + pointerSize * 0.5 + gap,
                y: local.y - pointerSize - gap - size.height
            )
            bubbleGlass.frame = CGRect(
                origin: clampedOrigin(size: size, preferred: preferred, in: bounds),
                size: size
            )
        }
        if let stepList {
            let point = pointerImageView.isHidden ? NSEvent.mouseLocation : pointerPoint
            let display = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
            var anchor = pointerImageView.isHidden
                ? CGRect(origin: localPoint(point), size: pointerImageView.frame.size)
                : pointerImageView.frame
            if let labelGlass, !labelGlass.isHidden { anchor = anchor.union(labelGlass.frame) }
            if let bubbleGlass, !bubbleGlass.isHidden { anchor = anchor.union(bubbleGlass.frame) }
            stepList.place(beside: anchor, in: display.map { localRect($0.visibleFrame) } ?? bounds)
        }
    }

    func setSteps(_ steps: [AskStepLine]) {
        guard !steps.isEmpty else {
            stepList?.surface.removeFromSuperview()
            stepList = nil
            return
        }
        let list = stepList ?? AskStepList()
        if stepList == nil {
            rootView.addSubview(list.surface)
            stepList = list
        }
        list.update(steps)
        if panel.isVisible {
            layoutOverlay()
        } else {
            show()
        }
    }

    // MARK: Pointer movement

    /// Flight duration for a move: 250–400 ms by distance, halved by Fast and
    /// zero with Reduce Motion or Off.
    public static func flightDuration(
        from: CGPoint,
        to: CGPoint,
        speed: CompanionSpeed,
        reduceMotion: Bool
    ) -> TimeInterval {
        if reduceMotion || speed == .off { return 0 }
        let distance = hypot(to.x - from.x, to.y - from.y)
        let ratio = min(1, max(0, distance / DesignTokens.Companion.flightDistance))
        var duration = DesignTokens.Companion.flightMin
            + (DesignTokens.Companion.flightMax - DesignTokens.Companion.flightMin) * ratio
        if speed == .fast {
            duration *= DesignTokens.Companion.flightFastFactor
        }
        return duration
    }

    private static func arcPoint(from: CGPoint, to: CGPoint, t: Double) -> CGPoint {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let distance = hypot(dx, dy)
        let baseX = from.x + dx * t
        let baseY = from.y + dy * t
        guard distance > 1 else { return CGPoint(x: baseX, y: baseY) }
        let height = DesignTokens.Companion.flightArc
            * min(1, distance / DesignTokens.Companion.flightDistance) * sin(.pi * t)
        let nx = -dy / distance
        let ny = dx / distance
        return CGPoint(x: baseX + nx * height, y: baseY + ny * height)
    }

    public func move(to point: CGPoint, label: String) async {
        show()
        pointerImageView.isHidden = false
        showLabel(label)
        moveGeneration &+= 1
        let generation = moveGeneration
        let from = pointerPoint
        let reduce = reduceMotionProvider()
        let duration = Self.flightDuration(
            from: from,
            to: point,
            speed: settings.companionSpeed,
            reduceMotion: reduce
        )
        guard duration > 0 else {
            pointerPoint = point
            layoutOverlay()
            return
        }
        let steps = max(1, Int((duration / DesignTokens.Companion.flightInterval).rounded()))
        let interval = duration / Double(steps)
        for step in 1...steps {
            if Task.isCancelled || generation != moveGeneration { return }
            let t = Double(step) / Double(steps)
            let eased = t * t * (3 - 2 * t)
            pointerPoint = Self.arcPoint(from: from, to: point, t: eased)
            layoutOverlay()
            if step < steps {
                do {
                    try await Task.sleep(for: .milliseconds(max(1, Int(interval * 1000))))
                } catch {
                    return
                }
            }
        }
        if generation == moveGeneration {
            pointerPoint = point
            layoutOverlay()
        }
    }

    /// DaVinci actions stay inside the app: no flight, just the focus
    /// highlight on the target pane and the step label beside it.
    public func focusPane(_ rect: CGRect, label: String) {
        show()
        let id = "pane-focus"
        marksByID[id] = (
            mark: CompanionMark(
                id: id,
                kind: .highlight,
                rect: rect,
                label: label,
                colorName: effectiveColorName(nil)
            ),
            pinned: false
        )
        if !marksOrder.contains(id) { marksOrder.append(id) }
        renderMark(id: id)
        scheduleFade(id: id)
    }

    /// The step label capsule beside the pointer.
    public func showLabel(_ text: String) {
        guard !text.isEmpty else { return }
        let font = DesignTokens.Font.callout
        if let existing = labelCapsule {
            labelSize = resizeCapsule(
                existing,
                text: text,
                font: font,
                maxWidth: DesignTokens.Companion.capsuleMaxWidth,
                singleLine: true
            )
        } else {
            let parts = makeCapsule(
                text: text,
                font: font,
                maxWidth: DesignTokens.Companion.capsuleMaxWidth,
                singleLine: true
            )
            rootView.addSubview(parts.glass)
            labelCapsule = parts
            labelGlass = parts.glass
            labelText = parts.label
            labelSize = parts.size
        }
        layoutOverlay()
    }

    private var labelCapsule: CapsuleParts?
    private var bubbleCapsule: CapsuleParts?

    // MARK: Bubble

    /// Seconds a bubble with `wordCount` words stays before it fades, using
    /// the tokens and the configured dwell.
    public func bubbleHoldDuration(wordCount: Int) -> TimeInterval {
        DesignTokens.Companion.bubbleBase
            + DesignTokens.Companion.bubblePerWord * Double(max(0, wordCount))
            + max(0, settings.bubbleDwell)
    }

    public var visibleBubbleText: String? {
        bubbleGlass == nil || bubbleGlass?.isHidden == true ? nil : bubbleText?.stringValue
    }

    public var isBubbleVisible: Bool {
        bubbleGlass != nil && bubbleGlass?.isHidden == false
    }

    /// Show a line in the glass bubble beside the pointer. `say` uses the
    /// token-derived hold; a transcript can pass its own.
    public func showBubble(_ text: String, hold: TimeInterval? = nil) {
        guard !text.isEmpty else { return }
        show()
        pointerImageView.isHidden = false
        bubbleTask?.cancel()
        let font = DesignTokens.Font.callout
        let tokens = Self.words(in: text)
        let reduce = reduceMotionProvider()
        let initial = reduce ? text : (tokens.first ?? text)
        if let existing = bubbleCapsule {
            bubbleSize = resizeCapsule(
                existing,
                text: initial,
                font: font,
                maxWidth: DesignTokens.Companion.bubbleMaxWidth,
                singleLine: false
            )
            existing.glass.isHidden = false
            existing.glass.alphaValue = 1
        } else {
            let parts = makeCapsule(
                text: initial,
                font: font,
                maxWidth: DesignTokens.Companion.bubbleMaxWidth,
                singleLine: false
            )
            rootView.addSubview(parts.glass)
            bubbleCapsule = parts
            bubbleGlass = parts.glass
            bubbleText = parts.label
            bubbleSize = parts.size
        }
        layoutOverlay()
        let total = hold ?? bubbleHoldDuration(wordCount: tokens.count)
        bubbleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !reduce, tokens.count > 1 {
                for count in 2...tokens.count {
                    do {
                        try await Task.sleep(for: .seconds(DesignTokens.Companion.bubbleWordInterval))
                    } catch {
                        return
                    }
                    if Task.isCancelled { return }
                    guard let parts = self.bubbleCapsule else { return }
                    let partial = tokens.prefix(count).joined()
                    self.bubbleSize = self.resizeCapsule(
                        parts,
                        text: partial + (count == tokens.count ? "" : " "),
                        font: font,
                        maxWidth: DesignTokens.Companion.bubbleMaxWidth,
                        singleLine: false
                    )
                    if count == tokens.count {
                        self.bubbleSize = self.resizeCapsule(
                            parts,
                            text: partial,
                            font: font,
                            maxWidth: DesignTokens.Companion.bubbleMaxWidth,
                            singleLine: false
                        )
                    }
                    self.layoutOverlay()
                }
            }
            do {
                try await Task.sleep(for: .seconds(max(0, total)))
            } catch {
                return
            }
            if Task.isCancelled { return }
            await self.fadeOutBubble()
        }
    }

    private static func words(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character.isWhitespace {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        // The last token may end in whitespace; keep it attached to its word.
        if result.count > 1, result.last?.allSatisfy({ $0.isWhitespace }) == true {
            let whitespace = result.removeLast()
            result[result.count - 1] += whitespace
        }
        return result
    }

    private func fadeOutBubble() async {
        guard let glass = bubbleGlass, !glass.isHidden else { return }
        let reduce = reduceMotionProvider()
        if reduce {
            glass.alphaValue = 0
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = DesignTokens.Motion.overlay.duration
                glass.animator().alphaValue = 0
            }, completionHandler: nil)
            try? await Task.sleep(for: .seconds(DesignTokens.Motion.overlay.duration))
        }
        glass.isHidden = true
        glass.alphaValue = 1
    }

    public func hideBubble() {
        bubbleTask?.cancel()
        bubbleTask = nil
        bubbleGlass?.isHidden = true
    }

    // MARK: Marks

    private final class MarkVisual {
        var layers: [CALayer] = []
        var labels: [NSView] = []
    }

    public func mark(_ mark: CompanionMark) {
        setMark(mark, pinned: false)
    }

    /// Draw or update a mark. Pinned marks stay until `clear`; the rest fade
    /// after `Companion.markFade`.
    public func setMark(_ mark: CompanionMark, pinned: Bool) {
        show()
        let id = mark.id.isEmpty ? "mark-\(UUID().uuidString)" : mark.id
        var copy = mark
        copy.id = id
        if marksByID[id] == nil {
            marksOrder.append(id)
        }
        marksByID[id] = (copy, pinned)
        renderMark(id: id)
        if pinned {
            markFadeTasks[id]?.cancel()
            markFadeTasks[id] = nil
        } else {
            scheduleFade(id: id)
        }
    }

    public func markIDs() -> [String] { marksOrder }

    public func mark(forID id: String) -> CompanionMark? {
        marksByID[id]?.mark
    }

    public func markRect(forID id: String) -> CGRect? {
        marksByID[id]?.mark.rect
    }

    public func isMarkPinned(_ id: String) -> Bool {
        marksByID[id]?.pinned ?? false
    }

    public func removeMark(_ id: String) {
        markFadeTasks[id]?.cancel()
        markFadeTasks[id] = nil
        marksByID.removeValue(forKey: id)
        marksOrder.removeAll { $0 == id }
        if let visual = markVisuals.removeValue(forKey: id) {
            for layer in visual.layers { layer.removeFromSuperlayer() }
            for label in visual.labels { label.removeFromSuperview() }
        }
    }

    public func clear() {
        for id in marksOrder { removeMark(id) }
        marksByID.removeAll()
        marksOrder.removeAll()
        for layer in rippleLayers { layer.removeFromSuperlayer() }
        rippleLayers.removeAll()
        labelCapsule?.glass.removeFromSuperview()
        labelCapsule = nil
        labelGlass = nil
        labelText = nil
        labelSize = .zero
    }

    private func scheduleFade(id: String) {
        markFadeTasks[id]?.cancel()
        let seconds = markFadeOverride ?? DesignTokens.Companion.markFade
        markFadeTasks[id] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, seconds)))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            guard let entry = self.marksByID[id], !entry.pinned else { return }
            let reduce = self.reduceMotionProvider()
            if !reduce {
                if let visual = self.markVisuals[id] {
                    for layer in visual.layers {
                        let fade = CABasicAnimation(keyPath: "opacity")
                        fade.fromValue = 1
                        fade.toValue = 0
                        fade.duration = DesignTokens.Motion.overlay.duration
                        layer.add(fade, forKey: "fade")
                    }
                    for label in visual.labels {
                        NSAnimationContext.runAnimationGroup({ context in
                            context.duration = DesignTokens.Motion.overlay.duration
                            label.animator().alphaValue = 0
                        }, completionHandler: nil)
                    }
                }
                do {
                    try await Task.sleep(for: .seconds(DesignTokens.Motion.overlay.duration))
                } catch {
                    return
                }
                if Task.isCancelled { return }
            }
            self.removeMark(id)
        }
    }

    private func rerenderMarks() {
        for id in marksOrder {
            renderMark(id: id)
        }
    }

    private func renderMark(id: String) {
        guard let entry = marksByID[id] else { return }
        if let old = markVisuals[id] {
            for layer in old.layers { layer.removeFromSuperlayer() }
            for label in old.labels { label.removeFromSuperview() }
        }
        let visual = MarkVisual()
        let mark = entry.mark
        let rect = localRect(mark.rect)
        let name = effectiveColorName(mark.colorName)
        let color = cgColor(name)
        let lineWidth = markLineWidth
        let marksLayer = marksContainer.layer

        func addShape(_ layer: CAShapeLayer) {
            layer.frame = marksContainer.bounds
            layer.contentsScale = rootView.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor ?? 2
            marksLayer?.addSublayer(layer)
            visual.layers.append(layer)
        }

        func addLabel(_ text: String, near point: CGPoint) {
            guard !text.isEmpty else { return }
            let parts = makeCapsule(
                text: text,
                font: DesignTokens.Font.caption1,
                maxWidth: DesignTokens.Companion.capsuleMaxWidth,
                singleLine: true
            )
            let origin = clampedOrigin(
                size: parts.size,
                preferred: CGPoint(x: point.x, y: point.y - parts.size.height - DesignTokens.Space.xs),
                in: marksContainer.bounds
            )
            parts.glass.frame = CGRect(origin: origin, size: parts.size)
            marksContainer.addSubview(parts.glass)
            visual.labels.append(parts.glass)
        }

        switch mark.kind {
        case .point:
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let dot = CAShapeLayer()
            dot.path = CGPath(
                ellipseIn: CGRect(
                    x: center.x - DesignTokens.Companion.pointRadius,
                    y: center.y - DesignTokens.Companion.pointRadius,
                    width: DesignTokens.Companion.pointRadius * 2,
                    height: DesignTokens.Companion.pointRadius * 2
                ),
                transform: nil
            )
            dot.fillColor = color
            addShape(dot)
            let ring = CAShapeLayer()
            ring.path = CGPath(
                ellipseIn: CGRect(
                    x: center.x - DesignTokens.Companion.pointRingRadius,
                    y: center.y - DesignTokens.Companion.pointRingRadius,
                    width: DesignTokens.Companion.pointRingRadius * 2,
                    height: DesignTokens.Companion.pointRingRadius * 2
                ),
                transform: nil
            )
            ring.fillColor = nil
            ring.strokeColor = color
            ring.lineWidth = lineWidth
            addShape(ring)
            if let label = mark.label {
                addLabel(label, near: CGPoint(x: center.x + DesignTokens.Companion.pointRingRadius, y: center.y + DesignTokens.Companion.pointRingRadius))
            }
        case .circle:
            let ring = CAShapeLayer()
            ring.path = CGPath(ellipseIn: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = color
            ring.lineWidth = lineWidth
            addShape(ring)
            if let label = mark.label {
                addLabel(label, near: CGPoint(x: rect.midX, y: rect.minY))
            }
        case .highlight:
            let shape = CAShapeLayer()
            shape.path = CGPath(
                roundedRect: rect,
                cornerWidth: DesignTokens.Companion.markCornerRadius,
                cornerHeight: DesignTokens.Companion.markCornerRadius,
                transform: nil
            )
            shape.fillColor = color.copy(alpha: DesignTokens.Companion.markFillOpacity)
            shape.strokeColor = color
            shape.lineWidth = lineWidth
            addShape(shape)
            if let label = mark.label {
                addLabel(label, near: CGPoint(x: rect.midX, y: rect.maxY))
            }
        case .box:
            let shape = CAShapeLayer()
            shape.path = CGPath(
                roundedRect: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2),
                cornerWidth: DesignTokens.Companion.markCornerRadius,
                cornerHeight: DesignTokens.Companion.markCornerRadius,
                transform: nil
            )
            shape.fillColor = nil
            shape.strokeColor = color
            shape.lineWidth = lineWidth
            addShape(shape)
            if let label = mark.label {
                addLabel(label, near: CGPoint(x: rect.midX, y: rect.maxY))
            }
        case .arrow:
            let from = rect.origin
            let to = CGPoint(x: rect.origin.x + rect.size.width, y: rect.origin.y + rect.size.height)
            let path = CGMutablePath()
            path.move(to: from)
            path.addLine(to: to)
            let angle = atan2(to.y - from.y, to.x - from.x)
            let head = DesignTokens.Companion.arrowHead
            let spread = 0.5
            path.move(to: to)
            path.addLine(to: CGPoint(x: to.x - head * cos(angle - spread), y: to.y - head * sin(angle - spread)))
            path.move(to: to)
            path.addLine(to: CGPoint(x: to.x - head * cos(angle + spread), y: to.y - head * sin(angle + spread)))
            let shape = CAShapeLayer()
            shape.path = path
            shape.fillColor = nil
            shape.strokeColor = color
            shape.lineWidth = lineWidth
            shape.lineCap = .round
            shape.lineJoin = .round
            addShape(shape)
            if let label = mark.label {
                addLabel(label, near: CGPoint(x: to.x, y: to.y))
            }
        case .step:
            let ring = CAShapeLayer()
            ring.path = CGPath(ellipseIn: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = color
            ring.lineWidth = lineWidth
            addShape(ring)
            var text = ""
            if let number = mark.number { text = "\(number)" }
            if let label = mark.label {
                text += text.isEmpty ? label : ". \(label)"
            }
            addLabel(text, near: CGPoint(x: rect.maxX, y: rect.maxY))
        case .note:
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let dot = CAShapeLayer()
            dot.path = CGPath(
                ellipseIn: CGRect(
                    x: center.x - DesignTokens.Companion.pointRadius,
                    y: center.y - DesignTokens.Companion.pointRadius,
                    width: DesignTokens.Companion.pointRadius * 2,
                    height: DesignTokens.Companion.pointRadius * 2
                ),
                transform: nil
            )
            dot.fillColor = color
            addShape(dot)
            if let label = mark.label {
                addLabel(label, near: CGPoint(x: rect.maxX, y: rect.maxY))
            }
        }
        markVisuals[id] = visual
    }

    private func updateMarkMask() {
        guard let layer = marksContainer.layer else { return }
        if let clip = markClipRect {
            let local = localRect(clip)
            marksMaskLayer.frame = local
            marksMaskLayer.backgroundColor = CGColor(gray: 1, alpha: 1)
            layer.mask = marksMaskLayer
            layer.masksToBounds = false
        } else {
            layer.mask = nil
            layer.masksToBounds = true
        }
    }

    // MARK: Click ripple

    public var activeRippleCount: Int { rippleLayers.count }

    /// The pointer's current screen position, for tests and the loop.
    public var pointerLocation: CGPoint { pointerPoint }

    public var isPointerVisible: Bool { !pointerImageView.isHidden }

    public var pointerTintColor: NSColor? { pointerImageView.contentTintColor }

    /// An accent ring that expands and fades at a click point.
    public func ripple(at point: CGPoint) {
        show()
        let local = localPoint(point)
        let size = DesignTokens.Companion.rippleSize
        let layer = CAShapeLayer()
        layer.name = "ripple"
        layer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        layer.position = local
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.path = CGPath(
            ellipseIn: CGRect(x: 0, y: 0, width: size, height: size),
            transform: nil
        )
        layer.fillColor = nil
        let colorName = SurfaceColorPalette.configured(settings.companionColor)
        layer.strokeColor = cgColor(colorName)
        layer.lineWidth = increaseContrastProvider()
            ? DesignTokens.Companion.markLineWidthIncreaseContrast
            : DesignTokens.Companion.rippleLineWidth
        rippleContainer.layer?.addSublayer(layer)
        rippleLayers.append(layer)
        let reduce = reduceMotionProvider()
        let duration = DesignTokens.Companion.rippleDuration
        if !reduce {
            layer.transform = CATransform3DMakeScale(
                DesignTokens.Companion.rippleStartScale,
                DesignTokens.Companion.rippleStartScale,
                1
            )
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = DesignTokens.Companion.rippleStartScale
            scale.toValue = 1
            scale.duration = duration
            layer.add(scale, forKey: "ripple-scale")
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = duration
        layer.opacity = 0
        layer.add(fade, forKey: "ripple-fade")
        Task { @MainActor [weak self, weak layer] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, let layer else { return }
            layer.removeFromSuperlayer()
            self.rippleLayers.removeAll { $0 === layer }
        }
    }

    /// For tests and captures: the visible content root of the panel.
    public var contentView: NSView { rootView }
}
