import AppKit
import Combine

/// The Ask status item in the menu bar: the `waveform` symbol, filled while
/// Ask is busy. Its menu lists the current run's steps with their result
/// symbols, Stop, recent runs and "Ask daVinci Settings…".
@MainActor
public final class AskStatusItem: NSObject, NSMenuDelegate {
    public let statusItem: NSStatusItem
    private let state: AskPanelState
    private var busyObservation: AnyCancellable?
    private var listeningObservation: AnyCancellable?

    public init(state: AskPanelState = .shared) {
        self.state = state
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.setAccessibilityLabel("Ask daVinci")
        busyObservation = state.$isBusy
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshIcon() }
        listeningObservation = AskPanelController.shared.$isListening
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshIcon() }
        AskPanelController.shared.install()
        refreshIcon()
    }

    public var button: NSStatusBarButton? { statusItem.button }
    public var menu: NSMenu? { statusItem.menu }

    /// The busy state combines a running request and an open microphone.
    public var isBusy: Bool {
        state.isBusy || AskPanelController.shared.isListening
    }

    public func refreshIcon() {
        let busy = isBusy
        let name = busy ? "waveform.circle.fill" : "waveform"
        let configuration = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Ask.statusSymbol,
            weight: .regular
        )
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Ask daVinci")?
            .withSymbolConfiguration(configuration)
            ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "Ask daVinci")?
                .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        button?.image = image
        button?.toolTip = busy ? "Ask daVinci — working. Esc twice stops." : "Ask daVinci"
        button?.setAccessibilityValue(busy ? "busy" : "idle")
    }

    /// Rebuilds the menu before it appears so the steps, recent runs and Stop
    /// always reflect the live state.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    public func rebuild() {
        if let menu { rebuild(menu) }
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()

        let steps = state.steps
        if !steps.isEmpty {
            menu.addItem(header("Current Run"))
            for step in steps {
                let item = NSMenuItem(title: step.title, action: nil, keyEquivalent: "")
                item.image = resultSymbol(step.result)
                item.isEnabled = false
                item.setAccessibilityLabel("\(step.title), \(step.result.accessibilityLabel)")
                item.setAccessibilityValue(step.result.accessibilityLabel)
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        let stop = NSMenuItem(
            title: "Stop",
            action: #selector(stopPressed(_:)),
            keyEquivalent: "\u{1b}"
        )
        stop.target = self
        stop.keyEquivalentModifierMask = []
        stop.isEnabled = state.isBusy || AskPanelController.shared.isListening
            || state.steps.contains(where: { $0.result == .pending })
        stop.toolTip = "Stop the current run. Esc twice also stops from any app."
        menu.addItem(stop)

        let recent = NSMenuItem(title: "Recent Runs", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu()
        if state.recentRuns.isEmpty {
            let empty = NSMenuItem(title: "No runs yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
        } else {
            for run in state.recentRuns {
                let title = run.request.isEmpty ? run.outcome : "\(run.request) — \(run.outcome)"
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.isEnabled = false
                item.setAccessibilityLabel("\(title), \(run.finishedAt.formatted(date: .omitted, time: .shortened))")
                recentMenu.addItem(item)
            }
        }
        recent.submenu = recentMenu
        menu.addItem(recent)

        menu.addItem(.separator())
        let settings = NSMenuItem(
            title: "Ask daVinci Settings…",
            action: #selector(settingsPressed(_:)),
            keyEquivalent: ","
        )
        settings.target = self
        settings.keyEquivalentModifierMask = [.command]
        menu.addItem(settings)
    }

    private func header(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func resultSymbol(_ result: AskStepResult) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Ask.statusSymbol,
            weight: .regular
        )
        let image = NSImage(
            systemSymbolName: result.symbolName,
            accessibilityDescription: result.accessibilityLabel
        )?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }

    @objc private func stopPressed(_ sender: Any?) {
        AskPanelController.shared.stop()
        refreshIcon()
    }

    @objc private func settingsPressed(_ sender: Any?) {
        AskSettingsOpener.open()
    }
}
