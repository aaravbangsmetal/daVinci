import AppKit

/// AppKit's red button calls `windowShouldClose`. A window is hidden, not
/// closed: its tabs, panes and programs stay alive and it remains reachable
/// from the Window menu.
@MainActor
public final class WindowHideDelegate: NSObject, NSWindowDelegate {
    public var onHide: ((NSWindow) -> Void)?

    public override init() {
        super.init()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        onHide?(sender)
        return false
    }
}

/// Keeps the Window menu's hidden-window list current. The list is a submenu
/// so it never competes with AppKit's own window items. A window leaves the
/// list as soon as it is shown.
@MainActor
public final class WindowMenuController: NSObject, NSMenuDelegate {
    private struct WeakWindow {
        weak var window: NSWindow?
    }

    private let menu: NSMenu
    private var windows: [WeakWindow] = []
    private var hiddenSection: [NSMenuItem] = []

    public init(menu: NSMenu) {
        self.menu = menu
        super.init()
        menu.delegate = self
    }

    /// Register in display order. Re-registering a window does not duplicate
    /// it, so a window can be passed on every show without growing the menu.
    public func register(_ window: NSWindow) {
        windows.removeAll { $0.window === window || $0.window == nil }
        windows.append(WeakWindow(window: window))
        refresh()
    }

    public var hiddenWindows: [NSWindow] {
        windows.compactMap(\.window).filter { !$0.isVisible }
    }

    /// Rebuild the hidden section. Removing the old items first keeps the menu
    /// stable across repeated calls.
    public func refresh() {
        for item in hiddenSection {
            menu.removeItem(item)
        }
        hiddenSection.removeAll(keepingCapacity: true)

        let hidden = hiddenWindows
        guard !hidden.isEmpty else { return }

        let container = NSMenuItem(
            title: "Hidden Windows",
            action: nil,
            keyEquivalent: ""
        )
        let submenu = NSMenu(title: "Hidden Windows")
        for window in hidden {
            let title = window.title.isEmpty ? "Untitled" : window.title
            let item = NSMenuItem(
                title: title,
                action: #selector(revealFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = window
            submenu.addItem(item)
        }
        container.submenu = submenu

        let separator = NSMenuItem.separator()
        menu.addItem(separator)
        menu.addItem(container)
        hiddenSection = [separator, container]
    }

    /// Bring a hidden window back and drop it from the list.
    public func reveal(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        refresh()
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
    }

    @objc private func revealFromMenu(_ sender: NSMenuItem) {
        guard let window = sender.representedObject as? NSWindow else { return }
        reveal(window)
    }
}
