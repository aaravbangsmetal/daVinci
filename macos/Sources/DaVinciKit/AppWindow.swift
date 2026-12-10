import AppKit

/// Creates the shell window.
///
/// The window keeps AppKit's standard title bar: `.fullSizeContentView` with a
/// transparent title bar lets the workspace run under it while the close,
/// minimise and zoom buttons stay where AppKit puts them. An empty toolbar and
/// the unified style put those buttons on the first pane header's row, inside
/// the pane's paper, without adding a visible toolbar. The workspace measures
/// the buttons and adapts the cards to them; nothing moves, hides or
/// re-parents an AppKit view. The title stays hidden but set, because the
/// Window menu, Mission Control and VoiceOver still read it.
@MainActor
public enum AppWindow {
    public static func make(version: String, title: String? = nil) -> NSWindow {
        let window = NSWindow(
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
        // The base is the behind-window material view; the window itself is
        // clear so the material can sample the desktop and dim when inactive.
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
