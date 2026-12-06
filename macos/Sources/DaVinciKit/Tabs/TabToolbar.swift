import AppKit

/// The window's one toolbar: the tab strip, then the machine control and the
/// new-tab button.
///
/// The strip is a custom item view sized with Auto Layout, so the toolbar
/// places it after the traffic lights (none in full screen) and centres it in
/// the title-bar band. Nothing here measures window buttons.
@MainActor
public final class TabToolbar: NSObject, NSToolbarDelegate, NSMenuDelegate {
    public static let tabsIdentifier = NSToolbarItem.Identifier("davinci.tabs")
    public static let machineIdentifier = NSToolbarItem.Identifier("davinci.machine")
    public static let newTabIdentifier = NSToolbarItem.Identifier("davinci.newTab")

    public let toolbar: NSToolbar
    public let strip: TabStripView

    private lazy var machineItem = makeMachineItem()
    private lazy var newTabItem = makeNewTabItem()
    private lazy var tabsItem = makeTabsItem()

    public init(strip: TabStripView) {
        self.strip = strip
        self.toolbar = NSToolbar(identifier: "davinci.window")
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.showsBaselineSeparator = false
        strip.onIdentityChange = { [weak self] in self?.updateMachineItem() }
    }

    /// Give `window` this toolbar. The unified style is what makes the band
    /// 52 pt and centres the traffic lights in it.
    public func install(in window: NSWindow) {
        window.toolbar = toolbar
        window.toolbarStyle = .unified
    }

    // MARK: NSToolbarDelegate

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.tabsIdentifier, Self.machineIdentifier, Self.newTabIdentifier]
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.tabsIdentifier: tabsItem
        case Self.machineIdentifier: machineItem
        case Self.newTabIdentifier: newTabItem
        default: nil
        }
    }

    // MARK: Items

    private func makeTabsItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.tabsIdentifier)
        item.label = "Tabs"
        item.visibilityPriority = .high
        strip.translatesAutoresizingMaskIntoConstraints = false
        // Fixed height; the width takes whatever the trailing items leave.
        // Any width wider than a screen; at priority 1 it only says "grow".
        let width = strip.widthAnchor.constraint(equalToConstant: 10_000)
        width.priority = .init(1)
        NSLayoutConstraint.activate([
            strip.heightAnchor.constraint(equalToConstant: TabStripMetrics.height),
            strip.widthAnchor.constraint(greaterThanOrEqualToConstant: TabStripMetrics.minTabWidth),
            width,
        ])
        strip.setContentHuggingPriority(.init(1), for: .horizontal)
        strip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        item.view = strip
        return item
    }

    private func makeMachineItem() -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: Self.machineIdentifier)
        item.label = "Machine"
        item.paletteLabel = "Machine"
        item.visibilityPriority = .low
        let menu = NSMenu(title: "Machines")
        menu.delegate = self
        item.menu = menu
        updateMachineItem(item)
        rebuildMachineMenu(menu)
        return item
    }

    private func makeNewTabItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.newTabIdentifier)
        item.label = "New Tab"
        item.paletteLabel = "New Tab"
        item.toolTip = "New Tab"
        item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")
        item.isBordered = true
        item.visibilityPriority = .high
        item.target = self
        item.action = #selector(newTab(_:))
        return item
    }

    private func updateMachineItem(_ item: NSMenuToolbarItem? = nil) {
        let item = item ?? machineItem
        item.image = NSImage(
            systemSymbolName: strip.identitySymbolName,
            accessibilityDescription: nil
        )
        item.title = strip.identityTitle
        item.toolTip = strip.identityTitle.isEmpty ? "Machine" : strip.identityTitle
        item.menuFormRepresentation?.title = strip.identityTitle
    }

    @objc private func newTab(_ sender: Any?) {
        strip.onNewTab?()
    }

    // MARK: Machine menu

    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMachineMenu(menu)
    }

    /// The machine controller builds a fresh menu for this window; its items
    /// move into the toolbar's menu so the pull-down anchors at the control.
    private func rebuildMachineMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let provided = TabStripView.identityMenuProvider?(strip) else {
            let local = NSMenuItem(title: strip.identityTitle, action: nil, keyEquivalent: "")
            local.state = .on
            menu.addItem(local)
            return
        }
        menu.autoenablesItems = provided.autoenablesItems
        for item in provided.items {
            provided.removeItem(item)
            menu.addItem(item)
        }
    }
}
