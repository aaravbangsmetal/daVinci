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

    /// The typed row names the exact SSH destination. A saved row shows the
    /// host's name; the view adds the quiet "saved" label beside it.
    public var title: String {
        switch self {
        case let .connect(host): "SSH to \u{201C}\(host.rawValue)\u{201D}"
        case let .saved(machine): machine.host.displayName
        }
    }

    public var isSaved: Bool {
        if case .saved = self { return true }
        return false
    }
}

/// File › Add Remote Host… opens this compact quick-connect panel instead of a
/// form sheet. The field accepts exactly what the SSH transport accepts as a
/// destination: a saved host name, `host`, `user@host`, `user@host:port`,
/// `user@[v6]:port`, optionally as an `ssh://` URL. Returns connect, Escape and
/// clicking away dismiss, and the keyboard can reach every row.
@MainActor
public final class QuickConnectPanel: NSWindowController {
    /// One typed destination plus at most five saved matches keeps the panel a
    /// menu rather than a list.
    private static let maximumSavedRows = 5
    private static let emptyHint = "Type an SSH destination, like user@host:22"
    private static let invalidHint =
        "Not an SSH destination. Use user@host or ssh://user@host:port"
    private static var active: QuickConnectPanel?

    private let stack = NSStackView()
    private let searchField = NSSearchField()
    private let fieldContainer = NSView()
    private let fieldFill = NSBox()
    private let hintLabel = NSTextField(labelWithString: "")
    private let slotView = NSView()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private var slotHeightConstraint: NSLayoutConstraint?
    private var savedMachines: [SavedMachine]
    private var query = ""

    private var onConnect: ((SavedMachine) -> Void)?

    public private(set) var rows: [QuickConnectRow] = []
    public private(set) var selection = 0
    public private(set) var hint: String?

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

    deinit {
        NotificationCenter.default.removeObserver(self)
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
        alignFieldEditorText()
        updateFieldFillGeometry()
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

    /// The field row's height, which its fill spans. The panel's corner
    /// radius is derived from it so the outer and inner shapes stay
    /// concentric.
    public var fieldHeight: CGFloat { DesignTokens.Height.quickConnectField }

    /// The outer radius: the field's half-height plus the panel padding.
    public var outerCornerRadius: CGFloat {
        fieldHeight / 2 + contentInset
    }

    /// The panel padding: the inset of the field and of every row from the
    /// panel's edge. Field and rows share it, so their edges line up.
    public var contentInset: CGFloat { DesignTokens.Space.m }

    /// The selected row's corner radius, concentric with the panel's corner:
    /// the outer radius minus the row's inset. A row shorter than twice that
    /// radius is capped at its half-height, so the fill stays a capsule.
    public var rowCornerRadius: CGFloat {
        min(outerCornerRadius - contentInset, DesignTokens.Height.quickConnectRow / 2)
    }

    /// Exposed for tests: the field fill's and a row's frames in the panel
    /// content's coordinates.
    public var fieldFrameInPanel: NSRect {
        stack.layoutSubtreeIfNeeded()
        return fieldFill.convert(fieldFill.bounds, to: stack)
    }

    public func rowFrameInPanel(_ index: Int) -> NSRect? {
        stack.layoutSubtreeIfNeeded()
        guard let view = tableView.view(atColumn: 0, row: index, makeIfNecessary: true) else {
            return nil
        }
        return view.convert(view.bounds, to: stack)
    }

    /// Exposed for tests: the corner radius a row's fill is drawn with.
    public func rowFillRadius(_ index: Int) -> CGFloat? {
        tableView.view(atColumn: 0, row: index, makeIfNecessary: true)?.layer?.cornerRadius
    }

    public var fieldFocusRingType: NSFocusRingType { searchField.focusRingType }

    public var fieldControlSize: NSControl.ControlSize { searchField.controlSize }
    /// The hint is one centred line, never trailing-aligned.
    public var hintAlignment: NSTextAlignment { hintLabel.alignment }
    /// The reserved slot height: one row when empty, one row per result.
    public var rowSlotHeight: CGFloat { slotHeightConstraint?.constant ?? 0 }

    public func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        selection = min(max(0, selection + delta), rows.count - 1)
        syncSelection()
    }

    /// Pointer hover selects a row, as a macOS menu does.
    public func hover(row index: Int) {
        guard rows.indices.contains(index), selection != index else { return }
        selection = index
        syncSelection()
    }

    /// Exposed for tests: the live row view tracks the pointer.
    public func rowHasTrackingArea(_ index: Int) -> Bool {
        guard let view = tableView.view(atColumn: 0, row: index, makeIfNecessary: true) else {
            return false
        }
        return !view.trackingAreas.isEmpty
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
    public var contentView: NSView? { stack }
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
        var newRows: [QuickConnectRow] = []
        var newHint: String?

        if trimmed.isEmpty {
            newHint = Self.emptyHint
        } else if let candidate = Self.machine(fromDestination: query) {
            newRows.append(.connect(candidate.host))
            sameLineSavedMatches(trimmed)
                .prefix(Self.maximumSavedRows)
                .forEach { newRows.append(.saved($0)) }
            newHint = nil
        } else {
            newHint = Self.invalidHint
        }

        rows = newRows
        hint = newHint
        selection = 0
        refresh()
    }

    /// Saved hosts whose name or SSH destination contains the typed text.
    private func sameLineSavedMatches(_ text: String) -> [SavedMachine] {
        savedMachines.filter { machine in
            let name = machine.host.displayName
            let destination = machine.host.sshDestination
            return name.range(of: text, options: .caseInsensitive) != nil
                || destination.range(of: text, options: .caseInsensitive) != nil
        }
    }

    // MARK: Content

    private func configureContent() {
        guard let panel = window else { return }

        searchField.controlSize = .large
        searchField.focusRingType = .none
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.placeholderString = "user@host or a saved host"
        searchField.delegate = self
        searchField.setAccessibilityLabel("Quick connect destination")
        searchField.setAccessibilityIdentifier("quick-connect.field")
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(searchFieldDidBeginEditing(_:)),
            name: NSControl.textDidBeginEditingNotification,
            object: searchField
        )

        // The background is a system box instead of the search field's layer,
        // so its dynamic token resolves in the appearance it is drawn in.
        // A borderless search field draws no bezel and fits only its text
        // line, so a fill sized to it read as a short second box inside the
        // panel. The fill is the one field shape: it spans the whole field
        // row, and the field sits centred on it.
        fieldFill.boxType = .custom
        fieldFill.titlePosition = .noTitle
        fieldFill.borderWidth = 0
        fieldFill.fillColor = DesignTokens.Fill.field
        fieldFill.cornerRadius = DesignTokens.Height.quickConnectField / 2
        fieldFill.translatesAutoresizingMaskIntoConstraints = false
        fieldFill.setAccessibilityElement(false)
        fieldFill.setAccessibilityIdentifier("quick-connect.field.fill")

        // Auto Layout aligns a view's alignment rect, and a search field's is
        // inside its visible frame. Offset the constraints by those insets so
        // the field's visible frame spans the row's width and the fill keeps
        // the same width as the panel's other content.
        fieldContainer.translatesAutoresizingMaskIntoConstraints = false
        fieldContainer.addSubview(fieldFill)
        fieldContainer.addSubview(searchField)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        let fieldInsets = searchField.alignmentRectInsets
        NSLayoutConstraint.activate([
            fieldFill.leadingAnchor.constraint(equalTo: fieldContainer.leadingAnchor),
            fieldFill.trailingAnchor.constraint(equalTo: fieldContainer.trailingAnchor),
            fieldFill.topAnchor.constraint(equalTo: fieldContainer.topAnchor),
            fieldFill.bottomAnchor.constraint(equalTo: fieldContainer.bottomAnchor),
            searchField.leadingAnchor.constraint(
                equalTo: fieldContainer.leadingAnchor,
                constant: fieldInsets.left
            ),
            searchField.trailingAnchor.constraint(
                equalTo: fieldContainer.trailingAnchor,
                constant: -fieldInsets.right
            ),
            searchField.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
            fieldContainer.heightAnchor.constraint(
                equalToConstant: DesignTokens.Height.quickConnectField
            ),
        ])

        hintLabel.font = DesignTokens.Font.callout
        hintLabel.textColor = DesignTokens.Text.secondary
        hintLabel.alignment = .center
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1
        hintLabel.setAccessibilityIdentifier("quick-connect.hint")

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
        scrollView.setAccessibilityIdentifier("quick-connect.rows")

        // One row slot is always reserved. The hint and the results share it,
        // so an empty panel and a one-result panel are exactly as tall.
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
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

        stack.orientation = .vertical
        stack.alignment = .width
        stack.distribution = .fill
        stack.spacing = DesignTokens.Space.m
        stack.edgeInsets = NSEdgeInsets(
            top: contentInset,
            left: contentInset,
            bottom: contentInset,
            right: contentInset
        )
        stack.setAccessibilityIdentifier("quick-connect.panel")
        stack.addArrangedSubview(fieldContainer)
        stack.addArrangedSubview(slotView)
        stack.widthAnchor.constraint(
            equalToConstant: DesignTokens.QuickConnect.width
        ).isActive = true

        let slotHeight = slotView.heightAnchor.constraint(
            equalToConstant: DesignTokens.Height.quickConnectRow
        )
        slotHeight.isActive = true
        slotHeightConstraint = slotHeight

        let surface = GlassSurface.makePanel(
            content: stack,
            cornerRadius: outerCornerRadius,
            cornerCurve: .continuous
        )
        panel.contentView = surface
    }

    /// Keep the panel's top edge fixed while typing grows or shrinks the list,
    /// so it never jumps away from the window it is anchored to.
    private func updatePanelSize() {
        guard let window else { return }
        stack.layoutSubtreeIfNeeded()
        let fitting = stack.fittingSize
        guard fitting.height > 0 else { return }
        let oldTop = window.frame.maxY
        window.setContentSize(
            NSSize(width: DesignTokens.QuickConnect.width, height: fitting.height)
        )
        guard window.isVisible else { return }
        var frame = window.frame
        frame.origin.y = oldTop - frame.height
        window.setFrame(frame, display: true)
    }

    private func refresh() {
        slotHeightConstraint?.constant =
            CGFloat(max(1, rows.count)) * DesignTokens.Height.quickConnectRow
        scrollView.isHidden = rows.isEmpty
        hintLabel.stringValue = hint ?? ""
        hintLabel.isHidden = hint == nil
        stack.layoutSubtreeIfNeeded()
        updateFieldFillGeometry()
        scrollView.tile()
        tableView.tile()
        tableView.reloadData()
        syncSelection()
        updatePanelSize()
    }

    /// The fill spans the field row, so its ends stay a half-height capsule
    /// of the row it fills.
    private func updateFieldFillGeometry() {
        let height = fieldContainer.bounds.height > 0
            ? fieldContainer.bounds.height
            : DesignTokens.Height.quickConnectField
        let radius = height / 2
        if abs(fieldFill.cornerRadius - radius) > 0.01 {
            fieldFill.cornerRadius = radius
        }
    }

    /// A borderless search field places its field editor on the whole frame,
    /// so the editable text and the placeholder lose the cell's search-text
    /// inset. Apply the text rect AppKit already computes for the cell, which
    /// starts after the magnifier.
    private func alignFieldEditorText() {
        guard let cell = searchField.cell as? NSSearchFieldCell,
              let editor = searchField.currentEditor() as? NSTextView
        else { return }
        let textRect = cell.searchTextRect(forBounds: searchField.bounds)
        let inset = NSSize(width: textRect.minX, height: textRect.minY)
        if editor.textContainerInset != inset {
            editor.textContainerInset = inset
        }
    }

    @objc private func searchFieldDidBeginEditing(_ notification: Notification) {
        alignFieldEditorText()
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
        view.configure(
            row: rows[row],
            isSelected: row == selection,
            highlightRadius: rowCornerRadius
        )
        view.onHover = { [weak self] in self?.hover(row: row) }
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

/// One single-line result: the title, a quiet "saved" label for a saved host,
/// and the Return affordance on the selected row.
private final class QuickConnectRowView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let savedLabel = NSTextField(labelWithString: "saved")
    private let returnView = NSImageView()
    private var isSelectedRow = false
    private var highlightRadius: CGFloat = 0
    var onHover: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        titleLabel.font = DesignTokens.Font.body
        titleLabel.textColor = DesignTokens.Text.primary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        savedLabel.font = DesignTokens.Font.body
        savedLabel.textColor = DesignTokens.Text.secondary
        savedLabel.maximumNumberOfLines = 1
        savedLabel.setContentHuggingPriority(.required, for: .horizontal)
        savedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let text = NSStackView(views: [titleLabel, savedLabel])
        text.orientation = .horizontal
        text.alignment = .centerY
        text.spacing = DesignTokens.Space.s
        text.translatesAutoresizingMaskIntoConstraints = false
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(text)

        let configuration = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Font.body.pointSize,
            weight: .regular
        )
        returnView.image = NSImage(
            systemSymbolName: "return",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(configuration)
        returnView.contentTintColor = DesignTokens.Text.secondary
        returnView.imageScaling = .scaleProportionallyDown
        returnView.setAccessibilityHidden(true)
        returnView.translatesAutoresizingMaskIntoConstraints = false
        returnView.setContentHuggingPriority(.required, for: .horizontal)
        returnView.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(returnView)

        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: DesignTokens.Space.l
            ),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            returnView.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: -DesignTokens.Space.l
            ),
            returnView.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(
                lessThanOrEqualTo: returnView.leadingAnchor,
                constant: -DesignTokens.Space.s
            ),
        ])

        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?()
    }

    func configure(row: QuickConnectRow, isSelected: Bool, highlightRadius: CGFloat) {
        titleLabel.stringValue = row.title
        savedLabel.isHidden = !row.isSaved
        self.highlightRadius = highlightRadius
        isSelectedRow = isSelected
        returnView.isHidden = !isSelected
        if case .connect = row {
            setAccessibilityIdentifier("quick-connect.row.connect")
        } else {
            setAccessibilityIdentifier("quick-connect.row.saved")
        }
        setAccessibilityLabel(row.isSaved ? "\(row.title), saved" : row.title)
        layer?.cornerRadius = highlightRadius
        layer?.cornerCurve = .continuous
        applySelectionFill(isSelected)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySelectionFill(isSelectedRow)
    }

    private func applySelectionFill(_ isSelected: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isSelected
                ? DesignTokens.Fill.selected.cgColor
                : NSColor.clear.cgColor
        }
    }
}
