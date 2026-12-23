import AppKit
import CoreGraphics
import Foundation

/// One resolved model route and its provider.
public struct AskBrainChoice: Sendable {
    public let route: String
    public let provider: any BrainProvider

    public init(route: String, provider: any BrainProvider) {
        self.route = route
        self.provider = provider
    }
}

public enum AskBrainResolutionError: Error, Equatable, Sendable {
    case notConfigured(String)
    case missingKey
}

/// The default provider resolver: the person's configured HTTP route and its
/// Keychain key. The ChatGPT-plan route needs the relay lane on the app
/// endpoint and reports `notConfigured` until that lane is connected.
@MainActor
public enum AskDefaultBrainResolver {
    public static func resolve(config: AppConfig) async throws -> AskBrainChoice {
        let route = config.ask.brain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !route.isEmpty else {
            throw AskBrainResolutionError.notConfigured("Choose an Ask brain in Settings.")
        }
        if route == "codex" || route == "chatgpt" || route == "chatgpt-plan" {
            throw AskBrainResolutionError.notConfigured("The ChatGPT-plan relay is not connected.")
        }
        guard BrainProviderFactory.kind(for: route) != nil else {
            throw AskBrainResolutionError.notConfigured("That Ask brain route is not supported here.")
        }
        let account = BrainProviderFactory.keychainAccount(for: route)
        var key: String?
        if let account {
            key = try? AskKeychain.read(provider: account)
            if (key ?? "").isEmpty { throw AskBrainResolutionError.missingKey }
        }
        do {
            let provider = try BrainProviderFactory.make(
                route: route,
                baseURL: config.ask.baseURL,
                model: config.ask.model,
                thinking: config.ask.thinking,
                apiKey: key
            )
            let label: String
            switch route {
            case "openai", "openai-key", "anthropic": label = "api-key"
            case "local", "local-server": label = "local"
            default: label = "router"
            }
            return AskBrainChoice(route: label, provider: provider)
        } catch {
            throw AskBrainResolutionError.notConfigured("That Ask brain could not be created.")
        }
    }
}

public struct AskReadResult: Sendable {
    public var text: String
    public var truncated: Bool
    public var error: String?

    public init(text: String = "", truncated: Bool = false, error: String? = nil) {
        self.text = text
        self.truncated = truncated
        self.error = error
    }
}

/// The daVinci-side calls an Ask step makes in-process: `run`, `send` and
/// `read`. Tests replace it to observe the calls without a daemon.
@MainActor
public struct AskDaVinciRunner {
    public var run: (String, StepSplit?) async -> StepOutcome
    public var send: (String, String) async -> StepOutcome
    public var read: (String) async -> AskReadResult

    public init(
        run: @escaping (String, StepSplit?) async -> StepOutcome,
        send: @escaping (String, String) async -> StepOutcome,
        read: @escaping (String) async -> AskReadResult
    ) {
        self.run = run
        self.send = send
        self.read = read
    }

    public static let live = AskDaVinciRunner(
        run: { command, split in
            let target = focusTarget()
            return await Task.detached(priority: .userInitiated) {
                do {
                    let client = try DavinciClient(onWake: {})
                    try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
                    let paneID: String?
                    switch split {
                    case .tab:
                        guard let windowID = target.windowID else {
                            return StepOutcome(status: .failed, detail: "no_window")
                        }
                        let result = try client.request(
                            method: "tab.create",
                            params: ["window_id": windowID, "index": target.tabCount]
                        )
                        paneID = result["pane_id"] as? String
                    case .down:
                        guard let current = target.paneID else {
                            return StepOutcome(status: .failed, detail: "no_pane")
                        }
                        let result = try client.request(
                            method: "pane.split",
                            params: ["pane_id": current, "direction": "down"]
                        )
                        paneID = result["pane_id"] as? String
                    case .right, .none:
                        guard let current = target.paneID else {
                            return StepOutcome(status: .failed, detail: "no_pane")
                        }
                        let result = try client.request(
                            method: "pane.split",
                            params: ["pane_id": current, "direction": "right"]
                        )
                        paneID = result["pane_id"] as? String
                    }
                    guard let paneID else {
                        return StepOutcome(status: .failed, detail: "no_pane")
                    }
                    _ = try client.request(
                        method: "pane.send",
                        params: ["pane_id": paneID, "text": command + "\n"]
                    )
                    return StepOutcome(status: .ok, detail: "pane \(paneID)")
                } catch {
                    return StepOutcome(status: .failed, detail: "daemon_error")
                }
            }.value
        },
        send: { pane, text in
            let payload = text.hasSuffix("\n") ? text : text + "\n"
            return await Task.detached(priority: .userInitiated) {
                do {
                    let client = try DavinciClient(onWake: {})
                    try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
                    _ = try client.request(
                        method: "pane.send",
                        params: ["pane_id": pane, "text": payload]
                    )
                    return StepOutcome(status: .ok)
                } catch {
                    return StepOutcome(status: .failed, detail: "daemon_error")
                }
            }.value
        },
        read: { pane in
            await Task.detached(priority: .userInitiated) {
                do {
                    let client = try DavinciClient(onWake: {})
                    try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
                    let result = try client.request(
                        method: "pane.read",
                        params: ["pane_id": pane, "source": "screen", "limit_bytes": 16_384]
                    )
                    return AskReadResult(
                        text: result["text"] as? String ?? "",
                        truncated: result["truncated"] as? Bool ?? false
                    )
                } catch {
                    return AskReadResult(error: "daemon_error")
                }
            }.value
        }
    )

    @MainActor
    private static func focusTarget() -> (windowID: String?, paneID: String?, tabCount: Int) {
        let registry = AgentWindowRegistry.shared
        let window = NSApp.keyWindow ?? registry.entries.first?.window
        guard let window, let session = registry.session(for: window) else {
            return (nil, nil, 0)
        }
        return (session.agentWindowID, session.selectedPaneID, session.tabs.count)
    }
}

public extension Notification.Name {
    /// Posted when the `ask` action opens typed Ask. P20.2's capsule listens.
    static let davinciAskOpenTyped = Notification.Name("davinci.ask.openTyped")
}

/// The one Ask loop (P20.5): instant first, then a streaming brain turn whose
/// complete lines run through the parser, the gate and the executor while the
/// model keeps writing.
@MainActor
public final class AskLoop {
    public static let shared = AskLoop()

    public internal(set) var state: AskState = .idle
    public private(set) var sessionCounter: UInt64 = 0
    public private(set) var lastError: String?

    // Test and host seams.
    public var configProvider: () -> AppConfig = { AgentWindowRegistry.shared.configuration() }
    public var brainResolver: ((AppConfig) async throws -> AskBrainChoice)?
    public var router: AgentRouter = .shared
    public var daVinci: AskDaVinciRunner = .live
    public var wholeMacDriver: WholeMacDriver?
    public var companion: any Companion = CompanionOverlay.shared
    public var surfaces: () -> (any AskSurfaces)? = { AskSurfaceRegistry.current }
    public var confirmationHandler: ((String, SurfaceAnchor) async -> Bool)?
    public var statsLog: AskStatsLog = .shared
    public var settleTimeout: Duration = .milliseconds(300)
    public var maxTurns = 12
    public var clock: () -> Date = { Date() }

    private var task: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var runContext: RunContext?
    private var lastPartial: String?
    private let askContext = AgentCallContext(clientKind: "ask", agentName: "Ask")

    private init() {
        _ = StopSwitch.shared.addHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
    }

    // MARK: Entry points

    /// A final transcript or typed request. Returns the session number.
    @discardableResult
    public func submit(text: String) -> UInt64 {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sessionCounter }
        settleTask?.cancel()
        settleTask = nil
        lastPartial = nil
        lastError = nil
        let normalized = InstantNormalizer.normalize(trimmed)
        let panel = AskPanelState.shared
        panel.begin(request: trimmed)

        if let current = runContext, current.speculative, !current.cancelled {
            if current.normalized == normalized {
                current.keyUpAt = clock()
                current.speculative = false
                // Only committed transcripts belong in the panel. Replay any
                // harmless steps already completed during speculative speech.
                for (step, outcome) in zip(current.historySteps, current.historyResults) {
                    panel.noteStep(step.panelTitle, result: AskStepResult(outcome.status))
                }
                current.signalFinal()
                state = .planning
                return current.sessionID
            }
            cancelCurrent()
        } else if runContext != nil {
            cancelCurrent()
        }

        sessionCounter &+= 1
        let context = RunContext(
            text: trimmed,
            normalized: normalized,
            sessionID: sessionCounter,
            keyUpAt: clock(),
            speculative: false
        )
        context.finalSubmitted = true
        runContext = context
        task = Task { @MainActor [weak self] in
            await self?.runFinal(context)
        }
        return context.sessionID
    }

    /// A partial transcript while the person is still speaking. When it holds
    /// still for `DesignTokens.Ask.partialSettle` and is not an instant
    /// command, a speculative turn starts.
    public func partial(_ text: String) {
        guard runContext == nil || runContext?.speculative == true else { return }
        if state != .listening { state = .listening }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lastPartial = trimmed
        settleTask?.cancel()
        settleTask = nil
        let normalized = InstantNormalizer.normalize(trimmed)
        guard !normalized.isEmpty, InstantCommands.match(trimmed) == nil else { return }
        if let current = runContext, current.speculative, !current.cancelled {
            if current.normalized == normalized { return }
            cancelCurrent()
        }
        let expected = trimmed
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(DesignTokens.Ask.partialSettle))
            guard let self, !Task.isCancelled, self.lastPartial == expected else { return }
            self.startSpeculative(expected)
        }
    }

    /// Cancel the current run: stop the provider, deny any pending
    /// confirmation and release every held key and mouse button.
    public func stop() {
        settleTask?.cancel()
        settleTask = nil
        lastPartial = nil
        let context = runContext
        runContext = nil
        task?.cancel()
        task = nil
        if let context {
            context.cancel()
            if let provider = context.provider {
                Task { await provider.stop() }
            }
            cancelPendingConfirmation(context)
            if context.finalSubmitted {
                recordStats(context, doneAt: clock())
            }
        }
        if let driver = wholeMacDriver {
            driver.executor.releaseAll()
        } else {
            MacHands.executor.releaseAll()
        }
        AgentConsentGate.shared.stop(agent: askContext)
        AskPanelState.shared.noteStopped()
        AskPanelController.shared.hideSteps()
        state = .stopped
    }

    public func openTyped() {
        NotificationCenter.default.post(name: .davinciAskOpenTyped, object: nil)
    }

    /// Restore every seam to its app default. Tests call this before and after
    /// each scenario.
    public func resetForTests() {
        task?.cancel()
        settleTask?.cancel()
        task = nil
        settleTask = nil
        if let provider = runContext?.provider {
            Task { await provider.stop() }
        }
        cancelPendingConfirmationIfNeeded()
        runContext = nil
        state = .idle
        sessionCounter = 0
        lastError = nil
        lastPartial = nil
        configProvider = { AgentWindowRegistry.shared.configuration() }
        brainResolver = nil
        router = .shared
        daVinci = .live
        wholeMacDriver = nil
        companion = CompanionOverlay.shared
        surfaces = { AskSurfaceRegistry.current }
        confirmationHandler = nil
        statsLog = .shared
        settleTimeout = .milliseconds(300)
        maxTurns = 12
        clock = { Date() }
    }

    // MARK: Run state

    @MainActor
    final class RunContext {
        let text: String
        let normalized: String
        let sessionID: UInt64
        var keyUpAt: Date
        var speculative: Bool
        var finalSubmitted: Bool
        var cancelled = false
        var provider: (any BrainProvider)?
        var route = "instant"
        var firstFeedbackAt: Date?
        var firstActionAt: Date?
        var sawFirstChunk = false
        var doneGiven = false
        var denied = false
        var historySteps: [Step] = []
        var historyResults: [StepOutcome] = []
        var notes: [String] = []
        var pendingConfirmToken: UUID?
        var pendingConfirm: CheckedContinuation<Bool, Never>?
        var confirmCardID: String?
        var finalWaiter: CheckedContinuation<Void, Never>?
        var statsRecorded = false

        init(
            text: String,
            normalized: String,
            sessionID: UInt64,
            keyUpAt: Date,
            speculative: Bool
        ) {
            self.text = text
            self.normalized = normalized
            self.sessionID = sessionID
            self.keyUpAt = keyUpAt
            self.speculative = speculative
            self.finalSubmitted = !speculative
        }

        func noteFeedback(_ now: Date) {
            if firstFeedbackAt == nil { firstFeedbackAt = now }
        }

        func noteAction(_ now: Date) {
            if firstActionAt == nil { firstActionAt = now }
        }

        func waitForFinal() async {
            if finalSubmitted || cancelled { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if finalSubmitted || cancelled {
                    continuation.resume()
                    return
                }
                finalWaiter = continuation
            }
        }

        func signalFinal() {
            finalSubmitted = true
            let waiter = finalWaiter
            finalWaiter = nil
            waiter?.resume()
        }

        func cancel() {
            cancelled = true
            let waiter = finalWaiter
            finalWaiter = nil
            waiter?.resume()
        }
    }

    @MainActor
    final class TurnState {
        let config: AppConfig
        var driver: WholeMacDriver?
        var wholeMacEnabled = false
        var driveEnabled = false
        var elements: [Element] = []
        var mapping = FrameMapping()
        var frame: Frame?
        var target: WholeMacTarget?
        var observationBefore: WholeMacObservation?

        init(config: AppConfig) {
            self.config = config
        }
    }

    // MARK: Speculative turn

    private func startSpeculative(_ text: String) {
        guard runContext == nil || runContext?.speculative == true else { return }
        let normalized = InstantNormalizer.normalize(text)
        guard !normalized.isEmpty, InstantCommands.match(text) == nil else { return }
        sessionCounter &+= 1
        let context = RunContext(
            text: text,
            normalized: normalized,
            sessionID: sessionCounter,
            keyUpAt: clock(),
            speculative: true
        )
        runContext = context
        state = .planning
        task = Task { @MainActor [weak self] in
            await self?.runFinal(context)
        }
    }

    private func cancelCurrent() {
        guard let context = runContext else { return }
        runContext = nil
        task?.cancel()
        task = nil
        context.cancel()
        if let provider = context.provider {
            Task { await provider.stop() }
        }
        cancelPendingConfirmation(context)
    }

    private func cancelPendingConfirmation(_ context: RunContext) {
        if let token = context.pendingConfirmToken {
            context.pendingConfirmToken = nil
            let continuation = context.pendingConfirm
            context.pendingConfirm = nil
            continuation?.resume(returning: false)
            _ = token
        }
        if let cardID = context.confirmCardID {
            context.confirmCardID = nil
            AnswersAndMarksController.shared.respond(to: cardID, allow: false)
        }
    }

    private func cancelPendingConfirmationIfNeeded() {
        if let context = runContext {
            cancelPendingConfirmation(context)
        }
    }

    // MARK: The loop

    private func runFinal(_ context: RunContext) async {
        // A request can be replaced before its main-actor task first runs.
        guard runContext === context, !context.cancelled, !Task.isCancelled else { return }
        defer {
            if runContext === context, context.finalSubmitted {
                AskPanelState.shared.setBusy(false)
            }
        }
        let config = configProvider()

        // 1. Instant commands.
        if let match = InstantCommands.match(context.text) {
            state = .instant
            context.route = "instant"
            context.noteFeedback(clock())
            let panel = AskPanelState.shared
            let row = panel.noteStep(match.run.panelTitle)
            let result: AskStepResult
            switch match.run {
            case .action, .config:
                let applied = await InstantCommands.apply(
                    match.run,
                    router: router,
                    context: askContext
                )
                result = applied ? .allowed : .failed
            case .surface(let action):
                result = InstantCommands.applySurface(action, surfaces: surfaces()) ? .allowed : .failed
            case .mac, .scroll:
                let turn = TurnState(config: config)
                let driver = wholeMacEnabled(config: config) ? resolveWholeMacDriver() : nil
                turn.driver = driver
                turn.wholeMacEnabled = driver != nil
                turn.driveEnabled = config.ask.wholeMac == .drive
                if let driver {
                    let prepared = await driver.prepareTurn()
                    turn.observationBefore = prepared.observation
                    turn.elements = prepared.observation.elements
                    turn.mapping = prepared.mapping
                    turn.frame = prepared.frame
                    turn.target = prepared.observation.target
                }
                let step: Step
                if case .mac(let raw) = match.run {
                    step = raw
                } else if case .scroll(let dx, let dy) = match.run {
                    step = scrollStep(dx: dx, dy: dy, turn: turn)
                } else {
                    step = .done("")
                }
                if turn.wholeMacEnabled {
                    let outcome = await executeStep(step, request: context.text, context: context, turn: turn)
                    result = AskStepResult(outcome.status)
                } else {
                    result = .denied
                    context.denied = true
                    context.notes.append("whole_mac_off")
                }
            }
            if runContext === context {
                if context.cancelled || Task.isCancelled {
                    state = .stopped
                } else {
                    panel.resolveStep(row, result: result)
                    context.noteAction(clock())
                    recordStats(context, doneAt: clock())
                    state = .done
                }
            }
            return
        }

        state = .planning

        // 2. Resolve the brain.
        let choice: AskBrainChoice
        do {
            if let resolver = brainResolver {
                choice = try await resolver(config)
            } else {
                choice = try await AskDefaultBrainResolver.resolve(config: config)
            }
        } catch let error as AskBrainResolutionError {
            context.route = "unconfigured"
            switch error {
            case .notConfigured(let message): lastError = message
            case .missingKey: lastError = "Add the API key in Settings."
            }
            context.notes.append("no_brain")
            if runContext === context {
                if context.cancelled || Task.isCancelled {
                    state = .stopped
                } else {
                    recordStats(context, doneAt: clock())
                    state = .done
                }
            }
            return
        } catch {
            context.route = "unconfigured"
            lastError = "The Ask brain could not be reached."
            if runContext === context {
                state = (context.cancelled || Task.isCancelled) ? .stopped : .done
            }
            return
        }
        if context.cancelled || Task.isCancelled {
            if runContext === context { state = .stopped }
            return
        }
        context.provider = choice.provider
        context.route = choice.route
        context.noteFeedback(context.keyUpAt)

        let wholeMac = wholeMacEnabled(config: config)
        let driver = wholeMac ? resolveWholeMacDriver() : nil

        var turns = 0
        var hitLimit = true
        while turns < maxTurns {
            if context.cancelled || Task.isCancelled { break }
            turns += 1
            if state != .acting { state = .planning }
            let turn = TurnState(config: config)
            turn.driver = driver
            turn.wholeMacEnabled = driver != nil
            turn.driveEnabled = config.ask.wholeMac == .drive
            turn.mapping = FrameMapping()
            if let driver {
                let prepared = await driver.prepareTurn()
                turn.observationBefore = prepared.observation
                turn.elements = prepared.observation.elements
                turn.mapping = prepared.mapping
                turn.frame = prepared.frame
                turn.target = prepared.observation.target
            }
            var brainTurn = BrainTurn(
                request: context.text,
                state: AgentAppState.snapshot(),
                steps: context.historySteps,
                results: context.historyResults,
                notes: context.notes,
                elements: driver != nil ? turn.elements : nil,
                frame: turn.frame
            )
            if driver == nil {
                brainTurn.elements = nil
                brainTurn.frame = nil
            }
            let frameRect: CGRect? = turn.frame.map {
                CGRect(origin: .zero, size: $0.pixelSize)
            }
            var parser = StepParser(
                frame: frameRect,
                elementIndices: driver != nil ? Set(turn.elements.map(\.index)) : nil
            )
            let stream = choice.provider.stream(brainTurn)
            var stopTurn = false
            do {
                for try await chunk in stream {
                    if context.cancelled || Task.isCancelled {
                        stopTurn = true
                        break
                    }
                    if !context.sawFirstChunk {
                        context.sawFirstChunk = true
                        context.noteFeedback(clock())
                    }
                    let steps = parser.feed(chunk)
                    if !steps.isEmpty {
                        stopTurn = await process(
                            steps,
                            context: context,
                            turn: turn
                        )
                    }
                    if stopTurn { break }
                }
            } catch {
                if context.cancelled || Task.isCancelled {
                    stopTurn = true
                } else {
                    context.notes.append("brain_error")
                }
            }
            if !stopTurn {
                stopTurn = await process(parser.finish(), context: context, turn: turn)
            }
            if context.cancelled || Task.isCancelled { break }
            if context.denied || context.doneGiven { hitLimit = false; break }
            if stopTurn && context.cancelled { break }

            // A speculative turn with no key-up yet waits at the end of its
            // stream too; a new partial cancels it.
            if context.speculative && !context.finalSubmitted {
                await context.waitForFinal()
                if context.cancelled || Task.isCancelled { break }
                if context.doneGiven { hitLimit = false; break }
            }

            if let driver, let before = turn.observationBefore {
                let after = await driver.observe()
                if driver.localDone(before: before, after: after) {
                    hitLimit = false
                    break
                }
            }

            // End of stream: unless `done` was given, wait for a frame change
            // or the settle timeout, then plan the next turn.
            if let driver {
                _ = await driver.waitForChange(timeout: settleTimeout)
            } else {
                try? await Task.sleep(for: settleTimeout)
            }
        }
        _ = hitLimit

        if context.cancelled || Task.isCancelled {
            if runContext === context { state = .stopped }
            if context.finalSubmitted { recordStats(context, doneAt: clock()) }
            return
        }
        context.noteAction(clock())
        recordStats(context, doneAt: clock())
        state = .done
    }

    private func process(
        _ steps: [Step],
        context: RunContext,
        turn: TurnState
    ) async -> Bool {
        for step in steps {
            if context.cancelled || Task.isCancelled { return true }
            if context.speculative && !context.finalSubmitted {
                if !Self.speculativeAllowed(step) {
                    await context.waitForFinal()
                }
                if context.cancelled || Task.isCancelled { return true }
            }
            let panel = AskPanelState.shared
            let row = context.finalSubmitted ? panel.noteStep(step.panelTitle) : nil
            let outcome = await executeStep(
                step,
                request: context.text,
                context: context,
                turn: turn
            )
            if runContext === context, context.finalSubmitted, !context.cancelled {
                let result = AskStepResult(outcome.status)
                if let row {
                    panel.resolveStep(row, result: result)
                } else {
                    // The transcript became final while this step was running.
                    panel.noteStep(step.panelTitle, result: result)
                }
            }
            context.historySteps.append(step)
            context.historyResults.append(outcome)
            if case .done(let summary) = step {
                context.notes.append(summary)
                context.doneGiven = true
            }
            if outcome.status == .stopped {
                context.cancelled = true
                return true
            }
            if context.denied || context.cancelled || Task.isCancelled { return true }
        }
        return false
    }

    // MARK: Step execution

    private func executeStep(
        _ step: Step,
        request: String,
        context: RunContext,
        turn: TurnState
    ) async -> StepOutcome {
        switch step {
        case .say, .answer, .point, .circle, .highlight, .box, .arrow, .step,
             .note, .edit, .move, .pin, .erase, .clear:
            let owner = surfaces() ?? AnswersAndMarksController.shared
            switch step {
            case .edit(let id, let change):
                owner.edit(id, change)
            case .move(let id, let anchor):
                (owner as? AnswersAndMarksController)?.move(id, anchor)
            case .pin(let id):
                (owner as? AnswersAndMarksController)?.pin(id)
            case .erase(let id):
                owner.erase(id)
            case .clear:
                owner.clear()
            default:
                _ = owner.show(step, anchor: .pointer)
            }
            return StepOutcome(status: .ok, detail: "shown")
        case .done(let summary):
            context.doneGiven = true
            return StepOutcome(status: .ok, detail: summary)
        case .ask(let question):
            state = .confirming
            let allowed = await confirm(
                question: question,
                anchor: .pointer,
                context: context
            )
            state = .acting
            if allowed {
                return StepOutcome(status: .ok, detail: "answered")
            }
            context.denied = true
            return StepOutcome(status: .denied, detail: "denied")
        case .wait(let milliseconds):
            return await wait(milliseconds: milliseconds, context: context)
        default:
            break
        }

        let gateContext = GateContext(
            personRequest: request,
            driveEnabled: turn.driveEnabled,
            elements: turn.elements,
            paneProgram: paneProgram(for: step),
            paneAtPrompt: true
        )
        let verdict = Gate.check(step, context: gateContext)
        if case .deny(let reason) = verdict {
            return StepOutcome(status: .denied, detail: reason)
        }
        let macStep = Self.isMacStep(step)
        if macStep && !turn.wholeMacEnabled {
            return StepOutcome(status: .denied, detail: "whole_mac_off")
        }

        // The companion starts moving while the gate decides and the person
        // confirms, not after.
        var moveTask: Task<Void, Never>?
        if macStep {
            let point = companionPoint(for: step, mapping: turn.mapping, elements: turn.elements, target: turn.target)
            let label = Self.stepLabel(step)
            let companion = self.companion
            moveTask = Task { @MainActor in
                await companion.move(to: point, label: label)
            }
        }
        if case .confirm(let reason) = verdict {
            let allowed = await confirm(
                question: Self.confirmQuestion(for: step, reason: reason, elements: turn.elements),
                anchor: Self.anchor(for: step, elements: turn.elements),
                context: context
            )
            if !allowed {
                moveTask?.cancel()
                context.denied = true
                return StepOutcome(status: .denied, detail: "denied")
            }
        }
        if context.cancelled || Task.isCancelled {
            moveTask?.cancel()
            return StepOutcome(status: .stopped, detail: "stopped")
        }
        if let moveTask { await moveTask.value }
        if context.cancelled || Task.isCancelled {
            return StepOutcome(status: .stopped, detail: "stopped")
        }

        if macStep {
            guard let driver = turn.driver else {
                return StepOutcome(status: .failed, detail: "no_driver")
            }
            context.noteAction(clock())
            state = .acting
            if case .open(let destination) = step {
                let outcome = await driver.handleOpen(destination)
                if let target = driver.activeTarget { turn.target = target }
                return outcome
            }
            return await driver.dispatch(
                step,
                mapping: turn.mapping,
                driveEnabled: turn.driveEnabled,
                target: turn.target
            )
        }

        context.noteAction(clock())
        state = .acting
        return await executeDaVinci(step, context: context, turn: turn)
    }

    private func executeDaVinci(
        _ step: Step,
        context: RunContext,
        turn: TurnState
    ) async -> StepOutcome {
        switch step {
        case .doAction(let id, let pane):
            var params: [String: JSONValue] = ["action": .string(id)]
            if let pane { params["pane"] = .string(pane) }
            let payload = JSONValue.object(params)
            if let refusal = await AgentConsentGate.shared.refusal(
                method: "actions.invoke",
                params: payload,
                context: askContext
            ) {
                return refusal.code == "cancelled"
                    ? StepOutcome(status: .stopped, detail: "stopped")
                    : StepOutcome(status: .denied, detail: refusal.message)
            }
            switch await router.handle(method: "actions.invoke", params: payload, context: askContext) {
            case .success(let value):
                let ran = value["ran"]?.boolValue ?? false
                return StepOutcome(status: ran ? .ok : .failed, detail: ran ? "ran" : "not_available")
            case .failure(let error):
                return StepOutcome(status: error.code == "cancelled" ? .stopped : .failed, detail: error.code)
            }
        case .set(let key, let value):
            let json = configValue(key: key, raw: value)
            let payload: JSONValue = .object(["key": .string(key), "value": json])
            if let refusal = await AgentConsentGate.shared.refusal(
                method: "config.set",
                params: payload,
                context: askContext
            ) {
                return StepOutcome(status: .denied, detail: refusal.message)
            }
            switch await router.handle(method: "config.set", params: payload, context: askContext) {
            case .success(let value):
                return StepOutcome(status: .ok, detail: value["applied"]?.boolValue == true ? "applied" : "unchanged")
            case .failure(let error):
                return StepOutcome(status: .failed, detail: error.code)
            }
        case .run(let command, let split):
            return await daVinci.run(command, split)
        case .send(let pane, let text):
            if let refusal = await AgentConsentGate.shared.requireInputGrant(
                pane: pane,
                context: askContext
            ) {
                return refusal.code == "cancelled"
                    ? StepOutcome(status: .stopped, detail: "stopped")
                    : StepOutcome(status: .denied, detail: refusal.message)
            }
            return await daVinci.send(pane, text)
        case .read(let pane):
            if let refusal = await AgentConsentGate.shared.requireContentGrant(
                pane: pane,
                context: askContext
            ) {
                return refusal.code == "cancelled"
                    ? StepOutcome(status: .stopped, detail: "stopped")
                    : StepOutcome(status: .denied, detail: refusal.message)
            }
            let result = await daVinci.read(pane)
            if let error = result.error {
                return StepOutcome(status: .failed, detail: error)
            }
            let suffix = result.truncated ? "\n(truncated)" : ""
            return StepOutcome(status: .ok, detail: result.text + suffix)
        default:
            return StepOutcome(status: .failed, detail: "unsupported_step")
        }
    }

    // MARK: Confirmation

    private func confirm(
        question: String,
        anchor: SurfaceAnchor,
        context: RunContext
    ) async -> Bool {
        state = .confirming
        if let handler = confirmationHandler {
            let allowed = await handler(question, anchor)
            if state == .confirming { state = .acting }
            return allowed
        }
        let token = UUID()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            context.pendingConfirmToken = token
            context.pendingConfirm = continuation
            let cardID = AnswersAndMarksController.shared.showConfirmation(
                question: question,
                anchor: anchor,
                onAllow: { [weak self] in
                    self?.resolveConfirm(context: context, token: token, allow: true)
                },
                onDeny: { [weak self] in
                    self?.resolveConfirm(context: context, token: token, allow: false)
                }
            )
            context.confirmCardID = cardID
            if context.cancelled {
                resolveConfirm(context: context, token: token, allow: false)
            }
        }
    }

    private func resolveConfirm(context: RunContext, token: UUID, allow: Bool) {
        guard context.pendingConfirmToken == token, let continuation = context.pendingConfirm else {
            return
        }
        context.pendingConfirmToken = nil
        context.pendingConfirm = nil
        context.confirmCardID = nil
        if state == .confirming { state = .acting }
        continuation.resume(returning: allow)
    }

    // MARK: Helpers

    private func wholeMacEnabled(config: AppConfig) -> Bool {
        config.ask.wholeMac != .off
    }

    private func resolveWholeMacDriver() -> WholeMacDriver {
        if let wholeMacDriver { return wholeMacDriver }
        let driver = WholeMacDriver.live()
        wholeMacDriver = driver
        return driver
    }

    private func scrollStep(dx: Double, dy: Double, turn: TurnState) -> Step {
        let size: CGSize
        if let frame = turn.frame, frame.pixelSize.width > 0 {
            size = frame.pixelSize
        } else if let target = turn.target, target.windowFrame.width > 0 {
            size = target.windowFrame.size
        } else {
            size = CGSize(width: 400, height: 300)
        }
        let point = CGPoint(x: size.width / 2, y: size.height / 2)
        return .scroll(at: point, dx: dx * Double(size.width), dy: dy * Double(size.height))
    }

    private func wait(milliseconds: Int, context: RunContext) async -> StepOutcome {
        var remaining = max(0, milliseconds)
        while remaining > 0 {
            if context.cancelled || Task.isCancelled {
                return StepOutcome(status: .stopped, detail: "stopped")
            }
            let slice = min(remaining, 10)
            try? await Task.sleep(for: .milliseconds(slice))
            remaining -= slice
        }
        if context.cancelled || Task.isCancelled {
            return StepOutcome(status: .stopped, detail: "stopped")
        }
        return StepOutcome(status: .ok)
    }

    private func paneProgram(for step: Step) -> String? {
        guard case .doAction(_, let pane) = step else { return nil }
        let id: String?
        if let pane {
            id = pane
        } else {
            let registry = AgentWindowRegistry.shared
            let window = NSApp.keyWindow ?? registry.entries.first?.window
            id = window.flatMap { registry.session(for: $0)?.selectedPaneID }
        }
        guard let id, let host = AgentWindowRegistry.shared.host(ofPane: id) else { return nil }
        return host.session.agentPaneDetails(paneID: id)?.program
    }

    private func configValue(key: String, raw: String) -> JSONValue {
        let type = ConfigSchema.entry(for: key)?.type
        switch type {
        case .bool:
            switch raw.lowercased() {
            case "true", "on", "yes", "1": return .bool(true)
            case "false", "off", "no", "0": return .bool(false)
            default: return .string(raw)
            }
        case .int, .double:
            if let number = Double(raw), number.isFinite { return .number(number) }
            return .string(raw)
        default:
            return .string(raw)
        }
    }

    private func recordStats(_ context: RunContext, doneAt: Date) {
        guard !context.statsRecorded else { return }
        context.statsRecorded = true
        let keyUp = context.keyUpAt
        let feedback = context.firstFeedbackAt.map { max(0, $0.timeIntervalSince(keyUp) * 1000) }
        let action = context.firstActionAt.map { max(0, $0.timeIntervalSince(keyUp) * 1000) }
        let done = max(0, doneAt.timeIntervalSince(keyUp) * 1000)
        statsLog.record(
            route: context.route,
            firstFeedbackMS: feedback,
            firstActionMS: action,
            doneMS: done
        )
    }

    private static func speculativeAllowed(_ step: Step) -> Bool {
        switch step {
        case .read, .wait:
            return true
        case .say, .answer, .point, .circle, .highlight, .box, .arrow, .step,
             .note, .edit, .move, .pin, .erase, .clear:
            return true
        case .doAction(let id, _):
            guard let action = ShortcutAction(rawValue: id) else { return false }
            switch action.effect {
            case .read, .view: return true
            default: return false
            }
        default:
            return false
        }
    }

    private static func isMacStep(_ step: Step) -> Bool {
        switch step {
        case .open, .press, .focus, .typeInto, .click, .doubleClick, .rightClick,
             .drag, .scroll, .key, .typeText, .holdMouse, .releaseMouse, .movePointer:
            return true
        default:
            return false
        }
    }

    private static func stepLabel(_ step: Step) -> String {
        let line = step.line
        return line.count <= 48 ? line : String(line.prefix(47)) + "\u{2026}"
    }

    private static func anchor(for step: Step, elements: [Element]) -> SurfaceAnchor {
        switch step {
        case .press(let index), .focus(let index), .typeInto(let index, _):
            return elements.contains(where: { $0.index == index }) ? .element(index) : .pointer
        default:
            return .pointer
        }
    }

    private static func confirmQuestion(
        for step: Step,
        reason: String,
        elements: [Element]
    ) -> String {
        switch step {
        case .key(let chord):
            return "Allow Ask to press \(chord)?"
        case .typeText, .typeInto:
            return "Allow Ask to type text with a line break?"
        case .open:
            return "Allow Ask to open that mail draft?"
        case .press(let index):
            if let element = elements.first(where: { $0.index == index }), !element.name.isEmpty {
                return "Allow Ask to press \u{201C}\(element.name)\u{201D}?"
            }
            return "Allow Ask to press that control?"
        case .doAction(let id, _):
            if let action = ShortcutAction(rawValue: id) {
                return "Allow Ask to \(action.title.lowercased())?"
            }
            return "Allow Ask to run that action?"
        default:
            let sentence = reason.prefix(1).uppercased() + reason.dropFirst()
            return "\(sentence). Allow it?"
        }
    }

    private func companionPoint(
        for step: Step,
        mapping: FrameMapping,
        elements: [Element],
        target: WholeMacTarget?
    ) -> CGPoint {
        func elementCenter(_ index: Int) -> CGPoint? {
            guard let element = elements.first(where: { $0.index == index }) else { return nil }
            return CGPoint(x: element.frame.midX, y: element.frame.midY)
        }
        switch step {
        case .press(let index), .focus(let index), .typeInto(let index, _):
            if let point = elementCenter(index) { return point }
        case .click(let point), .doubleClick(let point), .rightClick(let point),
             .movePointer(let point):
            return mapping.screenPoint(fromFramePoint: point)
        case .drag(let from, _):
            return mapping.screenPoint(fromFramePoint: from)
        case .scroll(let at, _, _):
            return mapping.screenPoint(fromFramePoint: at)
        default:
            break
        }
        if let target, target.windowFrame.width > 0 {
            return CGPoint(x: target.windowFrame.midX, y: target.windowFrame.midY)
        }
        return NSEvent.mouseLocation
    }
}
