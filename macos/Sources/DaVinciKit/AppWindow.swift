import AppKit

/// Creates the shell window.
///
/// The window keeps AppKit's standard title bar: `.fullSizeContentView` with a
/// transparent title bar lets the workspace run under it while the close,
/// minimise and zoom buttons stay where AppKit puts them. An empty toolbar and
/// the unified style put those buttons on the first pane header's row, inside
/// the pane's paper, without adding a visible toolbar. The workspace measures
/// the buttons and adapts the cards to them; nothing moves, hides or
/// re-parents an AppKit-owned view. In full screen the window hides its own
/// empty toolbar, which lets AppKit's title bar hide at rest and reveal the
/// buttons when the pointer reaches the top edge. The title stays hidden but
/// set, because the Window menu, Mission Control and VoiceOver still read it.
@MainActor
public enum AppWindow {
    public static func make(version: String, title: String? = nil) -> NSWindow {
        let window = WorkspaceWindow(
            contentRect: NSRect(origin: .zero, size: DesignTokens.Size.windowDefault),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // The session name arrives once the daemon answers; until then the
        // title is empty rather than the app name or version.
        window.title = title ?? ""
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // An empty toolbar with the unified style is how AppKit places its
        // standard buttons inside the first pane's header row. It carries no
        // items, so it draws no toolbar content of its own.
        let toolbar = NSToolbar(identifier: "workspace")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = false
        // The window itself stays clear so the behind-window material in the
        // workspace can blur the desktop; the opaque `Surface.window` base is
        // laid over that material inside the workspace. An opaque window
        // background would stop the material from seeing the desktop at all.
        window.isOpaque = false
        window.backgroundColor = .clear
        // The content view is full-size, so its minimum is the window minimum;
        // AppKit would otherwise add the toolbar height to a frame minimum.
        window.contentMinSize = DesignTokens.Size.windowMinimum
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.center()
        return window
    }
}

/// Hides AppKit's full-screen title bar at rest so the standard window buttons
/// follow the pointer.
///
/// In full screen AppKit detaches the window's toolbar into a title-bar band
/// and keeps that band visible. Hiding the window's empty toolbar is what
/// switches on AppKit's own auto-hiding title bar: the buttons are gone at
/// rest, they fade in when the pointer reaches the top edge, and they fade out
/// again when it leaves. The app never moves, hides or re-parents a standard
/// button. Windowed mode restores the toolbar and its layout untouched.
@MainActor
public final class FullScreenTitlebar: NSObject {
    private weak var window: NSWindow?
    /// The toolbar's visibility before full screen, restored on exit. Hiding
    /// an already-hidden toolbar must not make it visible later.
    private var toolbarWasVisible = true

    public init(window: NSWindow) {
        self.window = window
        self.toolbarWasVisible = window.toolbar?.isVisible ?? true
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(windowDidEnterFullScreen(_:)),
            name: NSWindow.didEnterFullScreenNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowDidExitFullScreen(_:)),
            name: NSWindow.didExitFullScreenNotification,
            object: window
        )
        if window.styleMask.contains(.fullScreen) {
            hideToolbar()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func windowDidEnterFullScreen(_ note: Notification) {
        hideToolbar()
    }

    @objc private func windowDidExitFullScreen(_ note: Notification) {
        window?.toolbar?.isVisible = toolbarWasVisible
    }

    private func hideToolbar() {
        guard let toolbar = window?.toolbar else { return }
        toolbarWasVisible = toolbar.isVisible
        toolbar.isVisible = false
    }
}

/// A workspace window whose full-screen title bar hides at rest.
@MainActor
private final class WorkspaceWindow: NSWindow {
    private var fullScreenTitlebar: FullScreenTitlebar?

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: style,
            backing: backingStoreType,
            defer: flag
        )
        // The toolbar is set after the window is made, so the observer reads
        // it at notification time instead of holding it here.
        fullScreenTitlebar = FullScreenTitlebar(window: self)
    }
}
