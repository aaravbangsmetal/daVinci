import AppKit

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

/// A horizontal tab strip with our own drawing.
///
/// The view owns no model. Call `reload(items:selectedIndex:)` after a model
/// change and answer the callbacks. Tabs compress and then scroll, so one
/// hundred tabs remain reachable; the selected tab is always scrolled into
/// view. Keyboard, mouse, rename and accessibility all operate on the same
/// flat item list.
@MainActor
public final class TabStripView: NSView, NSTextFieldDelegate {
    public private(set) var items: [TabStripItem] = []
    public private(set) var selectedIndex: Int = 0

    /// A tab was selected by a click or key. The host selects it in its model
    /// and calls `reload`.
    public var onSelect: ((Int) -> Void)?
    /// The close control or Command-W was used.
    public var onClose: ((Int) -> Void)?
    /// The plus control was used, or the empty strip was clicked.
    public var onNewTab: (() -> Void)?
    /// Inline rename finished. `nil` clears the explicit name.
    public var onRename: ((Int, String?) -> Void)?
    /// A drag reorder finished. Both indices are final positions.
    public var onMove: ((Int, Int) -> Void)?
    /// The user asked to move the tab to another window.
    public var onMoveToNewWindow: ((Int) -> Void)?

    public var reservedTrailing: CGFloat = TabStripMetrics.newTabControlWidth {
        didSet { refreshLayout() }
    }

    private var stripLayout = TabStripLayout(items: [], width: 0)
    /// Exposed so the host and tests can tell how far an overflowing strip
    /// has scrolled. Only the view changes it.
    public private(set) var scrollOffset: CGFloat = 0
    private var hoverIndex: Int?
    private var trackingArea: NSTrackingArea?
    private var dragState: DragState?
    private var renameField: TabRenameField?
    private var renameIndex: Int?
    private var tabAccessibilityElements: [NSAccessibilityElement] = []

    private struct DragState {
        let index: Int
        let startX: CGFloat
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
        needsDisplay = true
    }

    // MARK: Layout

    public override func layout() {
        super.layout()
        refreshLayout()
    }

    private func refreshLayout() {
        let refreshed = TabStripLayout(
            items: items,
            width: bounds.width,
            offset: scrollOffset,
            reservedTrailing: reservedTrailing
        )
        scrollOffset = refreshed.offset
        stripLayout = refreshed
        rebuildAccessibility()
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
            reservedTrailing: reservedTrailing
        )
    }

    private var plusRect: NSRect {
        let side: CGFloat = 18
        return NSRect(
            x: max(0, bounds.width - reservedTrailing)
                + (reservedTrailing - side) / 2,
            y: (TabStripMetrics.height - side) / 2,
            width: side,
            height: side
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

    // MARK: Drawing

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()

        if items.isEmpty {
            drawEmptyHint()
        }

        // The plus control reserves the right edge; clip tabs so a partially
        // visible trailing tab cannot draw underneath it.
        let viewport = NSRect(
            x: 0,
            y: 0,
            width: max(0, bounds.width - reservedTrailing),
            height: bounds.height
        )
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: viewport).addClip()
        for slot in stripLayout.slots where slot.frame.intersects(dirtyRect) {
            drawSlot(slot)
        }
        NSGraphicsContext.restoreGraphicsState()

        drawNewTabControl()
        drawDragIndicator()
    }

    private func drawSlot(_ slot: TabStripLayout.Slot) {
        let isSelected = slot.index == selectedIndex
        let isHovered = slot.index == hoverIndex
        let path = NSBezierPath(
            roundedRect: slot.frame.insetBy(dx: 0.5, dy: 0.5),
            xRadius: 6,
            yRadius: 6
        )

        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            path.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1
            path.stroke()

            let underline = NSRect(
                x: slot.frame.minX + 7,
                y: slot.frame.maxY - 2.5,
                width: max(0, slot.frame.width - 14),
                height: 2
            )
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: underline, xRadius: 1, yRadius: 1).fill()
        } else if isHovered {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            path.fill()
        }

        let item = items[slot.index]

        if item.hasUnseenOutput {
            let dot = NSRect(x: slot.frame.minX + 5, y: slot.frame.midY - 2.5, width: 5, height: 5)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }

        if item.hasBell {
            drawBell(
                at: CGPoint(
                    x: slot.closeFrame.minX - 7,
                    y: slot.frame.midY
                )
            )
        }

        let titleX = slot.frame.minX + TabStripMetrics.horizontalPadding
        let titleRight = slot.closeFrame.minX - (item.hasBell ? 11 : 3)
        let titleRect = NSRect(
            x: titleX,
            y: slot.frame.midY - 8,
            width: max(0, titleRight - titleX),
            height: 17
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(
                ofSize: 11,
                weight: isSelected ? .semibold : .regular
            ),
            .foregroundColor: isSelected
                ? NSColor.labelColor
                : NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ]
        (item.title as NSString).draw(in: titleRect, withAttributes: attributes)

        if isSelected || isHovered {
            drawClose(in: slot.closeFrame)
        }
    }

    private func drawClose(in rect: NSRect) {
        let inset = rect.insetBy(dx: 4.5, dy: 4.5)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: inset.minX, y: inset.minY))
        path.line(to: CGPoint(x: inset.maxX, y: inset.maxY))
        path.move(to: CGPoint(x: inset.maxX, y: inset.minY))
        path.line(to: CGPoint(x: inset.minX, y: inset.maxY))
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        path.stroke()
    }

    private func drawBell(at center: CGPoint) {
        let path = NSBezierPath(
            roundedRect: NSRect(
                x: center.x - 3.5,
                y: center.y - 4,
                width: 7,
                height: 7
            ),
            xRadius: 3.5,
            yRadius: 3.5
        )
        path.appendRect(
            NSRect(x: center.x - 1.5, y: center.y + 2.5, width: 3, height: 1.5)
        )
        NSColor.systemOrange.setFill()
        path.fill()
    }

    private func drawNewTabControl() {
        let rect = plusRect
        let hovered = hoverIndex == -1
        if hovered {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        }
        let inset = rect.insetBy(dx: 5, dy: 5)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: inset.midX, y: inset.minY))
        path.line(to: CGPoint(x: inset.midX, y: inset.maxY))
        path.move(to: CGPoint(x: inset.minX, y: inset.midY))
        path.line(to: CGPoint(x: inset.maxX, y: inset.midY))
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        path.stroke()
    }

    private func drawEmptyHint() {
        let text = "No tabs"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(
            at: CGPoint(
                x: TabStripMetrics.leadingInset,
                y: (TabStripMetrics.height - size.height) / 2
            ),
            withAttributes: attributes
        )
    }

    private func drawDragIndicator() {
        guard let dragState, dragState.active,
              let layout = stripLayout.slots.isEmpty ? nil : stripLayout
        else { return }
        let destination = layout.insertionIndex(
            atX: dragState.currentX,
            movingFrom: dragState.index
        )
        let x: CGFloat
        if let frame = layout.frame(at: destination) {
            x = dragState.currentX > frame.midX ? frame.maxX : frame.minX
        } else {
            x = layout.contentWidth - TabStripMetrics.trailingInset - scrollOffset
        }
        let line = NSBezierPath()
        line.move(to: CGPoint(x: x, y: 4))
        line.line(to: CGPoint(x: x, y: TabStripMetrics.height - 4))
        line.lineWidth = 2
        line.lineCapStyle = .round
        NSColor.controlAccentColor.setStroke()
        line.stroke()
    }

    // MARK: Mouse

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if renameField != nil {
            window?.makeFirstResponder(nil)
        }
        let point = convert(event.locationInWindow, from: nil)

        if plusRect.insetBy(dx: -4, dy: -4).contains(point) {
            onNewTab?()
            return
        }
        guard point.x < bounds.width - reservedTrailing else {
            onNewTab?()
            return
        }

        guard let index = stripLayout.index(at: point) else {
            onNewTab?()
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
        dragState = DragState(
            index: index,
            startX: point.x,
            currentX: point.x,
            active: false
        )
    }

    public override func mouseDragged(with event: NSEvent) {
        guard var dragState else { return }
        let point = convert(event.locationInWindow, from: nil)
        if abs(point.x - dragState.startX) > 4 {
            dragState.active = true
        }
        dragState.currentX = point.x
        self.dragState = dragState
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        guard let dragState else { return }
        self.dragState = nil
        if dragState.active {
            let destination = stripLayout.insertionIndex(
                atX: dragState.currentX,
                movingFrom: dragState.index
            )
            if destination != dragState.index {
                onMove?(dragState.index, destination)
            }
        }
        needsDisplay = true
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
            reservedTrailing: reservedTrailing
        )
        let visible = max(0, bounds.width - reservedTrailing)
        let maximum = max(0, unshifted.contentWidth - visible)
        let next = min(max(0, scrollOffset - delta), maximum)
        guard next != scrollOffset else {
            super.scrollWheel(with: event)
            return
        }
        scrollOffset = next
        refreshLayout()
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
        let point = convert(event.locationInWindow, from: nil)
        let index: Int?
        if plusRect.insetBy(dx: -4, dy: -4).contains(point)
            || point.x >= bounds.width - reservedTrailing
        {
            index = -1
        } else {
            index = stripLayout.index(at: point)
        }
        if let index, items.indices.contains(index) {
            toolTip = items[index].title
        } else {
            toolTip = nil
        }
        guard index != hoverIndex else { return }
        hoverIndex = index
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        toolTip = nil
        guard hoverIndex != nil else { return }
        hoverIndex = nil
        needsDisplay = true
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
        needsDisplay = true
        if changed {
            onSelect?(index)
        }
    }

    // MARK: Rename

    private func beginRename(index: Int) {
        guard items.indices.contains(index) else { return }
        finishRename()
        guard let frame = stripLayout.frame(at: index) else { return }
        let field = TabRenameField(
            frame: NSRect(
                x: frame.minX + 5,
                y: frame.minY + 3,
                width: max(20, frame.width - 10),
                height: frame.height - 6
            )
        )
        field.stringValue = items[index].title
        field.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        field.isBordered = true
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor
        field.focusRingType = .none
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
    }

    @objc private func commitRename(_ sender: NSTextField) {
        guard let index = renameIndex else { return }
        let value = sender.stringValue
        finishRename()
        onRename?(index, value.isEmpty ? nil : value)
    }

    private func cancelRename() {
        finishRename()
        needsDisplay = true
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
