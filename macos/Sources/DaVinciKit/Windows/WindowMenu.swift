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

    /// The system full-screen experience reveals the toolbar and menu bar on
    /// demand. The window buttons come with them.
    public func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        proposedOptions.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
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

    /// When set, hidden windows are grouped into one submenu per machine
    /// instead of one flat list. This keeps same-named windows on different
    /// Macs distinct.
    public var machineName: ((NSWindow) -> String?)? {
        didSet { refresh() }
    }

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
        if let machineName {
            var order: [String] = []
            var groups: [String: [NSWindow]] = [:]
            for window in hidden {
                let label = machineName(window) ?? Machine.localDisplayName
                if groups[label] == nil { order.append(label) }
                groups[label, default: []].append(window)
            }
            for label in order {
                let groupItem = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                let groupMenu = NSMenu(title: label)
                for window in groups[label] ?? [] {
                    groupMenu.addItem(hiddenItem(for: window))
                }
                groupItem.submenu = groupMenu
                submenu.addItem(groupItem)
            }
        } else {
            for window in hidden {
                submenu.addItem(hiddenItem(for: window))
            }
        }
        container.submenu = submenu

        let separator = NSMenuItem.separator()
        if let bring = menu.items.firstIndex(where: {
            $0.action == #selector(NSApplication.arrangeInFront(_:))
        }) {
            menu.insertItem(container, at: bring)
            menu.insertItem(separator, at: bring + 1)
        } else {
            menu.addItem(container)
            menu.addItem(separator)
        }
        hiddenSection = [container, separator]
    }

    private func hiddenItem(for window: NSWindow) -> NSMenuItem {
        let title = window.title.isEmpty ? "Untitled" : window.title
        let item = NSMenuItem(
            title: title,
            action: #selector(revealFromMenu(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = window
        return item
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
