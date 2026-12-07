import AppKit

/// Creates the shell window.
///
/// There is no title-bar band and no toolbar: `.fullSizeContentView` with a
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
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.center()
        return window
    }
}
