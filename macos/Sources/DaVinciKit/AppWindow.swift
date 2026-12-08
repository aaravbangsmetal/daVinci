import AppKit

/// Creates the shell window.
///
/// The window keeps AppKit's standard title bar: `.fullSizeContentView` with a
/// transparent title bar lets the workspace run under it while the close,
/// minimise and zoom buttons stay where AppKit puts them. The top row's
/// headers keep a band under those buttons, so the first pane's paper holds
/// them and every title row starts below them. AppKit still owns the buttons'
/// layout, hover and accessibility. The title stays hidden but set, because
/// the Window menu, Mission Control and VoiceOver still read it.
@MainActor
public enum AppWindow {
    public static func make(version: String, title: String? = nil) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 860),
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
        window.isMovableByWindowBackground = false
        // The base is the behind-window material view; the window itself is
        // clear so the material can sample the desktop and dim when inactive.
        window.isOpaque = false
        window.backgroundColor = .clear
        // The content view is full-size, so its minimum is the window minimum;
        // AppKit would otherwise add the toolbar height to a frame minimum.
        window.contentMinSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.center()
        return window
    }
}
