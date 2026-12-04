import AppKit
import Foundation

/// The ⌘K panel: one field over a `FinderSource` snapshot.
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
    private let emptyLabel = NSTextField(labelWithString: "No matches")

    public init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Finder"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        super.init(window: panel)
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
        if let anchor = parent ?? NSApp.keyWindow {
            let anchorFrame = anchor.frame
            let size = window.frame.size
            let origin = NSPoint(
                x: anchorFrame.midX - size.width / 2,
                y: anchorFrame.midY - size.height / 2 + anchorFrame.height / 6
            )
            window.setFrame(NSRect(origin: origin, size: size), display: false)
        } else {
            window.center()
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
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
        emptyLabel.isHidden = !model.results.isEmpty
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

    private func configureContent() {
        guard let content = window?.contentView else { return }

        searchField.placeholderString = "Search panes, tabs, windows, directories and commands"
        searchField.font = .systemFont(ofSize: 16)
        searchField.focusRingType = .none
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setAccessibilityLabel("Finder search")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("finder"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 44
        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.focusRingType = .none
        tableView.target = self
        tableView.doubleAction = #selector(activateClickedRow(_:))
        tableView.setAccessibilityLabel("Finder results")

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(searchField)
        content.addSubview(scrollView)
        content.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 12),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])

        reload()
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

/// One row: kind, title with matched runs emphasised, detail and shortcut.
@MainActor
private final class FinderRowView: NSTableCellView {
    private let kindLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)

        kindLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        kindLabel.textColor = .tertiaryLabelColor
        kindLabel.alignment = .right

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.maximumNumberOfLines = 1

        shortcutLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        shortcutLabel.textColor = .secondaryLabelColor
        shortcutLabel.alignment = .right

        for label in [kindLabel, titleLabel, detailLabel, shortcutLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }

        NSLayoutConstraint.activate([
            kindLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            kindLabel.widthAnchor.constraint(equalToConstant: 58),
            kindLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: kindLabel.trailingAnchor, constant: 10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: shortcutLabel.leadingAnchor,
                constant: -10
            ),

            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            detailLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: shortcutLabel.leadingAnchor,
                constant: -10
            ),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -7),

            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with result: FinderResult) {
        kindLabel.stringValue = result.item.kind.label.uppercased()
        titleLabel.attributedStringValue = Self.highlighted(
            result.item.title,
            ranges: result.titleRanges
        )
        detailLabel.stringValue = result.item.detail
        shortcutLabel.stringValue = result.item.shortcut?.display ?? ""
    }

    private static func highlighted(_ title: String, ranges: [Range<Int>]) -> NSAttributedString {
        let baseFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        let boldFont = NSFont.systemFont(ofSize: 13, weight: .bold)
        let text = NSMutableAttributedString(
            string: title,
            attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor]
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
