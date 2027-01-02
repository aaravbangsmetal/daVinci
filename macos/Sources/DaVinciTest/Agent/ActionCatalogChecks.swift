import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum ActionCatalogChecks {
    static func run(_ check: (String, Bool) -> Void) {
        catalogShapeChecks(check)
        liveChecks(check)
    }

    private static func handle(
        _ method: String,
        _ params: JSONValue,
        _ context: AgentCallContext = AgentCallContext(clientKind: "test")
    ) -> Result<JSONValue, AgentError>? {
        runMainTask {
            await AgentRouter.shared.handle(method: method, params: params, context: context)
        }
    }

    // MARK: - Shape

    private static func catalogShapeChecks(_ check: (String, Bool) -> Void) {
        guard let result = handle("actions.list", .object([:])),
              case .success(let value) = result,
              let actions = value["actions"]?.arrayValue
        else {
            check("catalog: actions.list answers the registry", false)
            return
        }
        let ids = actions.compactMap { $0["id"]?.stringValue }
        check(
            "catalog: actions.list lists every ShortcutAction exactly once",
            ids.count == ShortcutAction.allCases.count
                && Set(ids) == Set(ShortcutAction.allCases.map(\.rawValue))
        )
        let complete = actions.allSatisfy { entry in
            guard let id = entry["id"]?.stringValue,
                  let action = ShortcutAction(rawValue: id)
            else { return false }
            return entry["title"]?.stringValue == action.title
                && entry["group"]?.stringValue == action.group.rawValue
                && entry["effect"]?.stringValue == action.effect.rawValue
                && entry["available"]?.boolValue != nil
                && entry["params"]?.arrayValue != nil
                && (entry["undo"]?.stringValue == action.undo)
        }
        check("catalog: every entry carries title, group, effect, params, available and undo", complete)
        check(
            "catalog: the effect classes cover read, view, change, input, destructive and needsPerson",
            Set(actions.compactMap { $0["effect"]?.stringValue })
                == Set(["read", "view", "change", "input", "destructive", "needsPerson"])
        )

        if let filtered = handle(
            "actions.list",
            .object(["group": .string("Panes")])
        ), case .success(let value) = filtered,
            let panes = value["actions"]?.arrayValue
        {
            check(
                "catalog: group filters the list",
                Set(panes.compactMap { $0["id"]?.stringValue })
                    == Set(ShortcutAction.Group.pane.actions.map(\.rawValue))
            )
        } else {
            check("catalog: group filters the list", false)
        }

        if let queried = handle(
            "actions.list",
            .object(["query": .string("split")])
        ), case .success(let value) = queried,
            let found = value["actions"]?.arrayValue
        {
            let queryIDs = Set(found.compactMap { $0["id"]?.stringValue })
            check(
                "catalog: query searches ids and titles",
                queryIDs.contains("split-right") && queryIDs.contains("split-down")
                    && !queryIDs.contains("quit")
            )
        } else {
            check("catalog: query searches ids and titles", false)
        }

        if case .failure(let error)? = handle(
            "actions.list",
            .object(["pane": .string(String(repeating: "0", count: 32))])
        ) {
            check("catalog: an unknown target pane answers not_found", error.code == "not_found")
        } else {
            check("catalog: an unknown target pane answers not_found", false)
        }
    }

    // MARK: - Live window

    private static func liveChecks(_ check: (String, Bool) -> Void) {
        guard let daemon = try? TemporaryDaemon() else {
            check("catalog: the test daemon starts", false)
            return
        }
        defer { daemon.stop() }
        guard let session = try? TerminalWindowSession(socketPath: daemon.path) else {
            check("catalog: the test session allocates", false)
            return
        }

        let previousStateDir = getenv("DAVINCI_STATE_DIR").map { String(cString: $0) }
        let stateDir = NSTemporaryDirectory() + "davinci-agent-actions-\(getpid())"
        try? FileManager.default.removeItem(atPath: stateDir)
        try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        setenv("DAVINCI_STATE_DIR", stateDir, 1)

        let window = AppWindow.make(version: "test")
        window.isReleasedWhenClosed = false
        session.attach(to: window)
        let delegate = AppDelegate(window: window, terminalSession: session)
        let store = ConfigStore(url: ConfigFile.defaultURL())
        delegate.configStore = store
        let previousKey = NSApp.keyWindow
        let previousConfiguration = AgentWindowRegistry.shared.configuration

        MainMenuBuilder.install(into: NSApp, delegate: delegate, appName: "daVinci")
        NSApp.setActivationPolicy(.regular)
        AgentWindowRegistry.shared.configuration = { store.config }
        store.start()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        session.start()

        defer {
            window.orderOut(nil)
            session.onWindowEmpty = nil
            previousKey?.makeKeyAndOrderFront(nil)
            AgentWindowRegistry.shared.configuration = previousConfiguration
            if let previousStateDir {
                setenv("DAVINCI_STATE_DIR", previousStateDir, 1)
            } else {
                unsetenv("DAVINCI_STATE_DIR")
            }
            try? FileManager.default.removeItem(atPath: stateDir)
        }

        let ready = pumpUntil(timeout: 8) {
            session.isReady && session.tabCount == 1 && session.selectedPaneView != nil
                && daemon.windowCount >= 1
        }
        check("catalog: a live terminal window is ready for actions", ready)
        guard ready else { return }

        // app.state matches the daemon's window.list IDs.
        guard let stateResult = handle("app.state", .object([:])),
              case .success(let state) = stateResult,
              let windows = state["windows"]?.arrayValue,
              let firstWindow = windows.first,
              let windowID = firstWindow["window_id"]?.stringValue,
              let tabs = firstWindow["tabs"]?.arrayValue,
              let firstTab = tabs.first
        else {
            check("catalog: app.state answers the window tree", false)
            return
        }
        var daemonIDsMatch = false
        if let list = try? session.client.request(method: "window.list", params: [:], timeout: 2),
           let daemonWindows = list["windows"] as? [[String: Any]],
           let daemonWindow = daemonWindows.first,
           let daemonWindowID = daemonWindow["window_id"] as? String,
           let daemonTabs = daemonWindow["tabs"] as? [[String: Any]],
           let daemonTab = daemonTabs.first,
           let daemonTabID = daemonTab["tab_id"] as? String,
           let daemonPanes = daemonTab["panes"] as? [[String: Any]]
        {
            let appTabID = firstTab["tab_id"]?.stringValue
            let appPaneIDs = (firstTab["panes"]?.arrayValue ?? []).compactMap {
                $0["pane_id"]?.stringValue
            }
            let daemonPaneIDs = daemonPanes.compactMap { $0["pane_id"] as? String }
            daemonIDsMatch =
                windowID == daemonWindowID && appTabID == daemonTabID
                && appPaneIDs == daemonPaneIDs
                && state["focused_pane"]?.stringValue == session.selectedPaneID
        }
        check("catalog: app.state IDs match the daemon's window.list", daemonIDsMatch)
        check(
            "catalog: app.state reports appearance, font size, pane material and pane facts",
            ["light", "dark"].contains(state["appearance"]?.stringValue ?? "")
                && state["font_size"]?.numberValue == store.config.terminalFontSize
                && state["pane_material"]?.stringValue == store.config.paneMaterial.rawValue
                && (firstTab["panes"]?.arrayValue?.first?["kind"]?.stringValue == "terminal")
                && (firstTab["panes"]?.arrayValue?.first?["title"]?.stringValue != nil)
        )

        // A pane-targeted list sees the pane.
        if let listed = handle(
            "actions.list",
            .object(["pane": .string(session.selectedPaneID ?? "")])
        ), case .success(let value) = listed, let actions = value["actions"]?.arrayValue {
            let splitRight = actions.first { $0["id"]?.stringValue == "split-right" }
            check(
                "catalog: actions.list accepts a target pane and enables pane actions",
                splitRight?["available"]?.boolValue == true
            )
        } else {
            check("catalog: actions.list accepts a target pane and enables pane actions", false)
        }

        // Invoke split-right.
        let paneCountBefore = session.selectedTabPaneIDs.count
        let split = handle(
            "actions.invoke",
            .object(["action": .string("split-right")])
        )
        var splitRan = false
        if case .success(let value)? = split {
            splitRan = value["ran"]?.boolValue == true
        }
        let splitObserved = pumpUntil(timeout: 8) {
            session.selectedTabPaneIDs.count > paneCountBefore && daemon.panes.count > 1
        }
        check("catalog: actions.invoke split-right runs the menu action and splits", splitRan && splitObserved)

        // Invoke increase-font-size.
        let fontBefore = store.config.terminalFontSize
        let bigger = handle(
            "actions.invoke",
            .object(["action": .string("increase-font-size")])
        )
        var biggerRan = false
        if case .success(let value)? = bigger {
            biggerRan = value["ran"]?.boolValue == true
        }
        let fontChanged = pumpUntil(timeout: 5) { store.config.terminalFontSize > fontBefore }
        check(
            "catalog: actions.invoke increase-font-size raises the configured size",
            biggerRan && fontChanged
        )

        // Invoke toggle-glass-panes.
        let materialBefore = store.config.paneMaterial
        let toggled = handle(
            "actions.invoke",
            .object(["action": .string("toggle-glass-panes")])
        )
        var toggledRan = false
        if case .success(let value)? = toggled {
            toggledRan = value["ran"]?.boolValue == true
        }
        let materialChanged = pumpUntil(timeout: 5) {
            store.config.paneMaterial != materialBefore
                && store.config.paneMaterial == .paper
        }
        check(
            "catalog: actions.invoke toggle-glass-panes flips pane.material",
            toggledRan && materialChanged
        )

        // Bad invocations.
        if case .failure(let error)? = handle(
            "actions.invoke",
            .object(["action": .string("no-such-action")])
        ) {
            check("catalog: an unknown action id answers invalid_params", error.code == "invalid_params")
        } else {
            check("catalog: an unknown action id answers invalid_params", false)
        }
        if case .failure(let error)? = handle(
            "actions.invoke",
            .object([
                "action": .string("split-right"),
                "pane": .string(String(repeating: "0", count: 32)),
            ])
        ) {
            check("catalog: invoking on an unknown pane answers not_found", error.code == "not_found")
        } else {
            check("catalog: invoking on an unknown pane answers not_found", false)
        }
    }
}
