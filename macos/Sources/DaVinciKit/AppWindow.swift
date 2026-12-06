import AppKit

/// Creates the shell window.
///
/// The title bar is unified and transparent. The window gets its toolbar from
/// the session that attaches to it (`TabToolbar`): the tab strip is that
/// toolbar's first item, so the system places it beside the traffic lights.
/// There is no empty placeholder toolbar. The title is hidden but kept, because the Window menu, Mission Control and
/// VoiceOver still read it. It carries the client library version so a
/// successful launch also shows that the Zig call returned.
@MainActor
public enum AppWindow {
    public static func make(version: String, title: String? = nil) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title ?? "daVinci \(version)"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 480, height: 280)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.center()
        return window
    }
}
