import AppKit

/// Creates the shell window.
///
/// There is no visible title-bar band: `.fullSizeContentView` with a
/// transparent title bar lets the workspace start at the window's top edge.
/// The window buttons are real `NSWindow` standard buttons; `WindowChrome`
/// moves them onto the first pane header row and lets the system take them
/// back in full screen. The title stays hidden but set, because the Window
/// menu, Mission Control and VoiceOver still read it.
@MainActor
public enum AppWindow {
    public static func make(version: String, title: String? = nil) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title ?? "daVinci \(version)"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.backgroundColor = DesignTokens.Surface.window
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
