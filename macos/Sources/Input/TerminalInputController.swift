import AppKit

/// Receives AppKit key events, lets the macOS input method compose text, and
/// emits either committed literal text or a physical key event. It never reads
/// terminal contents and never displays raw program output.
@MainActor
public final class TerminalInputController: NSResponder, @preconcurrency NSTextInputClient {
    public weak var sink: (any TerminalInputSink)?
    public weak var view: NSView?

    /// Returns the terminal caret rectangle in view coordinates so the
    /// candidate window appears at the insertion point. When unset, the bottom
    /// left of the view is used.
    public var caretRectProvider: (() -> NSRect)?

    /// Called with the current preedit. The host may draw it; it is never sent
    /// to the daemon before the input method commits it.
    public var markedTextDidChange: ((String) -> Void)?

    public var optionAsAlt: OptionAsAlt {
        didSet { translator.optionAsAlt = optionAsAlt }
    }

    public private(set) var markedText = ""
    private var translator: TerminalKeyTranslator
    private var markedSelection = NSRange(location: 0, length: 0)
    private var activeEvent: NSEvent?
    private lazy var inputContext = NSTextInputContext(client: self)

    public init(sink: (any TerminalInputSink)? = nil, optionAsAlt: OptionAsAlt = .none) {
        self.sink = sink
        self.optionAsAlt = optionAsAlt
        self.translator = TerminalKeyTranslator(optionAsAlt: optionAsAlt)
        super.init()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    /// Put the controller next to a host view in the responder chain. A view
    /// that forwards key events explicitly does not need this.
    public func attach(to view: NSView, insertInResponderChain: Bool = false) {
        self.view = view
        guard insertInResponderChain, view.nextResponder !== self else { return }
        nextResponder = view.nextResponder
        view.nextResponder = self
    }

    // MARK: - Event entry points

    public override func keyDown(with event: NSEvent) {
        handleKeyDown(event)
    }

    public override func keyUp(with event: NSEvent) {
        handleKeyUp(event)
    }

    public override func flagsChanged(with event: NSEvent) {
        handleFlagsChanged(event)
    }

    public func handleKeyDown(_ event: NSEvent) {
        switch translator.route(for: event, hasMarkedText: hasMarkedText()) {
        case .application:
            forwardKeyDown(event)
        case .direct:
            emit(.key(translator.translate(event)))
        case .interpret:
            activeEvent = event
            defer { activeEvent = nil }
            _ = inputContext.handleEvent(event)
        }
    }

    public func handleKeyUp(_ event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            forwardKeyUp(event)
            return
        }
        emit(.key(translator.translate(event, action: .release)))
    }

    public func handleFlagsChanged(_ event: NSEvent) {
        guard TerminalPhysicalKeyMap.isModifierVirtualKey(event.keyCode) else {
            forwardFlagsChanged(event)
            return
        }
        let pressed = TerminalPhysicalKeyMap.modifierIsPressed(
            keyCode: event.keyCode,
            flags: event.modifierFlags
        )
        emit(.key(translator.translate(event, action: pressed ? .press : .release)))
    }

    /// Focus changes must activate the input context so the input method can
    /// place its candidate window and receive composition state.
    public func activateInputContext() {
        inputContext.activate()
    }

    public func deactivateInputContext() {
        inputContext.deactivate()
    }

    /// Hosts inject text that no key produced, such as a picker result.
    public func commitText(_ text: String, for event: NSEvent? = nil) {
        guard !text.isEmpty else { return }
        let hadMarkedText = hasMarkedText()
        clearMarkedText()
        emit(
            translator.emission(
                forInsertedText: text,
                event: event ?? activeEvent,
                hadMarkedText: hadMarkedText
            )
        )
    }

    // MARK: - NSTextInputClient

    public func insertText(_ string: Any, replacementRange: NSRange) {
        guard let text = Self.string(from: string), !text.isEmpty else {
            clearMarkedText()
            return
        }
        let hadMarkedText = hasMarkedText()
        clearMarkedText()
        emit(
            translator.emission(
                forInsertedText: text,
                event: activeEvent,
                hadMarkedText: hadMarkedText
            )
        )
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard let text = Self.string(from: string), !text.isEmpty else {
            clearMarkedText()
            return
        }
        markedText = text
        let length = text.utf16.count
        let location = min(max(selectedRange.location, 0), length)
        let selectedLength = min(max(selectedRange.length, 0), length - location)
        markedSelection = NSRange(location: location, length: selectedLength)
        markedTextDidChange?(text)
    }

    public func unmarkText() {
        clearMarkedText()
    }

    public func selectedRange() -> NSRange {
        guard hasMarkedText() else { return NSRange(location: NSNotFound, length: 0) }
        return markedSelection
    }

    public func markedRange() -> NSRange {
        guard hasMarkedText() else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: 0, length: markedText.utf16.count)
    }

    public func hasMarkedText() -> Bool {
        !markedText.isEmpty
    }

    public func attributedSubstring(
        forProposedRange range: NSRange,
        actualRange: NSRangePointer?
    ) -> NSAttributedString? {
        guard hasMarkedText() else { return nil }
        let length = markedText.utf16.count
        let location = min(max(range.location, 0), length)
        let requested = min(max(range.length, 0), length - location)
        let clamped = NSRange(location: location, length: requested)
        actualRange?.pointee = clamped
        return NSAttributedString(string: (markedText as NSString).substring(with: clamped))
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle]
    }

    public func firstRect(
        forCharacterRange range: NSRange,
        actualRange: NSRangePointer?
    ) -> NSRect {
        actualRange?.pointee = range
        let rect = caretRectProvider?() ?? defaultCaretRect()
        guard let view else { return rect }
        let windowRect = view.convert(rect, to: nil)
        return view.window?.convertToScreen(windowRect) ?? windowRect
    }

    public func characterIndex(for point: NSPoint) -> Int {
        0
    }

    public override func doCommand(by selector: Selector) {
        if hasMarkedText() {
            if NSStringFromSelector(selector) == "cancelOperation:" {
                clearMarkedText()
            }
            return
        }
        guard let command = Self.command(for: selector) else {
            nextResponder?.doCommand(by: selector)
            return
        }
        guard let activeEvent else {
            emit(.key(TerminalKeyEvent(action: .press, mods: command.mods, key: command.key)))
            return
        }
        var translated = translator.translate(activeEvent)
        translated.action = activeEvent.isARepeat ? .keyRepeat : .press
        translated.key = command.key
        translated.mods.formUnion(command.mods)
        translated.consumedMods = []
        translated.text = ""
        emit(.key(translated))
    }

    // MARK: - Helpers

    private func emit(_ event: TerminalInputEvent) {
        sink?.send(event)
    }

    private func clearMarkedText() {
        guard !markedText.isEmpty else { return }
        markedText = ""
        markedSelection = NSRange(location: 0, length: 0)
        markedTextDidChange?("")
    }

    private func defaultCaretRect() -> NSRect {
        guard let view else { return .zero }
        return NSRect(x: view.bounds.minX, y: view.bounds.minY, width: 1, height: 1)
    }

    private func forwardKeyDown(_ event: NSEvent) {
        if let nextResponder {
            nextResponder.keyDown(with: event)
        } else {
            super.keyDown(with: event)
        }
    }

    private func forwardKeyUp(_ event: NSEvent) {
        if let nextResponder {
            nextResponder.keyUp(with: event)
        } else {
            super.keyUp(with: event)
        }
    }

    private func forwardFlagsChanged(_ event: NSEvent) {
        if let nextResponder {
            nextResponder.flagsChanged(with: event)
        } else {
            super.flagsChanged(with: event)
        }
    }

    private static func string(from value: Any) -> String? {
        if let string = value as? String { return string }
        if let attributed = value as? NSAttributedString { return attributed.string }
        return nil
    }

    private struct CommandKey {
        var key: UInt32
        var mods: TerminalModifiers
    }

    private static func command(for selector: Selector) -> CommandKey? {
        switch NSStringFromSelector(selector) {
        case "insertNewline:", "insertLineBreak:", "insertParagraphSeparator:":
            return CommandKey(key: 58, mods: [])
        case "insertTab:":
            return CommandKey(key: 64, mods: [])
        case "insertBacktab:":
            return CommandKey(key: 64, mods: .shift)
        case "deleteBackward:":
            return CommandKey(key: 53, mods: [])
        case "deleteForward:":
            return CommandKey(key: 68, mods: [])
        case "moveUp:", "scrollPageUp:":
            return CommandKey(key: 78, mods: [])
        case "moveDown:", "scrollPageDown:":
            return CommandKey(key: 75, mods: [])
        case "moveLeft:":
            return CommandKey(key: 76, mods: [])
        case "moveRight:":
            return CommandKey(key: 77, mods: [])
        case "moveToBeginningOfLine:", "moveToBeginningOfDocument:":
            return CommandKey(key: 71, mods: [])
        case "moveToEndOfLine:", "moveToEndOfDocument:":
            return CommandKey(key: 69, mods: [])
        case "pageUp:":
            return CommandKey(key: 74, mods: [])
        case "pageDown:":
            return CommandKey(key: 73, mods: [])
        case "cancelOperation:":
            return CommandKey(key: 120, mods: [])
        default:
            return nil
        }
    }
}

/// A controller can stand in for the pane sink, so the mouse layer can send
/// alternate-screen cursor keys through the same path as typed keys.
extension TerminalInputController: TerminalInputSink {
    public func send(_ event: TerminalInputEvent) {
        sink?.send(event)
    }
}
