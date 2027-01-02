import AppKit
import Foundation

/// One row in the machine switcher. The rows are built separately from the
/// window so their order, status text and active mark stay testable.
public struct MachineSwitcherEntry: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case local
        case host(MachineHost)
    }

    public let kind: Kind
    public let title: String
    public let detail: String?
    public let symbol: String
    public let isActive: Bool
    public let isWarning: Bool

    public init(
        kind: Kind,
        title: String,
        detail: String?,
        symbol: String,
        isActive: Bool,
        isWarning: Bool
    ) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.isActive = isActive
        self.isWarning = isWarning
    }
}

/// What choosing a machine row does.
public enum MachineSwitcherChoice: Equatable, Sendable {
    case local
    case host(MachineHost)
    case addHost
}

/// Switches between This Mac and saved remote hosts. It is the sidebar's
/// machine selector: a compact anchored glass panel with a search field,
/// status for each host, and a fixed Add Remote Host row. A long list of
/// saved hosts scrolls through a bounded window instead of becoming one giant
/// menu.
@MainActor
public final class MachineSwitcherPanel: NSWindowController {
    private static var active: MachineSwitcherPanel?

    private let stack = GlassModal.makeStack(width: DesignTokens.MachineSwitcher.width)
    private let fieldRow = GlassModalField(
        field: BorderlessSearchField(frame: .zero),
        identifier: "machine-switcher.field"
    )
    private var searchField: BorderlessSearchField { fieldRow.field }
    private let hintLabel = NSTextField(labelWithString: "No matching machines")
    private let slotView = NSView()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let addHostRow = MachineSwitcherRowView()
    private var slotHeightConstraint: NSLayoutConstraint?
    private var allEntries: [MachineSwitcherEntry] = []
    private var visibleEntries: [MachineSwitcherEntry] = []
    private var query = ""
    /// The selected entry index, or `visibleEntries.count` for Add Remote Host.
    /// `nil` when a search has no matching machine.
    private var selection: Int?
    private var onChoose: ((MachineSwitcherChoice) -> Void)?

    public static func present(
        from parent: NSWindow?,
        placement: TabPlacement = .sidebar,
        entries: [MachineSwitcherEntry],
        onChoose: @escaping (MachineSwitcherChoice) -> Void
    ) {
        active?.closePanel()
        let panel = MachineSwitcherPanel(entries: entries)
        panel.onChoose = onChoose
        active = panel
        panel.present(from: parent, placement: placement)
    }

    /// Builds the rows in the order the panel shows them: This Mac first, the
    /// active remote machine next, then every other saved host sorted by its
    /// destination. A host already connected elsewhere keeps its status.
    public static func entries(
        remote: MachineHost?,
        hosts: [MachineHost],
        connections: [MachineHost: MachineConnectionState]
    ) -> [MachineSwitcherEntry] {
        var result: [MachineSwitcherEntry] = [
            MachineSwitcherEntry(
                kind: .local,
                title: "This Mac",
                detail: nil,
                symbol: "macbook.gen2",
                isActive: remote == nil,
                isWarning: false
            ),
        ]
        var seen = Set<MachineHost>()
        if let remote, seen.insert(remote).inserted {
            let state = connections[remote]
            let warning = state.map { !$0.acceptsInput && !$0.isReconnecting } ?? false
            result.append(
                MachineSwitcherEntry(
                    kind: .host(remote),
                    title: remote.rawValue,
                    detail: state?.label ?? "SSH",
                    symbol: warning ? "exclamationmark.circle" : "network",
                    isActive: true,
                    isWarning: warning
                )
            )
        }
        for host in hosts.sorted() where seen.insert(host).inserted {
            let state = connections[host]
            let warning = state.map { !$0.acceptsInput && !$0.isReconnecting } ?? false
            result.append(
                MachineSwitcherEntry(
                    kind: .host(host),
                    title: host.rawValue,
                    detail: state?.label ?? "Saved",
                    symbol: warning ? "exclamationmark.circle" : "globe",
                    isActive: false,
                    isWarning: warning
                )
            )
        }
        return result
    }

    public init(entries: [MachineSwitcherEntry]) {
        allEntries = entries
        visibleEntries = entries
        let activeIndex = entries.firstIndex(where: \.isActive) ?? 0
        selection = entries.isEmpty ? nil : activeIndex
        let panel = GlassModal.makePanel(
            title: "Switch Machine",
            size: NSSize(width: DesignTokens.MachineSwitcher.width, height: DesignTokens.Height.modalRow)
        )
        super.init(window: panel)
        panel.delegate = self
        configureContent()
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Presentation and query

    public func present(from parent: NSWindow?, placement: TabPlacement = .sidebar) {
        guard let window else { return }
        if let anchor = parent ?? NSApp.keyWindow, anchor !== window {
            window.setFrameOrigin(Self.origin(for: window.frame.size, in: anchor, placement: placement))
        } else {
            window.center()
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
        fieldRow.updateFillGeometry()
    }

    public func dismiss() {
        closePanel()
    }

    private func closePanel() {
        window?.orderOut(nil)
        onChoose = nil
        if Self.active === self { Self.active = nil }
    }

    /// Just below the sidebar's machine row, touching the sidebar's edge.
    /// The window's top is the same reference in windowed and full screen, so
    /// the panel hangs in the same place in both.
    static func origin(for size: NSSize, in anchor: NSWindow, placement: TabPlacement) -> NSPoint {
        let frame = anchor.frame
        let inset = DesignTokens.Settings.selectionInset
        let x = placement == .right
            ? frame.maxX - inset - size.width
            : frame.minX + inset
        let top = frame.maxY - DesignTokens.MachineSwitcher.topOffset
        return NSPoint(x: x.rounded(), y: (top - size.height).rounded())
    }

    /// Exposed for tests and for the design render: types as the user would.
    public func enter(_ text: String) {
        searchField.stringValue = text
        setQuery(text)
    }

    public var rows: [MachineSwitcherEntry] { visibleEntries }
    public var selectedChoice: MachineSwitcherChoice? {
        guard let selection else { return nil }
        if selection == visibleEntries.count { return .addHost }
        guard visibleEntries.indices.contains(selection) else { return nil }
        switch visibleEntries[selection].kind {
        case .local: return .local
        case .host(let host): return .host(host)
        }
    }

    public func moveSelection(by delta: Int) {
        let total = visibleEntries.count + 1
        guard total > 1 else { return }
        let current = selection ?? (visibleEntries.isEmpty ? nil : 0)
        let next: Int
        if let current {
            next = min(max(0, current + delta), visibleEntries.count)
        } else {
            next = delta > 0 ? visibleEntries.count : 0
        }
        selection = next
        syncSelection()
    }

    @discardableResult
    public func activateSelected() -> MachineSwitcherChoice? {
        guard let choice = selectedChoice else { return nil }
        let completion = onChoose
        closePanel()
        completion?(choice)
        return choice
    }

    public func activateAddHost() {
        let completion = onChoose
        closePanel()
        completion?(.addHost)
    }

    public func hover(row index: Int) {
        guard visibleEntries.indices.contains(index) else { return }
        guard selection != index else { return }
        selection = index
        syncSelection()
    }

    private func setQuery(_ text: String) {
        query = text
        refresh()
    }

    private func filtered(_ entries: [MachineSwitcherEntry]) -> [MachineSwitcherEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        return entries.filter { entry in
            entry.title.localizedCaseInsensitiveContains(trimmed)
                || (entry.detail?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    // MARK: Content

    private func configureContent() {
        guard let panel = window else { return }

        searchField.controlSize = .large
        searchField.placeholderString = "Switch machine or search hosts"
        searchField.delegate = self
        searchField.setAccessibilityLabel("Switch machine")
        searchField.setAccessibilityIdentifier("machine-switcher.field")

        hintLabel.font = DesignTokens.Font.callout
        hintLabel.textColor = DesignTokens.Text.secondary
        hintLabel.alignment = .center
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1
        hintLabel.setAccessibilityIdentifier("machine-switcher.hint")
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        GlassModal.configureList(
            tableView,
            in: scrollView,
            rowHeight: DesignTokens.Height.modalRow,
            identifier: "machine-switcher"
        )
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(activateClickedRow(_:))
        tableView.setAccessibilityLabel("Saved machines")
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.setAccessibilityIdentifier("machine-switcher.rows")

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        slotView.translatesAutoresizingMaskIntoConstraints = false
        slotView.addSubview(hintLabel)
        slotView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            hintLabel.centerXAnchor.constraint(equalTo: slotView.centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: slotView.centerYAnchor),
            hintLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: slotView.leadingAnchor,
                constant: DesignTokens.Space.m
            ),
            hintLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: slotView.trailingAnchor,
                constant: -DesignTokens.Space.m
            ),
            scrollView.leadingAnchor.constraint(equalTo: slotView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: slotView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: slotView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: slotView.bottomAnchor),
        ])

        addHostRow.configureAction(
            title: "Add Remote Host…",
            symbol: "plus",
            isSelected: false,
            highlightRadius: rowCornerRadius
        )
        addHostRow.onHover = { [weak self] in self?.selectAddHost() }
        addHostRow.onClick = { [weak self] in self?.activateAddHost() }
        addHostRow.translatesAutoresizingMaskIntoConstraints = false
        addHostRow.heightAnchor.constraint(equalToConstant: DesignTokens.Height.modalRow).isActive = true
        addHostRow.setAccessibilityIdentifier("machine-switcher.row.add-host")

        stack.setAccessibilityIdentifier("machine-switcher.panel")
        stack.addArrangedSubview(fieldRow.container)
        stack.addArrangedSubview(slotView)
        stack.addArrangedSubview(addHostRow)

        let slotHeight = slotView.heightAnchor.constraint(
            equalToConstant: DesignTokens.Height.modalRow
        )
        slotHeight.isActive = true
        slotHeightConstraint = slotHeight

        GlassModal.install(stack, in: panel)
    }

    private var rowCornerRadius: CGFloat {
        GlassModal.rowCornerRadius(rowHeight: DesignTokens.Height.modalRow)
    }

    private func updatePanelSize() {
        guard let window else { return }
        stack.layoutSubtreeIfNeeded()
        let fitting = stack.fittingSize
        guard fitting.height > 0 else { return }
        let oldTop = window.frame.maxY
        window.setContentSize(
            NSSize(width: DesignTokens.MachineSwitcher.width, height: fitting.height)
        )
        guard window.isVisible else { return }
        var frame = window.frame
        frame.origin.y = oldTop - frame.height
        window.setFrame(frame, display: true)
    }

    private func refresh() {
        visibleEntries = filtered(allEntries)
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selection = allEntries.isEmpty
                ? nil
                : (allEntries.firstIndex(where: \.isActive) ?? 0)
        } else if visibleEntries.isEmpty {
            selection = nil
        } else {
            selection = 0
        }
        let shown = min(max(visibleEntries.count, 1), DesignTokens.MachineSwitcher.visibleRows)
        slotHeightConstraint?.constant = CGFloat(shown) * DesignTokens.Height.modalRow
        scrollView.isHidden = visibleEntries.isEmpty
        hintLabel.isHidden = !visibleEntries.isEmpty
        stack.layoutSubtreeIfNeeded()
        fieldRow.updateFillGeometry()
        scrollView.tile()
        tableView.tile()
        tableView.reloadData()
        syncSelection()
        updatePanelSize()
    }

    private func selectAddHost() {
        guard selection != visibleEntries.count else { return }
        selection = visibleEntries.count
        syncSelection()
    }

    private func syncSelection() {
        if let selection, visibleEntries.indices.contains(selection) {
            tableView.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
            tableView.scrollRowToVisible(selection)
        } else {
            tableView.deselectAll(nil)
        }
        tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: 0..<visibleEntries.count),
            columnIndexes: IndexSet(integer: 0)
        )
        addHostRow.configureAction(
            title: "Add Remote Host…",
            symbol: "plus",
            isSelected: selection == visibleEntries.count,
            highlightRadius: rowCornerRadius
        )
    }

    @objc private func activateClickedRow(_ sender: Any?) {
        let row = tableView.clickedRow
        guard visibleEntries.indices.contains(row) else { return }
        selection = row
        activateSelected()
    }
}

extension MachineSwitcherPanel: NSSearchFieldDelegate {
    public func controlTextDidChange(_ notification: Notification) {
        setQuery(searchField.stringValue)
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            activateSelected()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }
}

extension MachineSwitcherPanel: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        visibleEntries.count
    }

    public func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard visibleEntries.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("MachineSwitcherRow")
        let view = tableView.makeView(withIdentifier: identifier, owner: nil)
            as? MachineSwitcherRowView ?? MachineSwitcherRowView()
        view.identifier = identifier
        view.configure(
            entry: visibleEntries[row],
            isSelected: selection == row,
            highlightRadius: rowCornerRadius
        )
        view.onHover = { [weak self] in self?.hover(row: row) }
        view.onClick = nil
        return view
    }
}

extension MachineSwitcherPanel: NSWindowDelegate {
    public func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }
}

/// One machine row: a leading symbol, the host name, a quiet status, and the
/// checkmark on the active machine. The same view serves the fixed
/// Add Remote Host action row at the bottom of the panel.
private final class MachineSwitcherRowView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let checkView = NSImageView()
    private var isSelectedRow = false
    private var highlightRadius: CGFloat = 0
    private var isWarningRow = false
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.setAccessibilityHidden(true)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = DesignTokens.Font.body
        titleLabel.textColor = DesignTokens.Text.primary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = DesignTokens.Font.body
        detailLabel.textColor = DesignTokens.Text.secondary
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        detailLabel.setContentHuggingPriority(.required, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        checkView.imageScaling = .scaleProportionallyDown
        checkView.contentTintColor = DesignTokens.Text.secondary
        checkView.setAccessibilityHidden(true)
        checkView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(checkView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignTokens.Space.l),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: DesignTokens.Space.xl),
            iconView.heightAnchor.constraint(equalToConstant: DesignTokens.Space.xl),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: DesignTokens.Space.m),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: detailLabel.leadingAnchor,
                constant: -DesignTokens.Space.m
            ),
            detailLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.trailingAnchor.constraint(
                equalTo: checkView.leadingAnchor,
                constant: -DesignTokens.Space.s
            ),
            checkView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.Space.l),
            checkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkView.widthAnchor.constraint(equalToConstant: DesignTokens.Space.xl),
            checkView.heightAnchor.constraint(equalToConstant: DesignTokens.Space.xl),
        ])

        GlassModal.trackHover(in: self)
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The fixed Add Remote Host row is one clickable control; its icon and
        // labels must not swallow the click before mouseUp reaches the row.
        if onClick != nil, super.hitTest(point) != nil { return self }
        return super.hitTest(point)
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?()
    }

    override func mouseUp(with event: NSEvent) {
        if let onClick {
            onClick()
        } else {
            super.mouseUp(with: event)
        }
    }

    func configure(entry: MachineSwitcherEntry, isSelected: Bool, highlightRadius: CGFloat) {
        titleLabel.stringValue = entry.title
        detailLabel.stringValue = entry.detail ?? ""
        detailLabel.isHidden = entry.detail == nil
        iconView.image = symbol(entry.symbol)
        isWarningRow = entry.isWarning
        checkView.image = entry.isActive ? symbol("checkmark") : nil
        toolTip = [entry.title, entry.detail].compactMap { $0 }.joined(separator: " · ")
        self.highlightRadius = highlightRadius
        isSelectedRow = isSelected
        setAccessibilityLabel([entry.title, entry.detail].compactMap { $0 }.joined(separator: ", "))
        applyColors()
        applySelectionFill(isSelected)
    }

    func configureAction(
        title: String,
        symbol name: String,
        isSelected: Bool,
        highlightRadius: CGFloat
    ) {
        titleLabel.stringValue = title
        detailLabel.stringValue = ""
        detailLabel.isHidden = true
        iconView.image = symbol(name)
        isWarningRow = false
        checkView.image = nil
        toolTip = title
        self.highlightRadius = highlightRadius
        isSelectedRow = isSelected
        setAccessibilityLabel(title)
        applyColors()
        applySelectionFill(isSelected)
    }

    private func symbol(_ name: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Font.body.pointSize,
            weight: .regular
        )
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    private func applyColors() {
        iconView.contentTintColor = isWarningRow
            ? DesignTokens.Color.settingsStatusFailed
            : DesignTokens.Text.secondary
        detailLabel.textColor = isWarningRow
            ? DesignTokens.Color.settingsStatusFailed
            : DesignTokens.Text.secondary
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
        applySelectionFill(isSelectedRow)
    }

    private func applySelectionFill(_ isSelected: Bool) {
        GlassModal.applySelection(to: self, isSelected: isSelected, radius: highlightRadius)
    }
}
