import AppKit

/// Watches AppKit's standard window buttons so the workspace can place the
/// first pane's header around them.
///
/// The window keeps its title bar and its buttons; AppKit owns their layout,
/// hover and accessibility. This observer only measures them, and tells the
/// workspace when the measurement can have changed: a resize, a full-screen
/// transition, a backing or screen change, or a frame change of the buttons'
/// container. Nothing here moves, hides or re-parents a view.
@MainActor
public final class WindowChrome: NSObject {
    private weak var window: NSWindow?
    /// The view whose frame the buttons sit in, so a title-bar height change
    /// re-measures even when no window notification carries it.
    private weak var buttonsContainer: NSView?

    /// Called after any change that can move the buttons.
    public var onChange: (() -> Void)?

    public init(window: NSWindow) {
        self.window = window
        super.init()
        let center = NotificationCenter.default
        for name in [
            NSWindow.didResizeNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didChangeBackingPropertiesNotification,
            NSWindow.didChangeScreenNotification,
        ] {
            center.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
        }
        center.addObserver(
            self,
            selector: #selector(windowChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        observeButtonContainer()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// The union of the close, minimise and zoom button frames in `view`'s
    /// coordinates, or nil while the buttons are not in that window.
    public func buttonsFrame(in view: NSView) -> NSRect? {
        guard let window, view.window === window else { return nil }
        var union: NSRect?
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            // Full screen re-parents AppKit's buttons into a detached title-bar
            // window. Their frame is then in that window's coordinates, not
            // this window's, so converting it here would land outside the
            // title bar. Report no frame until AppKit returns them.
            guard let button = window.standardWindowButton(kind),
                  button.window === window
            else { return nil }
            let rect = view.convert(button.convert(button.bounds, to: nil), from: nil)
            union = union.map { $0.union(rect) } ?? rect
        }
        return union
    }

    @objc private func windowChanged(_ note: Notification) {
        observeButtonContainer()
        onChange?()
    }

    @objc private func containerFrameChanged(_ note: Notification) {
        onChange?()
    }

    /// The buttons can be re-parented by AppKit across a full-screen
    /// transition, and their frames move when the title bar's height changes.
    /// Watch the current container and each button; re-subscribe when the
    /// container changes.
    private func observeButtonContainer() {
        guard let window else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        let container = buttons.first?.superview
        guard container !== buttonsContainer else { return }
        if let oldContainer = buttonsContainer {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: oldContainer
            )
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(kind) {
                    NotificationCenter.default.removeObserver(
                        self,
                        name: NSView.frameDidChangeNotification,
                        object: button
                    )
                }
            }
        }
        buttonsContainer = container
        guard let container else { return }
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(containerFrameChanged(_:)),
            name: NSView.frameDidChangeNotification,
            object: container
        )
        for button in buttons {
            button.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(containerFrameChanged(_:)),
                name: NSView.frameDidChangeNotification,
                object: button
            )
        }
    }
}
