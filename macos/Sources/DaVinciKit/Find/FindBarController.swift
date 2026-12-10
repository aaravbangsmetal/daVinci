import AppKit
import Foundation

/// Supplies retained rows to the find bar. `findContentVersion` must change
/// only when the row snapshot changes, so a caller can poll it every frame
/// without rebuilding or restarting the search.
@MainActor
public protocol FindContentSource: AnyObject {
    var findContentVersion: UInt64 { get }
    func findContentLines() -> [FindLine]
}

/// A search field that reports cancel and submit before the default AppKit
/// handling, so Escape closes the bar and Return moves between matches.
final class FindSearchField: NSSearchField {
    var onCancel: (() -> Void)?
    /// The Bool is true when the user asked for the previous match.
    var onSubmit: ((Bool) -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onSubmit?(event.modifierFlags.contains(.shift))
            return
        }
        super.keyDown(with: event)
    }
}

/// Owns the find bar overlay and drives `FindSession` on the main run loop a
/// few milliseconds at a time. Typing updates are immediate; scanning happens
/// only in `tick` and `searchStep`.
@MainActor
public final class FindBarController: NSObject, NSSearchFieldDelegate {
    public private(set) var session: FindSession
    public private(set) var isVisible = false

    /// Called after every search step and selection change. The view maps
    /// `session.matches` to its own rows and draws highlights.
    public var onHighlightsChanged: ((FindSession) -> Void)?

    private weak var source: (any FindContentSource)?
    private let host: NSView
    private let bar: NSView
    private let barContent: NSView
    private let searchField = FindSearchField(frame: .zero)
    private let countLabel = NSTextField(labelWithString: "")
    private let previousButton = FindBarController.symbolButton("chevron.up", label: "Previous match")
    private let nextButton = FindBarController.symbolButton("chevron.down", label: "Next match")
    private let closeButton = FindBarController.symbolButton("xmark", label: "Close find")
    private var loadedVersion: UInt64?
    nonisolated(unsafe) private var timer: Timer?

    public init(
        host: NSView,
        source: (any FindContentSource)?,
        session: FindSession = FindSession()
    ) {
        self.host = host
        self.source = source
        self.session = session
        let content = NSView()
        self.barContent = content
        self.bar = GlassSurface.make(
            content: content,
            cornerRadius: DesignTokens.Radius.overlay,
            interactive: true
        )
        super.init()
        buildBar()
    }

    deinit {
        timer?.invalidate()
    }

    /// The bar itself. Tests inspect the hierarchy through this view.
    public var barView: NSView { bar }

    /// The content the glass wraps, for the hierarchy checks.
    var glassContent: NSView { barContent }

    public var countText: String { countLabel.stringValue }

    public func show() {
        if isVisible {
            searchField.selectText(nil)
            return
        }
        isVisible = true
        host.addSubview(bar)
        installConstraints()
        host.layoutSubtreeIfNeeded()
        OverlayTransition.appear(bar, offset: host.isFlipped ? -8 : 8)
        refreshContent()
        searchField.selectText(nil)
        host.window?.makeFirstResponder(searchField)
        if session.isSearching {
            startTimer()
        }
        updateUI()
    }

    public func hide() {
        guard isVisible else { return }
        isVisible = false
        stopTimer()
        OverlayTransition.disappear(bar, offset: host.isFlipped ? -8 : 8)
        bar.removeFromSuperview()
        session.clear()
        countLabel.stringValue = ""
        updateUI()
        onHighlightsChanged?(session)
    }

    public func toggle() {
        isVisible ? hide() : show()
    }

    /// Responder-chain entry for the Edit > Find menu item.
    @objc public func showFind(_ sender: Any?) {
        toggle()
    }

    public func setQuery(_ value: String) {
        searchField.stringValue = value
        queryChanged()
    }

    /// Run one search slice and refresh the bar. Public so a test or a
    /// view-driven run loop can bound the work without a wall-clock timer.
    @discardableResult
    public func searchStep(budgetSeconds: Double = 0.004) -> Bool {
        refreshContent()
        let searching = session.searchStep(budgetSeconds: budgetSeconds)
        updateUI()
        onHighlightsChanged?(session)
        if !searching {
            stopTimer()
        }
        return searching
    }

    /// Tell the bar that the pane produced a newer content snapshot. The
    /// session resumes from its scanned prefix; a fresh query restarts the
    /// scan and the timer starts again only while rows remain.
    public func contentDidChange() {
        refreshContent()
        updateUI()
        onHighlightsChanged?(session)
    }

    @discardableResult
    public func nextMatch() -> FindMatch? {
        let match = session.next()
        updateUI()
        onHighlightsChanged?(session)
        return match
    }

    @discardableResult
    public func previousMatch() -> FindMatch? {
        let match = session.previous()
        updateUI()
        onHighlightsChanged?(session)
        return match
    }

    private func buildBar() {
        bar.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .small
        searchField.font = DesignTokens.Font.caption1

        searchField.placeholderString = "Find"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.setAccessibilityLabel("Find in terminal")
        searchField.onCancel = { [weak self] in self?.hide() }
        searchField.onSubmit = { [weak self] backward in
            if backward {
                self?.previousMatch()
            } else {
                self?.nextMatch()
            }
        }

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = DesignTokens.Font.findCount
        countLabel.textColor = DesignTokens.Text.secondary
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setAccessibilityLabel("Find result count")

        configure(button: previousButton, action: #selector(previousPressed(_:)))
        configure(button: nextButton, action: #selector(nextPressed(_:)))
        configure(button: closeButton, action: #selector(closePressed(_:)))

        let stack = NSStackView(views: [
            searchField,
            countLabel,
            previousButton,
            nextButton,
            closeButton,
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DesignTokens.Space.xs
        stack.setCustomSpacing(DesignTokens.Space.m, after: searchField)
        stack.setCustomSpacing(DesignTokens.Space.s, after: countLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let inset = DesignTokens.Space.panePadding
        let vertical = DesignTokens.Space.xs
        barContent.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: barContent.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: barContent.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: barContent.topAnchor, constant: vertical),
            stack.bottomAnchor.constraint(equalTo: barContent.bottomAnchor, constant: -vertical),
            searchField.widthAnchor.constraint(
                greaterThanOrEqualToConstant: DesignTokens.Find.fieldMinWidth
            ),
        ])
    }

    private static func symbolButton(_ symbol: String, label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.symbolConfiguration = .init(
            pointSize: DesignTokens.Icon.findBarControl,
            weight: .semibold
        )
        button.contentTintColor = DesignTokens.Text.secondary
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private func configure(button: NSButton, action: Selector) {
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func installConstraints() {
        NSLayoutConstraint.activate([
            // A compact floating bar in the top trailing corner keeps the
            // first rows of output readable.
            bar.leadingAnchor.constraint(
                greaterThanOrEqualTo: host.leadingAnchor,
                constant: DesignTokens.Space.m
            ),
            bar.trailingAnchor.constraint(
                equalTo: host.trailingAnchor,
                constant: -DesignTokens.Space.m
            ),
            bar.topAnchor.constraint(equalTo: host.topAnchor, constant: DesignTokens.Space.m),
            bar.widthAnchor.constraint(lessThanOrEqualToConstant: DesignTokens.Find.barWidth),
        ])
    }

    private func refreshContent() {
        guard let source else { return }
        let version = source.findContentVersion
        guard version != loadedVersion else { return }
        loadedVersion = version
        session.setContent(source.findContentLines(), version: version)
        if session.isSearching {
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func queryChanged() {
        session.update(query: searchField.stringValue)
        refreshContent()
        updateUI()
        onHighlightsChanged?(session)
        if session.isSearching {
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.searchStep(budgetSeconds: 0.004)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func updateUI() {
        if session.query.isEmpty {
            countLabel.stringValue = ""
        } else {
            switch session.phase {
            case .idle:
                countLabel.stringValue = ""
            case .searching:
                countLabel.stringValue = session.matchCount == 0
                    ? "Searching…"
                    : "\(session.matchCount) found…"
            case .finished:
                if session.matchCount == 0 {
                    countLabel.stringValue = "No results"
                } else {
                    let position = (session.currentIndex ?? 0) + 1
                    countLabel.stringValue = "\(position) of \(session.matchCount)"
                }
            }
        }
        let hasMatches = !session.matches.isEmpty
        previousButton.isEnabled = hasMatches
        nextButton.isEnabled = hasMatches
    }

    @objc private func previousPressed(_ sender: Any?) {
        previousMatch()
    }

    @objc private func nextPressed(_ sender: Any?) {
        nextMatch()
    }

    @objc private func closePressed(_ sender: Any?) {
        hide()
    }

    public func controlTextDidChange(_ notification: Notification) {
        queryChanged()
    }
}
