import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum AgentExtrasChecks {
    static func run(_ check: (String, Bool) -> Void) {
        findChecks(check)
        imageRendererChecks(check)
        liveChecks(check)
        eventsChecks(check)
        filesChecks(check)
        AgentFocusEventBridge.shared.stop()
        AppEndpoint.stop()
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

    // MARK: - ui.find

    private static func findChecks(_ check: (String, Bool) -> Void) {
        let lines = [
            FindLine(id: LineID(1), text: "hello world"),
            FindLine(id: LineID(2), text: "say HELLO again"),
            FindLine(id: LineID(3), text: "nothing here"),
        ]
        let found = runMainTask {
            await AgentPaneFinder.find(lines: lines, version: 1, query: "hello")
        }
        check(
            "agent extras: ui.find finds every match and reports the first as current",
            found == AgentFindOutcome(matches: 2, current: 1)
        )
        let empty = runMainTask {
            await AgentPaneFinder.find(lines: lines, version: 1, query: "")
        }
        check("agent extras: ui.find with an empty query finds nothing", empty == AgentFindOutcome(matches: 0, current: nil))
        let missing = runMainTask {
            await AgentPaneFinder.find(lines: lines, version: 1, query: "absent")
        }
        check("agent extras: ui.find with no match reports zero", missing == AgentFindOutcome(matches: 0, current: nil))

        if case .failure(let error)? = handle(
            "ui.find",
            .object(["pane": .string(String(repeating: "0", count: 32)), "query": .string("x")])
        ) {
            check("agent extras: ui.find on an unknown pane answers not_found", error.code == "not_found")
        } else {
            check("agent extras: ui.find on an unknown pane answers not_found", false)
        }
        if case .failure(let error)? = handle(
            "ui.find",
            .object(["pane": .string("not-a-pane"), "query": .string("x")])
        ) {
            check("agent extras: ui.find rejects a bad pane id", error.code == "invalid_params")
        } else {
            check("agent extras: ui.find rejects a bad pane id", false)
        }
        if case .failure(let error)? = handle(
            "ui.find",
            .object(["pane": .string(String(repeating: "0", count: 32))])
        ) {
            check("agent extras: ui.find requires a query", error.code == "invalid_params")
        } else {
            check("agent extras: ui.find requires a query", false)
        }
    }

    // MARK: - pane.image

    private static func imageRendererChecks(_ check: (String, Bool) -> Void) {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let label = NSTextField(labelWithString: "daVinci pane image proof")
        label.frame = NSRect(x: 20, y: 120, width: 360, height: 40)
        container.addSubview(label)
        container.layoutSubtreeIfNeeded()

        let result = AgentPaneImageRenderer.render(view: container, maxEdge: 128)
        var png: Data?
        var dimensionsOK = false
        if let result,
           let base64 = result["png_base64"]?.stringValue,
           let data = Data(base64Encoded: base64),
           let rep = NSBitmapImageRep(data: data)
        {
            png = data
            dimensionsOK = rep.pixelsWide == Int(result["width"]?.numberValue ?? 0)
                && rep.pixelsHigh == Int(result["height"]?.numberValue ?? 0)
                && max(rep.pixelsWide, rep.pixelsHigh) <= 128
                && max(rep.pixelsWide, rep.pixelsHigh) > 0
        }
        check(
            "agent extras: pane.image renders a PNG capped at max_edge",
            png != nil && dimensionsOK && (png?.starts(with: [0x89, 0x50, 0x4E, 0x47]) ?? false)
        )
        let large = AgentPaneImageRenderer.render(view: container, maxEdge: 1024)
        let encoded = large.map { AgentJSON.encode($0).count } ?? Int.max
        check(
            "agent extras: pane.image stays under 2 MiB and the endpoint frame limit",
            large != nil
                && encoded <= AgentPaneImageLimits.maxResponseBytes
                && encoded <= AgentPaneImageLimits.maxPNGBytes
                && AgentPaneImageLimits.maxResponseBytes <= AgentPaneImageLimits.maxPNGBytes
        )

        if case .failure(let error)? = handle(
            "pane.image",
            .object(["pane": .string(String(repeating: "0", count: 32))])
        ) {
            check("agent extras: pane.image on an unknown pane answers not_found", error.code == "not_found")
        } else {
            check("agent extras: pane.image on an unknown pane answers not_found", false)
        }
        if case .failure(let error)? = handle(
            "pane.image",
            .object(["pane": .string(String(repeating: "0", count: 32)), "max_edge": .number(0)])
        ) {
            check("agent extras: pane.image rejects max_edge zero", error.code == "invalid_params")
        } else {
            check("agent extras: pane.image rejects max_edge zero", false)
        }
    }

    // MARK: - Live window

    private static func liveChecks(_ check: (String, Bool) -> Void) {
        guard let daemon = try? TemporaryDaemon(),
              let session = try? TerminalWindowSession(socketPath: daemon.path)
        else {
            check("agent extras: the test daemon and session start", false)
            return
        }
        defer { daemon.stop() }
        let window = AppWindow.make(version: "test")
        window.isReleasedWhenClosed = false
        session.attach(to: window)
        window.makeKeyAndOrderFront(nil)
        session.start()
        defer {
            window.orderOut(nil)
            session.onWindowEmpty = nil
        }
        let ready = pumpUntil(timeout: 8) {
            session.isReady && session.selectedPaneView != nil && session.selectedPaneID != nil
        }
        guard ready, let pane = session.selectedPaneID else {
            check("agent extras: a live pane is ready", false)
            return
        }

        if case .success(let value)? = handle(
            "ui.find",
            .object(["pane": .string(pane), "query": .string("anything")])
        ) {
            check(
                "agent extras: ui.find answers on a live pane",
                value["matches"]?.numberValue == 0 && value["current"] == nil
            )
        } else {
            check("agent extras: ui.find answers on a live pane", false)
        }

        let image = handle(
            "pane.image",
            .object(["pane": .string(pane), "max_edge": .number(64)])
        )
        var imageOK = false
        if case .success(let value)? = image,
           let base64 = value["png_base64"]?.stringValue,
           let data = Data(base64Encoded: base64),
           let rep = NSBitmapImageRep(data: data)
        {
            imageOK = max(rep.pixelsWide, rep.pixelsHigh) <= 64
                && Int(value["width"]?.numberValue ?? 0) == rep.pixelsWide
                && Int(value["height"]?.numberValue ?? 0) == rep.pixelsHigh
        }
        check("agent extras: pane.image renders a live pane to PNG", imageOK)
    }

    // MARK: - Events

    private static func eventsChecks(_ check: (String, Bool) -> Void) {
        let socket = AgentTestSocket.fresh("extras")
        guard AppEndpoint.start(socketPath: socket.path),
              let client = AgentTestClient(path: socket.path),
              client.handshake(clientKind: "test") != nil
        else {
            check("agent extras: the endpoint starts for events", false)
            AppEndpoint.stop()
            return
        }
        defer {
            client.close()
            AppEndpoint.stop()
            try? FileManager.default.removeItem(atPath: socket.directory)
        }

        let badEmpty = pumpRequest(client, "events.subscribe", .object(["kinds": .array([])]))
        check(
            "agent extras: events.subscribe rejects an empty kind list",
            badEmpty?.errorCode == "invalid_params"
        )
        let badMissing = pumpRequest(client, "events.subscribe", .object([:]))
        check(
            "agent extras: events.subscribe requires kinds",
            badMissing?.errorCode == "invalid_params"
        )
        if case .failure(let error)? = handle(
            "events.subscribe",
            .object(["kinds": .array([.string("focus")])])
        ) {
            check("agent extras: events.subscribe outside an endpoint connection fails cleanly", error.code == "internal")
        } else {
            check("agent extras: events.subscribe outside an endpoint connection fails cleanly", false)
        }

        let pane = String(repeating: "a", count: 32)
        guard let subscribed = pumpRequest(
            client,
            "events.subscribe",
            .object(["kinds": .array([.string("focus"), .string("action"), .string("config")])])
        ),
            let subscription = subscribed.result?["subscription"]?.numberValue,
            subscription >= 1
        else {
            check("agent extras: events.subscribe returns a subscription id", false)
            return
        }
        check("agent extras: events.subscribe returns a subscription id", true)

        AppEndpoint.publish(kind: "config", data: .object(["key": .string("pane.spacing")]))
        AppEndpoint.publish(kind: "action", data: .object(["action": .string("split-right"), "pane": .string(pane)]))
        AgentFocusEventBridge.shared.reset()
        AgentFocusEventBridge.shared.note(paneID: pane)

        var received: [(kind: String, data: JSONValue?)] = []
        let deadline = Date().addingTimeInterval(2)
        while received.count < 3, Date() < deadline, let frame = client.readFrame() {
            guard frame.type == 5,
                  let body = try? AgentJSON.parseObject(frame.payload),
                  let kind = body["kind"]?.stringValue
            else { continue }
            received.append((kind, body["data"]))
        }
        let kinds = received.map(\.kind)
        check(
            "agent extras: focus, action and config events reach a subscriber in order",
            kinds == ["config", "action", "focus"]
                && received.first?.data?["key"]?.stringValue == "pane.spacing"
                && received.dropFirst().first?.data?["action"]?.stringValue == "split-right"
                && received.last?.data?["pane"]?.stringValue == pane
        )
    }

    // MARK: - files.*

    private static func filesChecks(_ check: (String, Bool) -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-files-agent-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            AgentFilesTestHooks.openHandler = nil
            AgentFilesTestHooks.paneMachineResolver = nil
            AgentConsentGate.shared.answerPrompt = nil
            AgentConsentGate.shared.reset()
        }

        let helloURL = dir.appendingPathComponent("hello.txt")
        let hiddenURL = dir.appendingPathComponent(".secret")
        let binURL = dir.appendingPathComponent("data.bin")
        let subURL = dir.appendingPathComponent("sub", isDirectory: true)
        let linkURL = dir.appendingPathComponent("link")
        try? Data("hello world".utf8).write(to: helloURL)
        try? Data("hidden".utf8).write(to: hiddenURL)
        try? Data([0x00, 0x01, 0x02] as [UInt8]).write(to: binURL)
        try? FileManager.default.createDirectory(at: subURL, withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: subURL)

        if case .success(let listed)? = handle("files.list", .object(["path": .string(dir.path)])) {
            let entries = listed["entries"]?.arrayValue ?? []
            let names = entries.compactMap { $0["name"]?.stringValue }
            let kindsByName: [String: String] = Dictionary(
                uniqueKeysWithValues: entries.compactMap { entry in
                    guard let name = entry["name"]?.stringValue, let kind = entry["kind"]?.stringValue else { return nil }
                    return (name, kind)
                }
            )
            check(
                "agent files: files.list hides dotfiles by default and does not follow symlinks",
                names.contains("hello.txt") && names.contains("sub") && !names.contains(".secret")
                    && kindsByName["link"] == "symlink" && kindsByName["sub"] == "directory"
            )
        } else {
            check("agent files: files.list hides dotfiles by default and does not follow symlinks", false)
        }

        if case .success(let listedHidden)? = handle(
            "files.list",
            .object(["path": .string(dir.path), "show_hidden": .bool(true), "filter": .string("sec")])
        ) {
            let hiddenNames = listedHidden["entries"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
            check("agent files: files.list show_hidden and filter work", hiddenNames == [".secret"])
        } else {
            check("agent files: files.list show_hidden and filter work", false)
        }

        var openedPath: String?
        AgentFilesTestHooks.openHandler = { url, _ in
            openedPath = url.path
            return true
        }
        if case .success(let opened)? = handle("files.open", .object(["path": .string(helloURL.path), "reveal": .bool(true)])) {
            check(
                "agent files: files.open opens existing path",
                opened["opened"]?.boolValue == true && openedPath == helloURL.standardizedFileURL.path
            )
        } else {
            check("agent files: files.open opens existing path", false)
        }
        if case .failure(let missingError)? = handle(
            "files.open",
            .object(["path": .string(dir.appendingPathComponent("nope").path)])
        ) {
            check("agent files: files.open missing path returns not_found", missingError.code == "not_found")
        } else {
            check("agent files: files.open missing path returns not_found", false)
        }

        if case .success(let previewText)? = handle(
            "files.preview",
            .object(["path": .string(helloURL.path), "max_bytes": .number(5)])
        ) {
            check(
                "agent files: files.preview returns bounded UTF-8 text",
                previewText["preview"]?.stringValue == "hello"
                    && previewText["encoding"]?.stringValue == "utf-8"
                    && previewText["truncated"]?.boolValue == true
            )
        } else {
            check("agent files: files.preview returns bounded UTF-8 text", false)
        }
        if case .success(let previewBin)? = handle("files.preview", .object(["path": .string(binURL.path)])) {
            check(
                "agent files: files.preview marks binary files without decoding",
                previewBin["encoding"]?.stringValue == "binary"
                    && previewBin["preview"] == JSONValue.null
            )
        } else {
            check("agent files: files.preview marks binary files without decoding", false)
        }

        let copyDest = dir.appendingPathComponent("copy.txt")
        if case .success(let copied)? = handle(
            "files.copy",
            .object(["source": .string(helloURL.path), "destination": .string(copyDest.path)])
        ) {
            check(
                "agent files: files.copy copies locally within the pane machine",
                copied["copied"]?.boolValue == true
                    && (try? String(contentsOf: copyDest, encoding: .utf8)) == "hello world"
            )
        } else {
            check("agent files: files.copy copies locally within the pane machine", false)
        }

        let remotePane = String(repeating: "b", count: 32)
        AgentFilesTestHooks.paneMachineResolver = { pane in
            pane == remotePane ? "remote-1" : "local"
        }
        AgentConsentGate.shared.answerPrompt = { _ in false }
        if case .failure(let deniedError)? = handle(
            "files.copy",
            .object([
                "pane": .string(remotePane),
                "source": .string(helloURL.path),
                "destination": .string(dir.appendingPathComponent("denied.txt").path),
                "source_machine": .string("local"),
                "destination_machine": .string("local"),
            ])
        ) {
            check(
                "agent files: files.copy outside pane machine is refused when denied",
                deniedError.code == "denied" && deniedError.message == "needs_person"
            )
        } else {
            check("agent files: files.copy outside pane machine is refused when denied", false)
        }

        AgentConsentGate.shared.answerPrompt = { _ in true }
        let grantedDest = dir.appendingPathComponent("granted.txt")
        if case .success(let grantedCopy)? = handle(
            "files.copy",
            .object([
                "pane": .string(remotePane),
                "source": .string(helloURL.path),
                "destination": .string(grantedDest.path),
                "source_machine": .string("local"),
                "destination_machine": .string("local"),
            ])
        ) {
            check(
                "agent files: files.copy outside pane machine succeeds when granted",
                grantedCopy["copied"]?.boolValue == true
                    && grantedCopy["granted"]?.boolValue == true
                    && FileManager.default.fileExists(atPath: grantedDest.path)
            )
        } else {
            check("agent files: files.copy outside pane machine succeeds when granted", false)
        }
    }
}
