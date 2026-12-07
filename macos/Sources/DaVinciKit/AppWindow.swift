import AppKit

/// Creates the shell window.
///
/// There is no visible title-bar band: `.fullSizeContentView` with a
/// transparent title bar lets the workspace start at the window's top edge.
/// The title stays hidden but set, because the Window menu, Mission Control
/// and VoiceOver still read it. The session replaces it with its name.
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
        // The content view is full-size, so its minimum is the window minimum;
        // AppKit would otherwise add the toolbar height to a frame minimum.
        window.contentMinSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        // An empty unified toolbar gives the title bar the height of the
        // first pane header row, so AppKit itself places the window buttons
        // centred on that row at the standard inset. In full screen the
        // system hides them and reveals them when the pointer reaches the top.
        let toolbar = NSToolbar(identifier: "davinci.window")
        toolbar.showsBaselineSeparator = false
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.center()
        return window
    }
}
