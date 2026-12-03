import AppKit

/// Reference NSView that forwards key events to a `TerminalInputController`.
/// A view that already owns drawing can embed the controller instead.
open class TerminalInputView: NSView {
    public let input: TerminalInputController

    public init(
        frame: NSRect = .zero,
        sink: (any TerminalInputSink)? = nil,
        optionAsAlt: OptionAsAlt = .none
    ) {
        input = TerminalInputController(sink: sink, optionAsAlt: optionAsAlt)
        super.init(frame: frame)
        input.attach(to: self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func becomeFirstResponder() -> Bool {
        input.activateInputContext()
        return true
    }

    public override func resignFirstResponder() -> Bool {
        input.deactivateInputContext()
        return true
    }

    public override func keyDown(with event: NSEvent) {
        input.handleKeyDown(event)
    }

    public override func keyUp(with event: NSEvent) {
        input.handleKeyUp(event)
    }

    public override func flagsChanged(with event: NSEvent) {
        input.handleFlagsChanged(event)
    }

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
}
