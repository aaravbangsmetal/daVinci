import AppKit
import Foundation

/// One result in the quick-connect panel: a destination typed into the field
/// or an SSH host the user saved before.
public enum QuickConnectRow: Equatable, Sendable {
    case connect(MachineHost)
    case saved(SavedMachine)

    /// What connecting to this row would open.
    public var machine: SavedMachine {
        switch self {
        case let .connect(host): SavedMachine(host: host, identityFile: nil)
        case let .saved(machine): machine
        }
    }

    /// The row's leading symbol. A typed destination is one network hop; a
    /// saved host is a machine the app already knows.
    public var symbolName: String {
        switch self {
        case .connect: "network"
        case .saved: "server.rack"
        }
    }

    public var title: String {
        switch self {
        case let .connect(host): "Connect to \"\(host.rawValue)\""
        case let .saved(machine): machine.host.rawValue
        }
    }

    public var subtitle: String {
        switch self {
        case let .connect(host):
            var text = host.sshDestination
            if let port = host.port { text += ":\(port)" }
            return text
        case .saved: return "Saved host"
        }
    }
}

/// File › Add Remote Host… opens this compact quick-connect panel instead of a
/// form sheet. The field accepts exactly what the SSH transport accepts as a
/// destination: a saved host name, `host`, `user@host`, `user@host:port`,
/// `user@[v6]:port`, optionally as an `ssh://` URL. Returns connect, Escape and
/// clicking away dismiss, and the keyboard can reach every row.
@MainActor
public final class QuickConnectPanel: NSWindowController {
    /// Six two-line rows is the most the panel shows without becoming a list.
    private static let maximumRows = 6
    private static var active: QuickConnectPanel?

    private let content = NSView()
    private let searchField = NSSearchField()
    private let captionLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private var listHeightConstraint: NSLayoutConstraint?
    private var captionHeightConstraint: NSLayoutConstraint?
    private var listBelowFieldConstraint: NSLayoutConstraint?
    private var listBelowCaptionConstraint: NSLayoutConstraint?
    private var savedMachines: [SavedMachine]
    private var query = ""

    private var onConnect: ((SavedMachine) -> Void)?

    public private(set) var rows: [QuickConnectRow] = []
    public private(set) var selection = 0
    public private(set) var caption: String?

    /// Shows the panel for the menu action or the command palette. Saved hosts
    /// are read off the main thread so the panel opens at once and fills in.
    public static func present(
        from parent: NSWindow?,
        onConnect: @escaping @MainActor (SavedMachine) -> Void
    ) {
        active?.closePanel()
        let panel = QuickConnectPanel(savedMachines: [])
        panel.onConnect = onConnect
        active = panel
        panel.present(from: parent)
        Task { [weak panel] in
            let machines = await Task.detached(priority: .userInitiated) {
                SavedMachineStore.load()
            }.value
            panel?.setSavedMachines(machines)
        }
    }

    /// Parses what a user types. This is the same validation the SSH transport
    /// applies; the text is never passed through a shell or built into one.
    public static func machine(fromDestination text: String) -> SavedMachine? {
        var raw = text.trimmingCharacters(in: .whitespaces)
        if raw.lowercased().hasPrefix("ssh://") { raw = String(raw.dropFirst("ssh://".count)) }
        if raw.hasSuffix("/") { raw.removeLast() }
        guard let host = MachineHost(rawValue: raw),
              RemoteSSHHost(host.sshDestination) != nil
        else { return nil }
        return SavedMachine(host: host, identityFile: nil)
    }

    public init(savedMachines: [SavedMachine] = []) {
        self.savedMachines = savedMachines
        let panel = QuickConnectWindow(
            contentRect: NSRect(
                x: 0, y: 0,
                width: DesignTokens.QuickConnect.width,
                height: DesignTokens.Height.row
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.title = "Quick Connect"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        super.init(window: panel)
        panel.delegate = self
        configureContent()
        rebuild()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Presentation

    /// Anchor below the key window's top so the panel hangs over the pane, or
    /// centre it on the screen when the action ran without a window.
    public func present(from parent: NSWindow?) {
        guard let window else { return }
        if let anchor = parent ?? NSApp.keyWindow, anchor !== window {
            window.setFrameOrigin(Self.origin(for: window.frame.size, below: anchor))
        } else {
            window.center()
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
    }

    static func origin(for size: NSSize, below anchor: NSWindow) -> NSPoint {
        let frame = anchor.frame
        let contentTop = frame.minY + anchor.contentLayoutRect.maxY
        return NSPoint(
            x: (frame.midX - size.width / 2).rounded(),
            y: (contentTop - DesignTokens.QuickConnect.topOffset - size.height).rounded()
        )
    }

    public func dismiss() {
        closePanel()
    }

    private func closePanel() {
        window?.orderOut(nil)
        onConnect = nil
        if Self.active === self { Self.active = nil }
    }

    // MARK: Query and rows

    /// Exposed for tests: types `text` as the user would.
    public func enter(_ text: String) {
        searchField.stringValue = text
        setQuery(text)
    }

    public var selectedRow: QuickConnectRow? {
        rows.indices.contains(selection) ? rows[selection] : nil
    }

    public var placeholder: String { searchField.placeholderString ?? "" }

    public func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        selection = min(max(0, selection + delta), rows.count - 1)
        syncSelection()
    }

    /// Connect to the selected row. Returns the machine so tests can assert the
    /// choice without opening a window.
    @discardableResult
    public func activateSelected() -> SavedMachine? {
        guard rows.indices.contains(selection) else { return nil }
        let machine = rows[selection].machine
        let completion = onConnect
        closePanel()
        completion?(machine)
        return machine
    }

    /// Exposed for tests and for the design render: the content the glass
    /// wraps. The panel is never shown by these callers.
    public var contentView: NSView? { content }
    public var contentSize: NSSize { window?.contentView?.fittingSize ?? .zero }

    private func setQuery(_ text: String) {
        query = text
        rebuild()
    }

    private func setSavedMachines(_ machines: [SavedMachine]) {
        savedMachines = machines
        rebuild()
    }

    private func rebuild() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let candidate = Self.machine(fromDestination: query)
        var newRows: [QuickConnectRow] = []
        if let candidate { newRows.append(.connect(candidate.host)) }
        newRows.append(contentsOf: savedMachines.map(QuickConnectRow.saved))
        rows = Array(newRows.prefix(Self.maximumRows))

        if let saved = matchingSavedHost(trimmed),
           let index = rows.firstIndex(of: .saved(saved))
        {
            selection = index
        } else {
            selection = 0
        }

        if trimmed.isEmpty || candidate != nil {
            caption = nil
        } else {
            caption = "Enter a host like user@host or ssh://user@host."
        }
        refresh()
    }

    private func matchingSavedHost(_ text: String) -> SavedMachine? {
        guard !text.isEmpty else { return nil }
        return savedMachines.first { machine in
            let host = machine.host
            return host.rawValue.caseInsensitiveCompare(text) == .orderedSame
                || host.sshDestination.caseInsensitiveCompare(text) == .orderedSame
                || host.displayName.caseInsensitiveCompare(text) == .orderedSame
        }
    }

    // MARK: Content

    private func configureContent() {
        guard let panel = window else { return }
        let surface = GlassSurface.makePanel(
            content: content,
            cornerRadius: DesignTokens.Radius.overlay
        )
        panel.contentView = surface

        content.setAccessibilityIdentifier("quick-connect.panel")
        content.widthAnchor.constraint(equalToConstant: DesignTokens.QuickConnect.width).isActive = true

        searchField.placeholderString = "ssh://user@host, user@host, or a saved host"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setAccessibilityLabel("Quick connect destination")
        searchField.setAccessibilityIdentifier("quick-connect.field")

        captionLabel.font = DesignTokens.Font.caption1
        captionLabel.textColor = DesignTokens.Text.secondary
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.maximumNumberOfLines = 1
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.setAccessibilityIdentifier("quick-connect.caption")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("quick-connect"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.rowHeight = DesignTokens.Height.quickConnectRow
        tableView.intercellSpacing = .zero
        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.refusesFirstResponder = true
        tableView.focusRingType = .none
        tableView.target = self
        tableView.action = #selector(activateClickedRow(_:))
        tableView.setAccessibilityLabel("Quick connect results")

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.setAccessibilityIdentifier("quick-connect.rows")

        content.addSubview(searchField)
        content.addSubview(captionLabel)
        content.addSubview(scrollView)

        let space = DesignTokens.Space.self
        let listHeight = scrollView.heightAnchor.constraint(equalToConstant: 0)
        let captionHeight = captionLabel.heightAnchor.constraint(equalToConstant: 0)
        let listBelowField = scrollView.topAnchor.constraint(
            equalTo: searchField.bottomAnchor,
            constant: space.s
        )
        let listBelowCaption = scrollView.topAnchor.constraint(
            equalTo: captionLabel.bottomAnchor,
            constant: space.xs
        )
        self.listHeightConstraint = listHeight
        self.captionHeightConstraint = captionHeight
        self.listBelowFieldConstraint = listBelowField
        self.listBelowCaptionConstraint = listBelowCaption
        listBelowCaption.isActive = false
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: space.l),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: space.l),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -space.l),

            captionLabel.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: space.xs),
            captionLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: space.l),
            captionLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -space.l),
            captionHeight,

            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -space.m),
            listHeight,
            listBelowField,
        ])
    }

    /// Keep the panel's top edge fixed while typing grows or shrinks the list,
    /// so it never jumps away from the window it is anchored to.
    private func updatePanelSize() {
        guard let window else { return }
        content.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        guard fitting.height > 0 else { return }
        let oldTop = window.frame.maxY
        window.setContentSize(NSSize(width: DesignTokens.QuickConnect.width, height: fitting.height))
        guard window.isVisible else { return }
        var frame = window.frame
        frame.origin.y = oldTop - frame.height
        window.setFrame(frame, display: true)
    }

    private func refresh() {
        let listHeight = CGFloat(rows.count) * DesignTokens.Height.quickConnectRow
        listHeightConstraint?.constant = listHeight
        scrollView.isHidden = rows.isEmpty
        captionLabel.stringValue = caption ?? ""
        let hasCaption = caption != nil
        captionLabel.isHidden = !hasCaption
        captionHeightConstraint?.constant = hasCaption ? captionLabel.intrinsicContentSize.height : 0
        listBelowFieldConstraint?.isActive = !hasCaption
        listBelowCaptionConstraint?.isActive = hasCaption
        content.layoutSubtreeIfNeeded()
        scrollView.tile()
        tableView.tile()
        tableView.reloadData()
        syncSelection()
        updatePanelSize()
    }

    private func syncSelection() {
        guard !rows.isEmpty else {
            tableView.deselectAll(nil)
            return
        }
        tableView.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
        tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: 0..<rows.count),
            columnIndexes: IndexSet(integer: 0)
        )
        tableView.scrollRowToVisible(selection)
        _ = tableView.view(atColumn: 0, row: selection, makeIfNecessary: true)
    }

    @objc private func activateClickedRow(_ sender: Any?) {
        let row = tableView.clickedRow
        guard rows.indices.contains(row) else { return }
        selection = row
        activateSelected()
    }
}

// MARK: - Field delegate

extension QuickConnectPanel: NSSearchFieldDelegate {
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

// MARK: - Table

extension QuickConnectPanel: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    public func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("QuickConnectRow")
        let view = tableView.makeView(withIdentifier: identifier, owner: nil)
            as? QuickConnectRowView ?? QuickConnectRowView()
        view.identifier = identifier
        view.configure(row: rows[row], isSelected: row == selection)
        return view
    }
}

// MARK: - Window and row

extension QuickConnectPanel: NSWindowDelegate {
    public func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }
}

/// Borderless panels refuse key status by default; this one needs it for its
/// search field.
private final class QuickConnectWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// One two-line result: symbol, title, destination or "Saved host", and the
/// Return affordance on the quiet selected row.
private final class QuickConnectRowView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let enterLabel = NSTextField(labelWithString: "\u{21A9}")
    private var isSelectedRow = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        titleLabel.font = DesignTokens.Font.body
        titleLabel.textColor = DesignTokens.Text.primary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = DesignTokens.Font.caption1
        subtitleLabel.textColor = DesignTokens.Text.secondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        iconView.contentTintColor = DesignTokens.Text.secondary
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setAccessibilityHidden(true)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        enterLabel.font = DesignTokens.Font.mono
        enterLabel.textColor = DesignTokens.Text.secondary
        enterLabel.setContentHuggingPriority(.required, for: .horizontal)
        enterLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let text = NSStackView(views: [titleLabel, subtitleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = DesignTokens.Space.xxs
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [iconView, text, enterLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = DesignTokens.Space.m
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        let space = DesignTokens.Space.self
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: space.l),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -space.l),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: space.xs),
            row.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -space.xs),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: DesignTokens.Icon.sidebar),
            iconView.heightAnchor.constraint(equalToConstant: DesignTokens.Icon.sidebar),
        ])
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(row: QuickConnectRow, isSelected: Bool) {
        titleLabel.stringValue = row.title
        subtitleLabel.stringValue = row.subtitle
        let config = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Icon.sidebar,
            weight: .regular
        )
        iconView.image = NSImage(systemSymbolName: row.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        isSelectedRow = isSelected
        enterLabel.isHidden = !isSelected
        if case .connect = row {
            setAccessibilityIdentifier("quick-connect.row.connect")
        } else {
            setAccessibilityIdentifier("quick-connect.row.saved")
        }
        setAccessibilityLabel("\(row.title), \(row.subtitle)")
        applySelectionFill(isSelected)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySelectionFill(isSelectedRow)
    }

    private func applySelectionFill(_ isSelected: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isSelected
                ? DesignTokens.Color.settingsSelection.cgColor
                : NSColor.clear.cgColor
        }
    }
}
