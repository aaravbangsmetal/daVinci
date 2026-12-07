import AppKit

/// Puts the real window buttons on the first pane header row.
///
/// The window is a normal titled `NSWindow`. There is no title-bar band, so
/// the titlebar's container is hidden and AppKit's own close, minimise and
/// zoom buttons are moved into a host view supplied by the workspace. They
/// stay the standard `NSWindow` buttons: nothing is drawn.
///
/// Full screen is the system's job. On entering, AppKit takes the buttons
/// back into the titlebar and reveals them with the menu bar; on exit they
/// return to the header row.
@MainActor
public final class WindowChrome: NSObject {
    private weak var window: NSWindow?
    private weak var host: NSView?
    private var isFullScreenTransition = false

    /// The buttons' layout inside the host, in points. AppKit's standard
    /// spacing is 23 pt between origins.
    private static let buttonSize: CGFloat = 14
    private static let buttonSpacing: CGFloat = 23
    static let hostSize = NSSize(width: buttonSpacing * 2 + buttonSize, height: buttonSize)

    public init(window: NSWindow) {
        self.window = window
        super.init()
        let center = NotificationCenter.default
        for name in [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didResizeNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,
        ] {
            center.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Adopt the workspace's host and move the buttons into it. Safe to call
    /// again when a window shows a different session.
    public func attach(to host: NSView) {
        self.host = host
        host.frame.size = Self.hostSize
        host.isHidden = false
        apply()
    }

    private var isFullScreen: Bool {
        window?.styleMask.contains(.fullScreen) ?? false
    }

    @objc private func windowChanged(_ note: Notification) {
        switch note.name {
        case NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification:
            isFullScreenTransition = true
        case NSWindow.didEnterFullScreenNotification:
            isFullScreenTransition = false
            host?.isHidden = true
        case NSWindow.didExitFullScreenNotification:
            isFullScreenTransition = false
            apply()
        default:
            apply()
        }
    }

    private func apply() {
        guard let window, let host, host.window === window, !isFullScreen, !isFullScreenTransition else { return }
        hideTitlebarContainer()
        guard !buttonsAreInHost(host) else { return }
        guard let titlebar = window.standardWindowButton(.closeButton)?.superview else { return }
        // The titlebar must exist before the buttons can leave it; if AppKit
        // is mid-transition, the next notification applies the change.
        guard titlebar.window === window else { return }
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            button.removeFromSuperview()
            button.autoresizingMask = []
            button.frame = NSRect(
                x: CGFloat(index) * Self.buttonSpacing,
                y: 0,
                width: Self.buttonSize,
                height: Self.buttonSize
            )
            host.addSubview(button)
        }
        host.needsLayout = true
    }

    private func buttonsAreInHost(_ host: NSView) -> Bool {
        guard let window, let close = window.standardWindowButton(.closeButton) else { return false }
        return close.superview === host
    }

    /// `NSWindow` keeps its titlebar in a private container view. Hiding that
    /// container removes the empty band over the content without affecting
    /// the frame, the shadow or the window buttons themselves. The class
    /// name is the only public handle AppKit offers for it.
    private func hideTitlebarContainer() {
        guard let window, let theme = window.contentView?.superview else { return }
        for view in theme.subviews where String(describing: type(of: view)).contains("TitlebarContainer") {
            view.isHidden = true
        }
    }
}
