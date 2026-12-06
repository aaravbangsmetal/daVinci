import AppKit

/// Creates the shell window.
///
/// The title bar is unified and transparent: content runs to the top edge and
/// the tab strip shares the bar with the traffic lights. An empty compact
/// toolbar gives the bar its height and centres the traffic lights in it. The
/// title is hidden but kept, because the Window menu, Mission Control and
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
        window.toolbar = makeToolbar()
        window.toolbarStyle = .unifiedCompact
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 480, height: 280)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.center()
        return window
    }

    private static func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "davinci.window")
        toolbar.showsBaselineSeparator = false
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        return toolbar
    }
}
