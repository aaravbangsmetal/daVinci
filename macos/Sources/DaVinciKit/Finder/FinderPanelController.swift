import AppKit
import Foundation

/// The ⌘K command palette: one field over a `FinderSource` snapshot.
///
/// The panel owns no workspace state. `present` asks the source for a fresh
/// snapshot, every keystroke recomputes the list from the immutable index, and
/// choosing a row calls back once. Escape or choosing a row closes it.
@MainActor
public final class FinderPanelController: NSWindowController {
    /// Menu actions without an explicit target reach this shared panel.
    public static let shared = FinderPanelController()

    public weak var source: (any FinderSource)? {
        didSet { reloadItems() }
    }

    /// The live bindings the command rows display. Assigning a new registry
    /// refreshes the snapshot so a rebind cannot leave the old chord on screen.
    public var shortcuts: ShortcutRegistry = .defaults {
        didSet { reloadItems() }
    }

    /// Turns the typed text into a connect row when it looks like an SSH
    /// destination. The host supplies this so the finder stays independent of
    /// the machine registry.
    public var connectionCandidate: ((String) -> FinderItem?)?

    public private(set) var model = FinderModel(items: FinderCommandCatalog.items)

    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()

    private let surface: NSView
    private let paletteContent: NSView
    private let emptyState = NSStackView()
    private let footer = NSTextField(labelWithString: "")

    public init() {
        let panel = PalettePanel(
            contentRect: NSRect(
                x: 0, y: 0,
                width: DesignTokens.Palette.width,
                height: DesignTokens.Palette.height
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.title = "Command Palette"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let content = NSView()
        self.paletteContent = content
        self.surface = GlassSurface.makePanel(
            content: content,
            cornerRadius: DesignTokens.Radius.palette,
            interactive: true
        )
        super.init(window: panel)
        panel.delegate = self
        configureContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Presentation

    /// Open the panel, rebuild from the source and focus the field.
    public func present(from parent: NSWindow? = nil) {
        reloadItems()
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

    /// Top centre of the anchor, a fixed gap below its titlebar and toolbar.
    static func origin(for size: NSSize, below anchor: NSWindow) -> NSPoint {
        let frame = anchor.frame
        let contentTop = frame.minY + anchor.contentLayoutRect.maxY
        return NSPoint(
            x: (frame.midX - size.width / 2).rounded(),
            y: (contentTop - DesignTokens.Palette.topOffset - size.height).rounded()
        )
    }

    public func dismiss() {
        window?.orderOut(nil)
    }

    /// Menu action. `MainMenuBuilder` targets this method with ⌘K.
    @objc public func showFinder(_ sender: Any?) {
        present()
    }

    // MARK: Query and selection

    /// Ask the source for a snapshot, clear the field and select the first row.
    public func reloadItems() {
        model.setConnectionCandidate(nil)
        model.setItems(source?.finderItems() ?? FinderCommandCatalog.items(shortcuts: shortcuts))
        model.setQuery("")
        searchField.stringValue = ""
        reload()
    }

    public func updateQuery(_ query: String) {
        model.setQuery(query)
        model.setConnectionCandidate(connectionCandidate?(query))
        reload()
    }

    public func moveSelection(by delta: Int) {
        model.moveSelection(by: delta)
        syncSelection()
    }

    public func select(row: Int) {
        model.select(row)
        syncSelection()
    }

    /// Act on the selected row. Returns true when the host applied it.
    @discardableResult
    public func activateSelected() -> Bool {
        guard let result = model.selectedResult else { return false }
        return activate(result)
    }

    @discardableResult
    public func activate(_ result: FinderResult) -> Bool {
        guard let source, source.performFinderAction(result.item.action) else {
            return false
        }
        dismiss()
        return true
    }

    private func reload() {
        emptyState.isHidden = !model.results.isEmpty
        tableView.reloadData()
        syncSelection()
    }

    private func syncSelection() {
        guard !model.results.isEmpty else {
            tableView.deselectAll(nil)
            return
        }
        tableView.selectRowIndexes(IndexSet(integer: model.selection), byExtendingSelection: false)
        tableView.scrollRowToVisible(model.selection)
    }

    // MARK: Content

    /// The content the glass wraps, for the hierarchy checks.
    var glassContent: NSView { paletteContent }
    /// The panel's glass surface, for the hierarchy checks.
    var glassSurface: NSView { surface }

    private func configureContent() {
        guard let panel = window else { return }

        panel.contentView = surface
        let content = paletteContent

        searchField.placeholderString = "Search commands, panes, tabs and directories"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setAccessibilityLabel("Command palette search")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("palette"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.rowHeight = DesignTokens.Height.paletteRow
        tableView.intercellSpacing = .zero
        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.focusRingType = .none
        tableView.target = self
        tableView.action = #selector(activateClickedRow(_:))
        tableView.setAccessibilityLabel("Command palette results")

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        configureEmptyState()

        footer.attributedStringValue = Self.footerText()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.setAccessibilityLabel("Up and Down to move, Return to open, Escape to close")

        for view in [searchField, scrollView, emptyState, footer] as [NSView] {
            content.addSubview(view)
        }

        let space = DesignTokens.Space.self
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: space.l),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: space.l),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -space.l),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: space.m),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -space.m),

            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: space.l),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -space.l),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -space.m),

            emptyState.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -space.huge),
        ])

        reload()
    }

    /// No-results state: symbol, title and one caption. There is no action to
    /// offer, so there is no button.
    private func configureEmptyState() {
        let config = NSImage.SymbolConfiguration(pointSize: DesignTokens.Icon.emptyState, weight: .regular)
        let symbol = NSImageView(
            image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) ?? NSImage()
        )
        symbol.contentTintColor = DesignTokens.Text.secondary
        let title = NSTextField(labelWithString: "No Results")
        title.font = DesignTokens.Font.title1
        title.textColor = DesignTokens.Text.primary
        let caption = NSTextField(labelWithString: "Try a different search.")
        caption.font = DesignTokens.Font.caption1
        caption.textColor = DesignTokens.Text.secondary

        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = DesignTokens.Space.m
        for view in [symbol, title, caption] { emptyState.addArrangedSubview(view) }
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        emptyState.isHidden = true
    }

    private static func footerText() -> NSAttributedString {
        let hints: [(String, String)] = [
            ("\u{2191}\u{2193}", "Move"),
            ("\u{21A9}", "Open"),
            ("\u{238B}", "Close"),
        ]
        let text = NSMutableAttributedString()
        for (index, hint) in hints.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "    ")) }
            text.append(NSAttributedString(string: hint.0, attributes: [
                .font: DesignTokens.Font.caption1,
                .foregroundColor: DesignTokens.Text.secondary,
            ]))
            text.append(NSAttributedString(string: " " + hint.1, attributes: [
                .font: DesignTokens.Font.caption1,
                .foregroundColor: DesignTokens.Text.tertiary,
            ]))
        }
        return text
    }

    @objc private func activateClickedRow(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        select(row: row)
        _ = activateSelected()
    }
}

extension FinderPanelController: NSSearchFieldDelegate {
    public func controlTextDidChange(_ notification: Notification) {
        updateQuery(searchField.stringValue)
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
            _ = activateSelected()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }
}

extension FinderPanelController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        model.results.count
    }

    public func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard model.results.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("FinderRow")
        let view = tableView.makeView(withIdentifier: identifier, owner: nil)
            as? FinderRowView ?? FinderRowView()
        view.identifier = identifier
        view.configure(with: model.results[row])
        return view
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        if row >= 0 {
            model.select(row)
        }
    }
}

extension FinderPanelController: NSWindowDelegate {
    public func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }
}

/// Borderless panels refuse key status by default; the palette needs it for
/// its search field.
private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// One 28 pt row: the title with matched runs emphasised, and the shortcut
/// glyphs right-aligned. No kind column and no subtitle.
@MainActor
private final class FinderRowView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)

        titleLabel.font = DesignTokens.Font.body
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        shortcutLabel.font = DesignTokens.Font.body
        shortcutLabel.textColor = DesignTokens.Text.secondary
        shortcutLabel.alignment = .right
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        for label in [titleLabel, shortcutLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        textField = titleLabel

        let space = DesignTokens.Space.self
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: space.m),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: shortcutLabel.leadingAnchor,
                constant: -space.m
            ),
            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -space.m),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with result: FinderResult) {
        titleLabel.attributedStringValue = Self.highlighted(
            result.item.title,
            ranges: result.titleRanges
        )
        shortcutLabel.stringValue = result.item.shortcut?.display
            ?? (result.item.opensSubmenu ? "\u{203A}" : "")
        setAccessibilityLabel(result.item.title)
    }

    private static func highlighted(_ title: String, ranges: [Range<Int>]) -> NSAttributedString {
        let baseFont = DesignTokens.Font.body
        let boldFont = DesignTokens.Font.headline
        let text = NSMutableAttributedString(
            string: title,
            attributes: [.font: baseFont, .foregroundColor: DesignTokens.Text.primary]
        )
        guard !ranges.isEmpty else { return text }

        let characters = Array(title)
        for range in ranges {
            let lower = min(max(0, range.lowerBound), characters.count)
            let upper = min(max(lower, range.upperBound), characters.count)
            guard lower < upper else { continue }
            let utf16Lower = String(characters[0..<lower]).utf16.count
            let utf16Upper = String(characters[0..<upper]).utf16.count
            text.addAttribute(
                .font,
                value: boldFont,
                range: NSRange(location: utf16Lower, length: utf16Upper - utf16Lower)
            )
        }
        return text
    }
}
