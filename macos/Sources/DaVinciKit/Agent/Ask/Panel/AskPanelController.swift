import AppKit
import Combine
import Foundation

/// Owns the pointer-first Ask surfaces: the listening and typed glass capsule,
/// the first-run cards, the talk key and the current speech engine. Steps,
/// Stop and recent runs live in `AskStatusItem`.
@MainActor
public final class AskPanelController: NSObject, NSTextFieldDelegate {
    public static let shared = AskPanelController()

    public private(set) var installed = false
    @Published public private(set) var isListening = false
    public private(set) var isTypedOpen = false
    public private(set) var talkKeyClash: String?
    public private(set) var lastError: String?
    public private(set) var hasShownPermissionsCard = false
    public private(set) var settings: AskConfig = .default
    public private(set) var pendingRequest: String?

    /// The current run's step entry point for the Ask loop.
    public func showStep(title: String, result: AskStepResult = .pending) -> UUID {
        AskPanelState.shared.noteStep(title, result: result)
    }

    public func resolveStep(_ id: UUID, result: AskStepResult) {
        AskPanelState.shared.resolveStep(id, result: result)
    }

    public var listeningPanel: NSPanel { ensureListeningPanel() }
    public var typedPanel: NSPanel { ensureTypedPanel() }
    public var currentCard: AskCard? { card }
    public var listeningIsVisible: Bool { listeningPanel.isVisible }
    public var typedIsVisible: Bool { typedPanel.isVisible }
    public var transcriptText: String { transcriptLabel?.stringValue ?? "" }
    public var typedText: String { typedField?.stringValue ?? "" }
    public var typedFieldView: NSTextField? { typedField }
    public var transcriptField: NSTextField? { transcriptLabel }
    public var levelView: NSLevelIndicator? { levelIndicator }
    public var currentLevel: Double { levelIndicator?.doubleValue ?? 0 }
    public var talkBinding: ShortcutBinding? { registeredBinding ?? parsedTalkBinding }
    public var activeEngineKind: SpeechEngineKind { SpeechEngineFactory.kind(for: settings) }

    private var listening: NSPanel?
    private var typed: NSPanel?
    private var levelIndicator: NSLevelIndicator?
    private var transcriptLabel: NSTextField?
    private var typedField: NSTextField?
    private var card: AskCard?
    private var watcher: ConfigWatcher?
    private var stopToken: UUID?
    private var followTimer: Timer?
    private var engine: (any SpeechEngine)?
    private var generation = 0
    private var keyHeld = false
    private var pressTime: Date?
    private var talking = false
    private var registeredBinding: ShortcutBinding?
    private var parsedTalkBinding: ShortcutBinding?
    private var ignoresFileConfig = false
    private let queue = DispatchQueue(label: "davinci.ask.panel.config")

    private var stepObservation: AnyCancellable?
    private var stepDismissal: Task<Void, Never>?

    private override init() {
        super.init()
    }

    private func observeSteps(_ enabled: Bool) {
        guard enabled else {
            if stepObservation != nil { hideSteps() }
            stepObservation = nil
            return
        }
        guard stepObservation == nil else { return }
        let state = AskPanelState.shared
        stepObservation = state.$steps.combineLatest(state.$isBusy).sink { [weak self] steps, busy in
            self?.updateSteps(steps, busy: busy)
        }
    }

    private func updateSteps(_ steps: [AskStepLine], busy: Bool) {
        guard !steps.isEmpty else {
            hideSteps()
            return
        }
        stepDismissal?.cancel()
        if busy {
            CompanionOverlay.shared.setSteps(steps)
        } else if CompanionOverlay.shared.stepList != nil {
            // Let a fast run's final results remain readable. A new run or
            // Stop dismisses them immediately, including a pending timer.
            stepDismissal = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(DesignTokens.Companion.bubbleBase)) }
                catch { return }
                self?.hideSteps()
            }
        }
    }

    func hideSteps() {
        stepDismissal?.cancel()
        stepDismissal = nil
        CompanionOverlay.shared.setSteps([])
    }

    // MARK: - Lifecycle

    /// Starts the talk key, the config watcher and the Esc-twice stop
    /// listener. Safe to call more than once; a disabled Ask stays quiet.
    public func install() {
        guard !installed else { return }
        installed = true
        stopToken = MacStopCenter.shared.addHandler { _ in
            Task { @MainActor in AskPanelController.shared.stop() }
        }
        MacStopCenter.shared.start()
        GlobalHotkeyController.shared.onHold = { [weak self] pressed in
            self?.handleHold(pressed)
        }
        loadConfig()
        let configWatcher = ConfigWatcher(url: ConfigFile.defaultURL())
        configWatcher.onEvent = { [weak self] in
            Task { @MainActor [weak self] in self?.loadConfig() }
        }
        configWatcher.start()
        watcher = configWatcher
    }

    public func uninstall() {
        guard installed else { return }
        installed = false
        observeSteps(false)
        watcher?.stop()
        watcher = nil
        if let stopToken { MacStopCenter.shared.removeHandler(stopToken) }
        stopToken = nil
        GlobalHotkeyController.shared.unregisterHold()
        GlobalHotkeyController.shared.onHold = nil
        registeredBinding = nil
        cancelSpeech()
    }

    private func loadConfig() {
        let url = ConfigFile.defaultURL()
        queue.async { [weak self] in
            let next = AskConfigBridge.load(at: url).ask
            DispatchQueue.main.async {
                guard let self, !self.ignoresFileConfig else { return }
                self.apply(config: next)
            }
        }
    }

    /// Applies an Ask config directly, for tests and for the Settings preview.
    /// The file watcher stops overriding it so a fixture stays stable.
    public func overrideConfig(_ config: AskConfig) {
        ignoresFileConfig = true
        apply(config: config)
    }

    private func apply(config: AskConfig) {
        settings = config
        observeSteps(config.enabled && config.showSteps)
        guard installed else { return }
        applyTalkKey(config.talkKey, enabled: config.enabled)
    }

    private func applyTalkKey(_ text: String, enabled: Bool) {
        guard enabled else {
            GlobalHotkeyController.shared.unregisterHold()
            registeredBinding = nil
            parsedTalkBinding = nil
            talkKeyClash = nil
            return
        }
        guard let binding = try? ShortcutBinding.parse(text), binding.isValid else {
            GlobalHotkeyController.shared.unregisterHold()
            registeredBinding = nil
            parsedTalkBinding = nil
            talkKeyClash = nil
            lastError = "ask.talkKey is not a valid key chord"
            return
        }
        parsedTalkBinding = binding
        talkKeyClash = AskTalkKeyClash.match(binding: binding)
        guard registeredBinding != binding else { return }
        registeredBinding = binding
        if !GlobalHotkeyController.shared.registerHold(binding) {
            lastError = "The talk key could not be registered"
        }
    }

    // MARK: - Talk key

    private func handleHold(_ pressed: Bool) {
        if pressed {
            talkKeyDown()
        } else {
            talkKeyUp()
        }
    }

    private func talkKeyDown() {
        guard !keyHeld, settings.enabled else { return }
        keyHeld = true
        pressTime = Date()
        if !settings.onboarded {
            showWelcomeCard()
            return
        }
        beginListening()
    }

    private func talkKeyUp() {
        guard keyHeld else { return }
        keyHeld = false
        let held = Date().timeIntervalSince(pressTime ?? Date())
        pressTime = nil
        guard talking else { return }
        if held < DesignTokens.Ask.tapThreshold {
            // A tap is typed Ask: close the microphone and open the field.
            generation += 1
            talking = false
            isListening = false
            engine?.cancel()
            engine = nil
            hideListeningCapsule()
            openTyped()
            return
        }
        talking = false
        isListening = false
        stopFollow()
        guard let active = engine else {
            hideListeningCapsule()
            return
        }
        engine = nil
        let box = SpeechEngineBox(active)
        let gen = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let final = try await box.engine.finish()
                guard gen == self.generation else { return }
                self.hideListeningCapsule()
                let text = final.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { self.submit(text) }
            } catch SpeechEngineError.cancelled {
                guard gen == self.generation else { return }
                self.hideListeningCapsule()
            } catch {
                guard gen == self.generation else { return }
                self.hideListeningCapsule()
                let message = (error as? SpeechEngineError)?.description ?? error.localizedDescription
                self.showNotice(message)
            }
        }
    }

    private func beginListening() {
        generation += 1
        let gen = generation
        talking = true
        isListening = true
        let config = settings
        let kind = SpeechEngineFactory.kind(for: config)
        let key = try? AskKeychain.read(provider: SpeechKeychainKey.account)
        let built: any SpeechEngine
        do {
            built = try SpeechEngineFactory.make(config: config, cloudKey: key)
        } catch {
            failListening((error as? SpeechEngineError)?.description ?? error.localizedDescription, gen: gen)
            return
        }
        engine = built
        if let reporting = built as? SpeechEngineLevelReporting {
            reporting.onLevel = { [weak self] value in
                Task { @MainActor in self?.updateLevel(value) }
            }
        }
        let box = SpeechEngineBox(built)
        showListeningCapsule(text: "Listening…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let reason = await SpeechPermissions.request(for: kind) {
                guard gen == self.generation else { return }
                self.failListening(reason, gen: gen)
                return
            }
            if box.canPrepare {
                do {
                    try await box.prepare { [weak self] fraction in
                        Task { @MainActor in self?.showInstallProgress(fraction) }
                    }
                } catch {
                    guard gen == self.generation else { return }
                    let message = (error as? SpeechEngineError)?.description ?? error.localizedDescription
                    self.failListening(message, gen: gen)
                    return
                }
            }
            guard gen == self.generation, self.talking else { return }
            self.showListeningCapsule(text: "Listening…")
            let hints = await SpeechHintProvider.collect(config: config)
            guard gen == self.generation, self.talking else { return }
            do {
                try await box.start(hints: hints) { [weak self] text in
                    Task { @MainActor in self?.receivePartial(text, generation: gen) }
                }
            } catch {
                guard gen == self.generation else { return }
                let message = (error as? SpeechEngineError)?.description ?? error.localizedDescription
                self.failListening(message, gen: gen)
            }
        }
    }

    private func receivePartial(_ text: String, generation gen: Int) {
        guard gen == generation else { return }
        transcriptLabel?.stringValue = text
        transcriptLabel?.setAccessibilityLabel("Transcript: \(text)")
        AskPanelState.shared.notePartial(text)
        AskSession.shared.partial(text)
    }

    private func updateLevel(_ value: Float) {
        let quiet = value < DesignTokens.Ask.levelFloor
        let clamped = quiet ? 0 : max(0, min(1, Double(value)))
        levelIndicator?.doubleValue = clamped * DesignTokens.Ask.levelMaxValue
        levelIndicator?.setAccessibilityValue("\(Int((clamped * 100).rounded())) percent")
    }

    private func showInstallProgress(_ fraction: Double) {
        guard talking else { return }
        let percent = Int((max(0, min(1, fraction)) * 100).rounded())
        let text = percent >= 100
            ? "Speech model ready"
            : "Installing the speech model… \(percent)%"
        transcriptLabel?.stringValue = text
        transcriptLabel?.setAccessibilityLabel(text)
    }

    private func failListening(_ reason: String, gen: Int) {
        guard gen == generation else { return }
        talking = false
        isListening = false
        engine?.cancel()
        engine = nil
        showListeningCapsule(text: reason, level: 0)
        lastError = reason
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, gen == self.generation, !self.talking else { return }
            self.hideListeningCapsule()
        }
    }

    private func cancelSpeech() {
        generation += 1
        talking = false
        isListening = false
        keyHeld = false
        pressTime = nil
        engine?.cancel()
        engine = nil
        hideListeningCapsule()
    }

    // MARK: - Typed Ask

    /// Opens the typed capsule at the pointer. Wired to ⌘K's `ask` action.
    public func openTyped() {
        guard settings.enabled else { return }
        if talking || isListening { cancelSpeech() }
        let panel = ensureTypedPanel()
        typedField?.stringValue = ""
        let size = panel.frame.size
        let origin = AskCard.origin(for: size, near: NSEvent.mouseLocation)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.makeKeyAndOrderFront(nil)
        if let typedField { panel.makeFirstResponder(typedField) }
        isTypedOpen = true
    }

    public func closeTyped() {
        guard isTypedOpen || typed?.isVisible == true else { return }
        typed?.orderOut(nil)
        isTypedOpen = false
    }

    @objc private func typedSubmitted(_ sender: NSTextField) {
        let text = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        closeTyped()
        guard !text.isEmpty else { return }
        submit(text)
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            closeTyped()
            return true
        }
        return false
    }

    // MARK: - Requests and onboarding

    /// Submits a final transcript or typed request. A request that needs a
    /// model and has no brain yet opens the "Pick a brain" card first.
    public func submit(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lastError = nil
        if let action = AskInstantActions.run(text) {
            AskPanelState.shared.begin(request: text)
            AskPanelState.shared.noteStep(action.title, result: .allowed)
            AskPanelState.shared.finish(request: text, outcome: "Ran \(action.title)")
            return
        }
        if AskBrainRoutes.requiresRoute(config: settings) {
            AskPanelState.shared.begin(request: text)
            pendingRequest = text
            showPickBrainCard(request: text)
            return
        }
        run(text)
    }

    private func run(_ text: String) {
        pendingRequest = nil
        AskSession.shared.submit(text: text)
    }

    private func cancelPending() {
        pendingRequest = nil
        AskPanelState.shared.setBusy(false)
        closeCard()
    }

    public func closeCard() {
        card?.close()
        card = nil
    }

    private func present(_ next: AskCard) {
        card?.close()
        card = next
        next.show(near: NSEvent.mouseLocation)
    }

    private func showNotice(_ message: String) {
        lastError = message
        AskPanelState.shared.setBusy(false)
        let next = AskCard(title: "Ask daVinci", message: message)
        next.addButton(title: "More in Settings") { AskSettingsOpener.open() }
        next.addButton(title: "OK", keyEquivalent: "\r") { [weak self] in self?.closeCard() }
        present(next)
    }

    /// Step 1 of the first run: the welcome card, shown once.
    public func showWelcomeCard() {
        let display = (registeredBinding ?? talkBinding)?.display ?? "the talk key"
        let title = "Hold \(display) and say what you want."
        var message = "Try \"split right\". Your voice stays on this Mac."
        let next = AskCard(title: title, message: message)
        if let clash = talkKeyClash {
            message += " \(display) is already used by macOS for \"\(clash)\"."
            next.setMessage(message)
            next.addButton(title: "Choose key…", newRow: true) { [weak self] in
                self?.closeCard()
                AskSettingsOpener.open()
            }
        }
        next.addButton(title: "Not now", keyEquivalent: "\u{1b}", newRow: true) { [weak self] in
            self?.markOnboarded()
            self?.closeCard()
        }
        next.addButton(title: "Turn on mic", keyEquivalent: "\r") { [weak self, weak next] in
            self?.turnOnMicrophone(card: next)
        }
        present(next)
    }

    private func markOnboarded() {
        settings.onboarded = true
        AskConfigBridge.write([.boolean("ask.onboarded", true)])
    }

    private func turnOnMicrophone(card: AskCard?) {
        guard let card else { return }
        let kind = SpeechEngineFactory.kind(for: settings)
        card.updateProgress(0, text: "Turning on the microphone…")
        let indicator = card.showProgress("Turning on the microphone…")
        indicator.doubleValue = 0
        Task { @MainActor [weak self, weak card] in
            guard let self, let card else { return }
            if let reason = await SpeechPermissions.request(for: kind) {
                card.updateProgress(0, text: reason)
                return
            }
            card.updateProgress(0.05, text: "Installing the speech model…")
            let key = try? AskKeychain.read(provider: SpeechKeychainKey.account)
            do {
                let built = try SpeechEngineFactory.make(config: self.settings, cloudKey: key)
                if let apple = built as? AppleSpeechEngine {
                    try await apple.prepare { [weak card] fraction in
                        Task { @MainActor in
                            card?.updateProgress(
                                fraction,
                                text: fraction >= 1
                                    ? "Speech model ready"
                                    : "Installing the speech model… \(Int((fraction * 100).rounded()))%"
                            )
                        }
                    }
                } else {
                    try await SpeechEngineBox(built).prepare(progress: nil)
                }
            } catch {
                let message = (error as? SpeechEngineError)?.description ?? error.localizedDescription
                card.updateProgress(0, text: message)
                return
            }
            self.markOnboarded()
            card.updateProgress(1, text: "Microphone is ready")
            self.closeCard()
        }
    }

    /// Step 4: only the routes this Mac can offer right now.
    public func showPickBrainCard(request: String) {
        let routes = AskBrainRoutes.available(config: settings)
        let next = AskCard(
            title: "Pick a brain",
            message: "Choose where requests that need a model go. Nothing is sent until you choose."
        )
        for (index, route) in routes.enumerated() {
            let button = next.addButton(
                title: route.title,
                newRow: index % 2 == 0
            ) { [weak self] in
                self?.choose(route, request: request)
            }
            button.toolTip = route.detail
        }
        next.addButton(title: "More in Settings", newRow: true) { AskSettingsOpener.open() }
        next.addButton(title: "Not now", keyEquivalent: "\u{1b}") { [weak self] in
            self?.cancelPending()
        }
        present(next)
    }

    private func choose(_ route: AskBrainRoute, request: String) {
        closeCard()
        switch route {
        case .codex:
            settings.brain = "codex"
            AskConfigBridge.write([.string("ask.brain", "codex")])
            if let delegate = NSApp.delegate as? AppDelegate {
                delegate.runInNewPane("codex login")
            }
            run(request)
        case .claude:
            settings.brain = "claude"
            AskConfigBridge.write([.string("ask.brain", "claude")])
            run(request)
        case .apiKey:
            showKeyEntryCard(request: request)
        case .local:
            settings.brain = "local"
            AskConfigBridge.write([.string("ask.brain", "local")])
            run(request)
        }
    }

    private func showKeyEntryCard(request: String) {
        let next = AskCard(
            title: "Add an API key",
            message: "Choose the provider and paste a key. It is kept in this Mac's Keychain, never in a file."
        )
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: ["OpenAI", "Anthropic"])
        popup.controlSize = .regular
        popup.setAccessibilityLabel("Provider")
        let field = NSSecureTextField()
        field.placeholderString = "API key"
        field.font = DesignTokens.Font.body
        field.setAccessibilityLabel("API key")
        field.translatesAutoresizingMaskIntoConstraints = false
        popup.translatesAutoresizingMaskIntoConstraints = false
        let row = NSStackView(views: [popup, field])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = DesignTokens.Ask.cardButtonSpacing
        next.addAccessory(row)
        next.addButton(title: "Save", keyEquivalent: "\r", newRow: true) { [weak self, weak next, weak popup, weak field] in
            guard let self, let next, let popup, let field else { return }
            let provider = popup.indexOfSelectedItem == 1 ? "anthropic" : "openai"
            let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else {
                next.setMessage("Enter a key first.")
                return
            }
            do {
                try AskKeychain.save(key, provider: provider)
            } catch {
                next.setMessage("The key could not be saved to the Keychain.")
                return
            }
            self.settings.brain = provider
            AskConfigBridge.write([.string("ask.brain", provider)])
            self.closeCard()
            self.run(request)
        }
        next.addButton(title: "More in Settings") { AskSettingsOpener.open() }
        next.addButton(title: "Not now", keyEquivalent: "\u{1b}") { [weak self] in
            self?.cancelPending()
        }
        present(next)
    }

    /// Step 5: the first request aimed at another app explains the two
    /// permissions and opens their System Settings pages.
    @discardableResult
    public func showPermissionsCardIfNeeded() -> Bool {
        guard !hasShownPermissionsCard else { return false }
        hasShownPermissionsCard = true
        let next = AskCard(
            title: "Let Ask help in other apps",
            message: "Accessibility lets Ask read and press another app's controls. Screen Recording lets it see an app when it must. Nothing is requested until both are allowed."
        )
        for kind in [MacPermissionKind.accessibility, .screenRecording] {
            next.addButton(title: "Open \(kind.title)", newRow: true) {
                if let url = kind.settingsURL { NSWorkspace.shared.open(url) }
            }
        }
        next.addButton(title: "More in Settings", newRow: true) { AskSettingsOpener.open() }
        next.addButton(title: "Done", keyEquivalent: "\u{1b}") { [weak self] in self?.closeCard() }
        present(next)
        return true
    }

    /// Shows the listening capsule with fixture text, for captures and checks
    /// that never open the microphone.
    public func previewListening(text: String, level: Double) {
        showListeningCapsule(text: text, level: max(0, min(1, level)))
    }

    public func hidePreviewListening() {
        hideListeningCapsule()
    }

    /// Shows one card without a trigger, for captures and checks.
    public func previewCard(_ next: AskCard) {
        present(next)
    }

    /// Makes the shared controller usable in a test process without the app
    /// delegate: installs the panels and applies the config.
    public func prepareForChecks(config: AskConfig) {
        overrideConfig(config)
    }

    /// The loop calls this when a run starts or ends so the status item and
    /// the capsule stay honest.
    public func noteRunFinished(request: String, outcome: String) {
        AskPanelState.shared.setBusy(false)
        AskPanelState.shared.finish(request: request, outcome: outcome)
    }

    // MARK: - Stop

    /// Stops the current turn within one run-loop turn: the engine is
    /// cancelled and `AskSession.stop()` marks the session stopped.
    public func stop() {
        generation += 1
        talking = false
        isListening = false
        keyHeld = false
        pressTime = nil
        engine?.cancel()
        engine = nil
        hideListeningCapsule()
        AskSession.shared.stop()
    }

    // MARK: - Capsule windows

    private func ensureListeningPanel() -> NSPanel {
        if let listening { return listening }
        let panel = makeCapsulePanel(keyable: false)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DesignTokens.Ask.capsuleSpacing
        stack.edgeInsets = NSEdgeInsets(
            top: 0,
            left: DesignTokens.Ask.capsulePadding,
            bottom: 0,
            right: DesignTokens.Ask.capsulePadding
        )
        stack.translatesAutoresizingMaskIntoConstraints = false

        let indicator = NSLevelIndicator()
        indicator.levelIndicatorStyle = .continuousCapacity
        indicator.minValue = DesignTokens.Ask.levelMinValue
        indicator.maxValue = DesignTokens.Ask.levelMaxValue
        indicator.doubleValue = DesignTokens.Ask.levelMinValue
        indicator.isEditable = false
        indicator.controlSize = .small
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.widthAnchor.constraint(equalToConstant: DesignTokens.Ask.levelWidth).isActive = true
        indicator.setAccessibilityLabel("Voice level")
        indicator.setAccessibilityRole(.levelIndicator)
        indicator.setAccessibilityValueDescription("Voice level")

        let label = NSTextField(labelWithString: "Listening…")
        label.font = DesignTokens.Font.body
        label.textColor = DesignTokens.Text.primary
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setAccessibilityLabel("Transcript")
        label.setAccessibilityIdentifier("ask.transcript")

        stack.addArrangedSubview(indicator)
        stack.addArrangedSubview(label)

        let size = NSSize(
            width: DesignTokens.Ask.capsuleWidth,
            height: DesignTokens.Ask.capsuleHeight
        )
        let surface = GlassSurface.makePanel(
            content: stack,
            cornerRadius: size.height / 2,
            style: .regular,
            cornerCurve: .continuous
        )
        surface.frame = NSRect(origin: .zero, size: size)
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface
        panel.setContentSize(size)

        listening = panel
        levelIndicator = indicator
        transcriptLabel = label
        return panel
    }

    private func ensureTypedPanel() -> NSPanel {
        if let typed { return typed }
        let panel = makeCapsulePanel(keyable: true)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DesignTokens.Ask.capsuleSpacing
        stack.edgeInsets = NSEdgeInsets(
            top: 0,
            left: DesignTokens.Ask.capsulePadding,
            bottom: 0,
            right: DesignTokens.Ask.capsulePadding
        )
        stack.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(
            systemSymbolName: "waveform",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: DesignTokens.Ask.statusSymbol, weight: .medium)
        )
        icon.contentTintColor = DesignTokens.Text.secondary
        icon.setAccessibilityLabel("Ask daVinci")
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let field = NSTextField()
        field.placeholderString = "Ask daVinci…"
        field.font = DesignTokens.Font.body
        field.textColor = DesignTokens.Text.primary
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(typedSubmitted(_:))
        field.setAccessibilityLabel("Ask daVinci request")
        field.setAccessibilityIdentifier("ask.typed.field")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(field)

        let size = NSSize(
            width: DesignTokens.Ask.capsuleWidth,
            height: DesignTokens.Ask.capsuleHeight
        )
        let surface = GlassSurface.makePanel(
            content: stack,
            cornerRadius: size.height / 2,
            style: .regular,
            cornerCurve: .continuous
        )
        surface.frame = NSRect(origin: .zero, size: size)
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface
        panel.setContentSize(size)

        typed = panel
        typedField = field
        return panel
    }

    private func makeCapsulePanel(keyable: Bool) -> NSPanel {
        let panel = AskCapsulePanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: DesignTokens.Ask.capsuleWidth,
                height: DesignTokens.Ask.capsuleHeight
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.acceptsKey = keyable
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = !keyable
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
        return panel
    }

    private func showListeningCapsule(text: String, level: Double? = nil) {
        let panel = ensureListeningPanel()
        transcriptLabel?.stringValue = text
        transcriptLabel?.setAccessibilityLabel("Transcript: \(text)")
        if let level { levelIndicator?.doubleValue = level }
        let size = panel.frame.size
        panel.setFrame(
            NSRect(origin: AskCard.origin(for: size, near: NSEvent.mouseLocation), size: size),
            display: true
        )
        panel.orderFrontRegardless()
        startFollow()
    }

    private func hideListeningCapsule() {
        stopFollow()
        listening?.orderOut(nil)
    }

    private func startFollow() {
        guard followTimer == nil else { return }
        let timer = Timer(
            timeInterval: DesignTokens.Ask.pointerFollowInterval,
            repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.followPointer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
    }

    private func stopFollow() {
        followTimer?.invalidate()
        followTimer = nil
    }

    private func followPointer() {
        guard let panel = listening, panel.isVisible else { return }
        let size = panel.frame.size
        let origin = AskCard.origin(for: size, near: NSEvent.mouseLocation)
        panel.setFrameOrigin(origin)
    }
}

/// Carries one speech engine into a main-actor task. The engine protocols
/// are plain class protocols from the skeleton; every built-in engine is
/// `@unchecked Sendable` and serializes its own state.
private final class SpeechEngineBox: @unchecked Sendable {
    let engine: any SpeechEngine

    init(_ engine: any SpeechEngine) {
        self.engine = engine
    }

    var canPrepare: Bool { engine is SpeechEnginePreparing }

    func prepare(progress: (@Sendable (Double) -> Void)?) async throws {
        guard let preparing = engine as? SpeechEnginePreparing else {
            progress?(1)
            return
        }
        try await preparing.prepare(progress: progress)
    }

    func start(
        hints: [String],
        partial: @escaping @Sendable (String) -> Void
    ) async throws {
        try await engine.start(hints: hints, partial: partial)
    }
}

/// A borderless, non-activating capsule panel. Only the typed field makes it
/// key, so the listening capsule never takes focus from the person's window.
final class AskCapsulePanel: NSPanel {
    var acceptsKey = false

    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }
}
