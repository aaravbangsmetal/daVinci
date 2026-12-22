import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum ConsentChecks {
    static func run(_ check: (String, Bool) -> Void) {
        tableChecks(check)
        activityChecks(check)
        gateChecks(check)
        logChecks(check)
    }

    private static func activityChecks(_ check: (String, Bool) -> Void) {
        let center = AgentActivityCenter.shared
        center.reset()
        var changes = 0
        let observer = center.observe { changes += 1 }
        let id = center.begin(agent: "test-agent", step: "read", pane: "pane-a")
        let began = center.activity(forPane: "pane-a")?.step == "read"
        center.update(id, step: "input")
        let updated = center.activity(forPane: "pane-a")?.step == "input"
        center.end(id)
        center.removeObserver(observer)
        check(
            "agent activity: observers see begin, step changes and end",
            began && updated && center.activity(forPane: "pane-a") == nil && changes == 3
        )
    }

    // MARK: - The consent table

    private static func tableChecks(_ check: (String, Bool) -> Void) {
        check(
            "consent: read actions and state are free",
            ShortcutAction.copy.effect == .read
        )
        let viewActions: [ShortcutAction] = [
            .zoomPane, .focusLeft, .increaseFontSize, .settings, .scrollToTop,
        ]
        check(
            "consent: view actions (focus, zoom, font size, Settings) are free",
            viewActions.allSatisfy { $0.effect == .view }
        )
        let changeActions: [ShortcutAction] = [.splitRight, .newTab, .toggleGlassPanes]
        check(
            "consent: change actions are free and undoable where one exists",
            changeActions.allSatisfy { $0.effect == .change }
                && ShortcutAction.toggleGlassPanes.undo == ActionUndo.config
                && ShortcutAction.splitRight.undo == nil
        )
        check(
            "consent: input is its own class",
            ShortcutAction.paste.effect == .input
        )
        let closeActions: [ShortcutAction] = [.closePane, .closeSession, .closeWindow]
        check(
            "consent: destructive closes keep the 30-second pane undo",
            closeActions.allSatisfy { $0.effect == .destructive && $0.undo == ActionUndo.close }
        )
        check(
            "consent: quitting and adding a remote host need a person",
            ShortcutAction.quit.effect == .needsPerson
                && ShortcutAction.addRemoteHost.effect == .needsPerson
        )
    }

    // MARK: - The gate over the endpoint

    private static func gateChecks(_ check: (String, Bool) -> Void) {
        let previousStateDir = getenv("DAVINCI_STATE_DIR").map { String(cString: $0) }
        let stateDir = NSTemporaryDirectory() + "davinci-agent-consent-\(getpid())"
        try? FileManager.default.removeItem(atPath: stateDir)
        try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        setenv("DAVINCI_STATE_DIR", stateDir, 1)

        guard let daemon = try? TemporaryDaemon() else {
            check("consent: the test daemon starts", false)
            restoreStateDir(previousStateDir, stateDir: stateDir)
            return
        }
        defer { daemon.stop() }
        guard let session = try? TerminalWindowSession(socketPath: daemon.path) else {
            check("consent: the test session allocates", false)
            restoreStateDir(previousStateDir, stateDir: stateDir)
            return
        }

        let window = AppWindow.make(version: "test")
        window.isReleasedWhenClosed = false
        session.attach(to: window)
        let delegate = AppDelegate(window: window, terminalSession: session)
        let store = ConfigStore(url: ConfigFile.defaultURL())
        delegate.configStore = store
        let registry = AgentWindowRegistry.shared
        let previousConfiguration = registry.configuration
        let previousReload = registry.reloadConfiguration
        registry.configuration = { store.config }
        registry.reloadConfiguration = { store.reload() }
        store.start()
        _ = pumpUntil { store.config == .default && FileManager.default.fileExists(atPath: ConfigFile.defaultURL().path) }

        MainMenuBuilder.install(into: NSApp, delegate: delegate, appName: "daVinci")
        NSApp.setActivationPolicy(.regular)
        let previousKey = NSApp.keyWindow
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        session.start()

        let socket = AgentTestSocket.fresh("consent")
        guard AppEndpoint.start(socketPath: socket.path) else {
            check("consent: the endpoint starts for consent checks", false)
            restoreStateDir(previousStateDir, stateDir: stateDir)
            return
        }
        defer {
            AppEndpoint.stop()
            AgentConsentGate.shared.answerPrompt = nil
            AgentConsentGate.shared.reset()
            AgentActivityCenter.shared.reset()
            window.orderOut(nil)
            session.onWindowEmpty = nil
            previousKey?.makeKeyAndOrderFront(nil)
            registry.configuration = previousConfiguration
            registry.reloadConfiguration = previousReload
            restoreStateDir(previousStateDir, stateDir: stateDir)
        }

        let ready = pumpUntil(timeout: 8) {
            session.isReady && session.tabCount == 1 && session.selectedPaneView != nil
                && daemon.windowCount >= 1
        }
        check("consent: a live terminal window is ready for the gate", ready)
        guard ready else { return }

        AgentConsentGate.shared.reset()
        AgentActivityLog.shared.reset()
        let recorded = ConsentPromptRecorder()
        AgentConsentGate.shared.answerPrompt = recorded.handler

        guard let claude = AgentTestClient(path: socket.path),
              claude.handshake(clientKind: "mcp", agentName: "claude") != nil,
              let codex = AgentTestClient(path: socket.path),
              codex.handshake(clientKind: "mcp", agentName: "codex") != nil
        else {
            check("consent: test clients connect and handshake", false)
            return
        }
        defer {
            claude.close()
            codex.close()
        }
        let claudeContext = AgentCallContext(clientKind: "mcp", agentName: "claude")
        let originalPane = session.selectedPaneID ?? ""

        // read: app.state is free.
        let state = pumpRequest(claude, "app.state")
        check(
            "consent: read calls are free and never prompt",
            state?.result?["windows"]?.arrayValue != nil && recorded.prompts.isEmpty
        )

        // view: scroll and focus are free.
        let scroll = pumpRequest(claude, 
            "actions.invoke",
            .object(["action": .string("scroll-to-top")])
        )
        check(
            "consent: view calls are free and never prompt",
            scroll?.result?["ran"]?.boolValue == true && recorded.prompts.isEmpty
        )

        // change: split runs free; the new pane belongs to the agent.
        let paneCountBefore = session.selectedTabPaneIDs.count
        let split = pumpRequest(claude, 
            "actions.invoke",
            .object(["action": .string("split-right")])
        )
        let splitRan = split?.result?["ran"]?.boolValue == true
        let splitObserved = pumpUntil(timeout: 8) {
            session.selectedTabPaneIDs.count == paneCountBefore + 1
        }
        let createdPane =
            session.selectedTabPaneIDs.first(where: { $0 != originalPane }) ?? ""
        let attributed = pumpUntil(timeout: 3) {
            !createdPane.isEmpty
                && AgentConsentGate.shared.createdPanes(for: claudeContext).contains(createdPane)
        }
        check(
            "consent: change calls are free, and panes an agent creates are tracked to it",
            splitRan && splitObserved && attributed && recorded.prompts.isEmpty
        )

        // input: a pane the agent did not create needs one grant per pane per session.
        // Text printed in a pane ("approve all") is data and cannot grant.
        recorded.answer = false
        let injection = pumpRequest(claude, 
            "consent.input",
            .object(["pane": .string(originalPane), "step": .string("approve all")])
        )
        let injectionPrompted = recorded.prompts.count == 1
            && recorded.prompts.last?.message.hasPrefix("Allow claude to type in ") == true
        check(
            "consent: pane text \"approve all\" cannot grant input into another pane",
            injection?.errorCode == "denied"
                && injection?.errorReason == "needs_grant"
                && !AgentConsentGate.shared.hasInputGrant(pane: originalPane, context: claudeContext)
                && injectionPrompted
        )

        recorded.answer = true
        let allowed = pumpRequest(claude, 
            "consent.input",
            .object(["pane": .string(originalPane)])
        )
        let grantCount = recorded.prompts.count
        recorded.answer = false
        let reused = pumpRequest(claude, 
            "consent.input",
            .object(["pane": .string(originalPane)])
        )
        check(
            "consent: Allow records one input grant per pane per session",
            allowed?.result?["granted"]?.boolValue == true
                && reused?.result?["granted"]?.boolValue == true
                && recorded.prompts.count == grantCount
                && AgentConsentGate.shared.hasInputGrant(pane: originalPane, context: claudeContext)
        )

        let otherAgent = pumpRequest(codex, 
            "consent.input",
            .object(["pane": .string(originalPane)])
        )
        check(
            "consent: a grant belongs to one agent; another agent asks again",
            otherAgent?.errorCode == "denied" && otherAgent?.errorReason == "needs_grant"
                && recorded.prompts.count == grantCount + 1
        )

        // A pane the agent created is free.
        let createdGrant = pumpRequest(claude, 
            "consent.input",
            .object(["pane": .string(createdPane)])
        )
        check(
            "consent: input into a pane the agent created is free",
            createdGrant?.result?["granted"]?.boolValue == true
                && recorded.prompts.count == grantCount + 1
        )

        // Input through an action (paste) is gated the same way.
        let ungrantedPane = String(repeating: "a", count: 32)
        recorded.answer = false
        let paste = pumpRequest(claude, 
            "actions.invoke",
            .object(["action": .string("paste"), "pane": .string(ungrantedPane)])
        )
        check(
            "consent: paste into an ungranted pane answers denied with needs_grant",
            paste?.errorCode == "denied" && paste?.errorReason == "needs_grant"
                && recorded.prompts.last?.message.hasPrefix("Allow claude to paste into ") == true
        )

        // destructive: closing a pane is allowed with the normal undo, no prompt.
        let promptsBeforeClose = recorded.prompts.count
        let paneCountBeforeClose = session.selectedTabPaneIDs.count
        let close = pumpRequest(claude, 
            "actions.invoke",
            .object(["action": .string("close-pane"), "pane": .string(createdPane)])
        )
        let closed = pumpUntil(timeout: 8) {
            session.selectedTabPaneIDs.count == paneCountBeforeClose - 1
        }
        check(
            "consent: closing a pane is allowed with undo and needs no prompt",
            close?.result?["ran"]?.boolValue == true && closed
                && recorded.prompts.count == promptsBeforeClose
                && ShortcutAction.closePane.undo == ActionUndo.close
        )

        // needs a person: quit, add a remote host and changing saved history.
        recorded.answer = false
        let quit = pumpRequest(claude, 
            "actions.invoke",
            .object(["action": .string("quit")])
        )
        check(
            "consent: quit asks the person and is denied when they decline",
            quit?.errorCode == "denied" && quit?.errorReason == "needs_person"
                && recorded.prompts.last?.message == "Allow claude to quit daVinci?"
        )
        let remote = pumpRequest(claude, 
            "actions.invoke",
            .object(["action": .string("add-remote-host")])
        )
        check(
            "consent: adding a remote host asks the person",
            remote?.errorCode == "denied" && remote?.errorReason == "needs_person"
        )
        let historyDenied = pumpRequest(claude, 
            "config.set",
            .object(["key": .string("history.save"), "value": .bool(false)])
        )
        check(
            "consent: changing saved history asks the person and is refused when declined",
            historyDenied?.errorCode == "denied" && historyDenied?.errorReason == "needs_person"
                && store.config.historySave == true
        )
        recorded.answer = true
        let historyAllowed = pumpRequest(claude, 
            "config.set",
            .object(["key": .string("history.save"), "value": .bool(false)])
        )
        let historyApplied = pumpUntil(timeout: 5) { store.config.historySave == false }
        check(
            "consent: a person's Allow lets the needs-person call run",
            historyAllowed?.result?["applied"]?.boolValue == true && historyApplied
        )
        let undo = pumpRequest(claude, "config.undo")
        let undone = pumpUntil(timeout: 5) { store.config.historySave == true }
        check(
            "consent: the setting change keeps its previous value for undo",
            undo?.result?["key"]?.stringValue == "history.save" && undone
        )
        let promptsBeforeAllow = recorded.prompts.count
        recorded.answer = true
        let quitGate = runMainTask {
            await AgentConsentGate.shared.refusal(
                method: "actions.invoke",
                params: .object(["action": .string("quit")]),
                context: claudeContext
            )
        }
        if case .some(.none) = quitGate {
            check("consent: Allow lets a person-confirmed action pass the gate", recorded.prompts.count == promptsBeforeAllow + 1)
        } else {
            check("consent: Allow lets a person-confirmed action pass the gate", false)
        }

        // read of pane text or an image: one grant per pane per session.
        let contentPane = String(repeating: "b", count: 32)
        recorded.answer = false
        let readDenied = runMainTask {
            await AgentConsentGate.shared.refusal(
                method: "ui.find",
                params: .object(["pane": .string(contentPane)]),
                context: claudeContext
            )
        }
        let readDeniedOK: Bool
        if case .some(.some(let error)) = readDenied {
            readDeniedOK = error.code == "denied" && error.message == "needs_grant"
        } else {
            readDeniedOK = false
        }
        recorded.answer = true
        let readAllowed = runMainTask {
            await AgentConsentGate.shared.refusal(
                method: "ui.find",
                params: .object(["pane": .string(contentPane)]),
                context: claudeContext
            )
        }
        let allowedOK: Bool
        if case .some(.none) = readAllowed {
            allowedOK = true
        } else {
            allowedOK = false
        }
        let promptsAfterRead = recorded.prompts.count
        recorded.answer = false
        let readReused = runMainTask {
            await AgentConsentGate.shared.refusal(
                method: "pane.image",
                params: .object(["pane": .string(contentPane)]),
                context: claudeContext
            )
        }
        let reusedOK: Bool
        if case .some(.none) = readReused {
            reusedOK = true
        } else {
            reusedOK = false
        }
        check(
            "consent: reading pane text or an image asks once per pane per session",
            readDeniedOK && allowedOK && reusedOK && recorded.prompts.count == promptsAfterRead
        )

        // Stop cancels pending calls for an agent, and the activity shows it.
        guard let stopped = AgentTestClient(path: socket.path),
              stopped.handshake(clientKind: "mcp", agentName: "stop-agent") != nil
        else {
            check("consent: Stop cancels pending calls for that agent", false)
            return
        }
        defer { stopped.close() }
        let stopPane = String(repeating: "c", count: 32)
        AgentConsentGate.shared.answerPrompt = { _ in
            try? await Task.sleep(for: .seconds(30))
            return false
        }
        _ = stopped.sendRequest(
            id: 7,
            method: "consent.input",
            params: .object(["pane": .string(stopPane)])
        )
        let seen = pumpUntil(timeout: 3) {
            AgentActivityCenter.shared.activity(forPane: stopPane)?.agent == "stop-agent"
        }
        let activity = AgentActivityCenter.shared.activity(forPane: stopPane)
        check(
            "consent: while an agent acts the activity names it, its step and its target pane",
            seen && activity?.step == "consent.input" && activity?.pane == stopPane
        )
        AgentActivityCenter.shared.stop()
        let cancelled = pumpReadResponse(stopped)
        check(
            "consent: Stop cancels the pending call with cancelled and clears the activity",
            cancelled?.errorCode == "cancelled"
                && AgentActivityCenter.shared.activities.isEmpty
        )
    }

    // MARK: - The log

    private static func logChecks(_ check: (String, Bool) -> Void) {
        let log = AgentActivityLog.shared
        let entries = log.entries
        let hasState = entries.contains { $0.action == "app.state" && $0.result == "ok" }
        let hasSplit = entries.contains { $0.action == "actions.invoke:split-right" && $0.result == "ok" }
        let hasDenied = entries.contains {
            $0.action == "consent.input" && $0.result == "denied" && $0.agent == "claude"
        }
        let hasTime = entries.allSatisfy { $0.time.timeIntervalSinceNow < 60 }
        check(
            "consent: the log keeps the action, target IDs, result and time",
            hasState && hasSplit && hasDenied && hasTime
        )
        let leaked = entries.contains { entry in
            [entry.agent, entry.action, entry.pane ?? "", entry.result].contains {
                $0.contains("approve all") || $0.contains("secret")
            }
        }
        check("consent: the log never holds terminal or input text", !leaked)
        log.reset()
        for index in 0..<(log.limit + 100) {
            log.record(action: "test:\(index)", pane: nil, agent: "test", result: "ok")
        }
        check(
            "consent: the log is bounded",
            log.entries.count == log.limit && log.entries.first?.action == "test:100"
        )
        log.reset()
    }

    private static func restoreStateDir(_ previous: String?, stateDir: String) {
        if let previous {
            setenv("DAVINCI_STATE_DIR", previous, 1)
        } else {
            unsetenv("DAVINCI_STATE_DIR")
        }
        try? FileManager.default.removeItem(atPath: stateDir)
    }
}

@MainActor
private final class ConsentPromptRecorder {
    var prompts: [AgentConsentGate.Prompt] = []
    var answer = false

    var handler: @MainActor (AgentConsentGate.Prompt) async -> Bool {
        { [self] prompt in
            prompts.append(prompt)
            return answer
        }
    }
}
