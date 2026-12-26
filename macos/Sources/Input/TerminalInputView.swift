import AppKit

/// Supplies a drag of the current terminal selection. The pane implements it;
/// the view asks it only on a plain left press, so a program that asked for
/// mouse reports never loses a click to a drag.
@MainActor
public protocol TerminalSelectionDragSource: AnyObject {
    /// Whether the cell lies inside the current selection.
    func selectionContains(cell: TerminalMouseCell) -> Bool

    /// The dragging item for the selected text, or nil when there is none.
    /// `point` is the pointer in the view's coordinates.
    func selectionDragItem(at point: NSPoint) -> NSDraggingItem?
}

/// Reference NSView that forwards key and pointer events to the input and
/// mouse controllers. It can host a drawing view, such as P7.1's
/// `TerminalView`, or a view that already draws can embed the controllers
/// instead.
open class TerminalInputView: NSView, TerminalMousePasteSink {
    public let input: TerminalInputController
    public let mouse = TerminalMouseController()

    /// Returns the current cell grid and pixel surface for pointer conversion.
    /// The drawing view supplies it from its measured metrics; the host uses
    /// its own bounds when reporting the y-up point.
    public var mouseGeometryProvider: (() -> TerminalMouseGeometry?)?

    /// Fills the host and draws beneath the input handling. The host stays
    /// first responder so preedit, key and pointer events arrive even though
    /// the drawing view is a subview.
    public var contentView: NSView? {
        didSet {
            guard oldValue !== contentView else { return }
            oldValue?.removeFromSuperview()
            installContentView()
        }
    }

    private var mouseTrackingArea: NSTrackingArea?

    /// A press on the selection is held back until the pointer either moves
    /// past `selectionDragThreshold` (a drag of the text) or lets go (a
    /// click, replayed unchanged).
    private struct PendingSelectionPress {
        var viewPoint: NSPoint
        var location: TerminalMouseLocation
        var mods: TerminalModifiers
    }

    private var pendingSelectionPress: PendingSelectionPress?

    /// Drags the current selection out of the view as text. Nil turns the
    /// feature off.
    public weak var selectionDragSource: (any TerminalSelectionDragSource)?

    /// Distance in points the pointer travels with the button down before a
    /// press on the selection becomes a drag.
    public static let selectionDragThreshold: CGFloat = 4

    /// True from the moment a drag session starts until AppKit reports its
    /// end, so one gesture can never start two sessions.
    public private(set) var isSelectionDragActive = false

    /// Starts the AppKit drag session. Nil uses `beginDraggingSession`; a test
    /// replaces it to count sessions without handing the mouse to AppKit.
    public var selectionDragStarter: (@MainActor (NSDraggingItem, NSEvent) -> Void)?

    public init(
        frame: NSRect = .zero,
        sink: (any TerminalInputSink)? = nil,
        optionAsAlt: OptionAsAlt = .none,
        contentView: NSView? = nil
    ) {
        input = TerminalInputController(sink: sink, optionAsAlt: optionAsAlt)
        super.init(frame: frame)
        input.attach(to: self)
        mouse.keySink = input
        mouse.pasteSink = self
        // Swift does not fire a property observer for an assignment inside the
        // declaring initializer, so install the content view explicitly.
        self.contentView = contentView
        installContentView()
    }

    private func installContentView() {
        guard let contentView else { return }
        contentView.frame = bounds
        contentView.autoresizingMask = [.width, .height]
        addSubview(contentView)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    public override var acceptsFirstResponder: Bool { true }

    open override func becomeFirstResponder() -> Bool {
        input.activateInputContext()
        return true
    }

    open override func resignFirstResponder() -> Bool {
        input.deactivateInputContext()
        return true
    }

    open override func layout() {
        super.layout()
        contentView?.frame = bounds
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let mouseTrackingArea {
            removeTrackingArea(mouseTrackingArea)
        }
        // Bare motion reaches the controller only in any-event mode, but the
        // tracking area must be present before the mode can change.
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        mouseTrackingArea = area
    }

    public override func keyDown(with event: NSEvent) {
        // A key that produces input also hides the pointer until the mouse
        // moves, so it does not sit over the text while the user types. Bare
        // modifier presses arrive in `flagsChanged` and leave it alone.
        if hidesPointerWhileTyping,
           !TerminalPhysicalKeyMap.isModifierVirtualKey(event.keyCode) {
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        input.handleKeyDown(event)
    }

    /// The menu bar owns command chords. Decline an event that matches a menu
    /// item so AppKit performs that item instead of sending the key to the
    /// program.
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.menuHasKeyEquivalent(for: event, in: NSApp.mainMenu) {
            return false
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Matches the way AppKit selects a key equivalent: the four modifiers
    /// must agree and the character compares case-insensitively, because the
    /// Shift key is carried by the modifier mask.
    private static func menuHasKeyEquivalent(for event: NSEvent, in menu: NSMenu?) -> Bool {
        guard event.type == .keyDown, let menu else { return false }
        return menu.items.contains { item in
            if let submenu = item.submenu,
               menuHasKeyEquivalent(for: event, in: submenu) {
                return true
            }
            guard !item.keyEquivalent.isEmpty else { return false }
            let modifiers = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .intersection([.command, .control, .option, .shift])
            let expected = item.keyEquivalentModifierMask
                .intersection([.command, .control, .option, .shift])
            guard modifiers == expected else { return false }
            let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
            return item.keyEquivalent.lowercased() == characters
        }
    }

    public override func keyUp(with event: NSEvent) {
        input.handleKeyUp(event)
    }

    public override func flagsChanged(with event: NSEvent) {
        input.handleFlagsChanged(event)
    }

    // MARK: - Pointer events

    open override func mouseDown(with event: NSEvent) {
        // A click belongs to the terminal even when the host forgot to take
        // focus on show, so the next keystroke reaches this view.
        window?.makeFirstResponder(self)
        // A new press means any earlier gesture is over, even if AppKit never
        // reported the end of a session.
        pendingSelectionPress = nil
        isSelectionDragActive = false
        if holdPressForSelectionDrag(event) { return }
        handle(.press, button: .left, event: event)
    }

    public override func mouseUp(with event: NSEvent) {
        // A press that never became a drag was a click: give the terminal the
        // press it was owed before the release, so the selection collapses or
        // extends exactly as it did before drags existed.
        if let pending = pendingSelectionPress {
            pendingSelectionPress = nil
            replay(pending)
        }
        handle(.release, button: .left, event: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        if let pending = pendingSelectionPress {
            let point = convert(event.locationInWindow, from: nil)
            let distance = hypot(point.x - pending.viewPoint.x, point.y - pending.viewPoint.y)
            // Small jitter neither selects nor drags.
            guard distance > Self.selectionDragThreshold else { return }
            pendingSelectionPress = nil
            if beginSelectionDrag(with: event, at: point) { return }
            // Nothing to drag after all (the text scrolled away): select as a
            // plain drag would have.
            replay(pending)
        }
        handle(.motion, button: .left, event: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        handle(.press, button: .right, event: event)
    }

    public override func rightMouseUp(with event: NSEvent) {
        handle(.release, button: .right, event: event)
    }

    public override func rightMouseDragged(with event: NSEvent) {
        handle(.motion, button: .right, event: event)
    }

    public override func otherMouseDown(with event: NSEvent) {
        guard let button = Self.button(for: event) else { return }
        handle(.press, button: button, event: event)
    }

    public override func otherMouseUp(with event: NSEvent) {
        guard let button = Self.button(for: event) else { return }
        handle(.release, button: button, event: event)
    }

    public override func otherMouseDragged(with event: NSEvent) {
        guard let button = Self.button(for: event) else { return }
        handle(.motion, button: button, event: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        guard let location = mouseLocation(for: event) else { return }
        mouse.handlePointer(
            action: .motion,
            button: .none,
            mods: Self.modifiers(for: event),
            location: location
        )
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let geometry = mouseGeometryProvider?(),
              let location = mouseLocation(for: event)
        else {
            super.scrollWheel(with: event)
            return
        }
        // Trackpad deltas are points; a wheel notch is already in lines. The
        // controller keeps the fraction so momentum never loses motion.
        let deltaLines = event.hasPreciseScrollingDeltas
            ? Double(event.scrollingDeltaY) / Double(geometry.cellHeight)
            : Double(event.scrollingDeltaY)
        mouse.handleScroll(
            deltaLines: deltaLines,
            location: location,
            mods: Self.modifiers(for: event)
        )
    }

    // MARK: - Shorthand

    public var sink: (any TerminalInputSink)? {
        get { input.sink }
        set { input.sink = newValue }
    }

    public var optionAsAlt: OptionAsAlt {
        get { input.optionAsAlt }
        set { input.optionAsAlt = newValue }
    }

    public var caretRectProvider: (() -> NSRect)? {
        get { input.caretRectProvider }
        set { input.caretRectProvider = newValue }
    }

    public var mouseSink: (any TerminalMouseSink)? {
        get { mouse.mouseSink }
        set { mouse.mouseSink = newValue }
    }

    public var selectionSink: (any TerminalMouseSelectionSink)? {
        get { mouse.selectionSink }
        set { mouse.selectionSink = newValue }
    }

    public var scrollSink: (any TerminalMouseScrollSink)? {
        get { mouse.scrollSink }
        set { mouse.scrollSink = newValue }
    }

    public var pasteSink: (any TerminalMousePasteSink)? {
        get { mouse.pasteSink }
        set { mouse.pasteSink = newValue }
    }

    public var mouseTracking: TerminalMouseTracking {
        get { mouse.tracking }
        set { mouse.tracking = newValue }
    }

    /// `terminal.mouse.hideWhileTyping`: hide the pointer until the mouse moves.
    public var hidesPointerWhileTyping = true

    public var alternateScreen: Bool {
        get { mouse.alternateScreen }
        set { mouse.alternateScreen = newValue }
    }

    // MARK: - Selection drag

    /// Modifiers that already mean something on a selection press: Shift
    /// extends, Option makes a block, Control is a secondary click, Command
    /// is the menu's.
    private static let selectionDragBlockingModifiers: TerminalModifiers = [
        .shift, .control, .option, .command,
    ]

    /// Holds a press back when it could start a drag of the selection. Only a
    /// plain single click, with mouse reporting off, on a selected cell
    /// qualifies; every other press reaches the terminal untouched.
    private func holdPressForSelectionDrag(_ event: NSEvent) -> Bool {
        guard let source = selectionDragSource,
              event.clickCount == 1,
              mouse.tracking == .none
        else { return false }
        let mods = Self.modifiers(for: event)
        guard mods.isDisjoint(with: Self.selectionDragBlockingModifiers),
              let location = mouseLocation(for: event),
              source.selectionContains(cell: location.cell)
        else { return false }
        pendingSelectionPress = PendingSelectionPress(
            viewPoint: convert(event.locationInWindow, from: nil),
            location: location,
            mods: mods
        )
        return true
    }

    private func replay(_ pending: PendingSelectionPress) {
        mouse.handlePointer(
            action: .press,
            button: .left,
            mods: pending.mods,
            location: pending.location,
            clickCount: 1
        )
    }

    /// Starts one drag session carrying the selected text. Nothing about the
    /// selection or the terminal changes here or when the session ends.
    private func beginSelectionDrag(with event: NSEvent, at point: NSPoint) -> Bool {
        guard !isSelectionDragActive,
              let item = selectionDragSource?.selectionDragItem(at: point)
        else { return false }
        isSelectionDragActive = true
        if let selectionDragStarter {
            selectionDragStarter(item, event)
        } else {
            beginDraggingSession(with: [item], event: event, source: self)
        }
        return true
    }

    /// Called when the session ends, completed or cancelled. It only clears
    /// the gesture: a cancelled drag must leave the selection, the clipboard
    /// and the program exactly as they were.
    public func finishSelectionDrag(operation: NSDragOperation) {
        isSelectionDragActive = false
        pendingSelectionPress = nil
    }

    // MARK: - Helpers

    private func handle(
        _ action: TerminalMouseAction,
        button: TerminalMouseButton,
        event: NSEvent
    ) {
        guard let location = mouseLocation(for: event) else { return }
        mouse.handlePointer(
            action: action,
            button: button,
            mods: Self.modifiers(for: event),
            location: location,
            clickCount: event.clickCount
        )
    }

    private func mouseLocation(for event: NSEvent) -> TerminalMouseLocation? {
        guard let geometry = mouseGeometryProvider?() else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        return geometry.location(for: point, viewIsFlipped: isFlipped)
    }

    /// AppKit button 0 is left, 1 right and 2 middle. The wire values start at
    /// left = 1, so every macOS button adds one.
    private static func button(for event: NSEvent) -> TerminalMouseButton? {
        let number = event.buttonNumber
        guard number >= 0, number < Int(TerminalMouseButton.eleven.rawValue) else { return nil }
        return TerminalMouseButton(rawValue: UInt8(number + 1))
    }

    /// Sends Edit > Paste up the responder chain from this view, so a pane
    /// pastes through the same chunked path as the menu item.
    public func pasteFromMiddleClick() {
        _ = tryToPerform(#selector(NSText.paste(_:)), with: self)
    }

    private static func modifiers(for event: NSEvent) -> TerminalModifiers {
        let flags = event.modifierFlags
        var mods: TerminalModifiers = []
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.capsLock) { mods.insert(.capsLock) }
        return mods
    }
}

extension TerminalInputView: @preconcurrency NSDraggingSource {
    /// Text leaves as a copy only. A terminal selection is output, not an
    /// object the destination could take away.
    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    public func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        finishSelectionDrag(operation: operation)
    }
}
