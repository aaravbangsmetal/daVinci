import AppKit

/// Reference NSView that forwards key events to a `TerminalInputController`.
/// It can host a drawing view, such as P7.1's `TerminalView`, or a view that
/// already draws can embed the controller instead.
open class TerminalInputView: NSView {
    public let input: TerminalInputController

    /// Fills the host and draws beneath the input handling. The host stays
    /// first responder so preedit and key events arrive even though the
    /// drawing view is a subview.
    public var contentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let contentView else { return }
            contentView.frame = bounds
            contentView.autoresizingMask = [.width, .height]
            addSubview(contentView)
        }
    }

    public init(
        frame: NSRect = .zero,
        sink: (any TerminalInputSink)? = nil,
        optionAsAlt: OptionAsAlt = .none,
        contentView: NSView? = nil
    ) {
        input = TerminalInputController(sink: sink, optionAsAlt: optionAsAlt)
        super.init(frame: frame)
        input.attach(to: self)
        self.contentView = contentView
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

    public override func layout() {
        super.layout()
        contentView?.frame = bounds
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
