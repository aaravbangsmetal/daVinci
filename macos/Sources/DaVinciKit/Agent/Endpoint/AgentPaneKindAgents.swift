import Foundation

// MARK: - Terminal

@MainActor
struct TerminalPaneKindAgent: AgentPaneKindAgent {
    func read(
        _ pane: AgentResolvedPane,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue {
        let source: String
        if let raw = params["source"] {
            guard let value = raw.stringValue, value == "screen" || value == "history" else {
                throw AgentError(code: "invalid_params", message: "source must be screen or history")
            }
            source = value
        } else {
            source = "screen"
        }
        let limit = try AgentPaneActValidation.optionalLimit(params)
            ?? AgentPaneActValidation.optionalLimit(params, name: "limit_bytes")

        var request: [String: Any] = ["pane_id": pane.paneID, "source": source]
        if let limit { request["limit_bytes"] = limit }
        let result = try await AgentDaemonRequest.call(
            pane.daemonSession,
            method: "pane.read",
            params: request
        )
        guard let text = result["text"] as? String,
              let truncated = result["truncated"] as? Bool
        else {
            throw AgentError(code: "internal", message: "the daemon returned an incomplete read result")
        }

        var snapshot: [String: JSONValue] = [
            "pane_id": .string(pane.paneID),
            "kind": .string(AgentPaneKind.terminal.rawValue),
            "source": .string(source),
            "text": .string(text),
            "truncated": .bool(truncated),
            "actions": .array([.string("send"), .string("key")]),
        ]
        let details = await terminalDetails(pane)
        for (key, value) in details { snapshot[key] = value }
        return .object(snapshot)
    }

    func act(
        _ pane: AgentResolvedPane,
        action: String,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue {
        let text = try AgentPaneActValidation.optionalString(params, "text")
        let keySpec = try AgentPaneActValidation.optionalString(params, "key")
        let submit = try AgentPaneActValidation.optionalBool(params, "submit") ?? false

        switch action {
        case "send":
            guard text != nil || keySpec != nil else {
                throw AgentError(code: "invalid_params", message: "send needs text or key")
            }
            guard text == nil || keySpec == nil else {
                throw AgentError(code: "invalid_params", message: "send takes text or key, not both")
            }
            if let text {
                guard !text.isEmpty else {
                    throw AgentError(code: "invalid_params", message: "text must not be empty")
                }
                _ = try await AgentDaemonRequest.call(
                    pane.daemonSession,
                    method: "pane.send",
                    params: ["pane_id": pane.paneID, "text": text]
                )
            }
            if let keySpec {
                try await sendKey(keySpec, to: pane)
            }
            if submit {
                try await sendKey("Enter", to: pane)
            }
        case "key":
            guard let keySpec, text == nil else {
                throw AgentError(code: "invalid_params", message: "key needs a key and no text")
            }
            try await sendKey(keySpec, to: pane)
        default:
            throw AgentError(code: "invalid_params", message: "terminal pane action must be send or key")
        }

        var result: [String: JSONValue] = [
            "pane_id": .string(pane.paneID),
            "kind": .string(AgentPaneKind.terminal.rawValue),
            "action": .string(action),
            "sent": .bool(true),
        ]
        if submit { result["submitted"] = .bool(true) }
        return .object(result)
    }

    private func sendKey(_ spec: String, to pane: AgentResolvedPane) async throws {
        let event: AgentKeyEvent
        do {
            event = try AgentKeyEvent.parse(spec)
        } catch {
            throw AgentError(code: "invalid_params", message: "invalid key spelling")
        }
        _ = try await AgentDaemonRequest.call(
            pane.daemonSession,
            method: "pane.send",
            params: ["pane_id": pane.paneID, "key": event.json]
        )
    }

    private func terminalDetails(_ pane: AgentResolvedPane) async -> [String: JSONValue] {
        var details: [String: JSONValue] = [:]
        if let host = pane.host,
           let live = host.session.agentPaneDetails(paneID: pane.paneID)
        {
            if !live.title.isEmpty { details["title"] = .string(live.title) }
            if let cwd = live.cwd, !cwd.isEmpty { details["cwd"] = .string(cwd) }
            if let program = live.program, !program.isEmpty { details["program"] = .string(program) }
            return details
        }
        if let info = try? await AgentDaemonRequest.call(
            pane.daemonSession,
            method: "pane.info",
            params: ["pane_id": pane.paneID]
        ) {
            if let title = info["title"] as? String, !title.isEmpty {
                details["title"] = .string(title)
            }
            if let cwd = info["cwd"] as? String, !cwd.isEmpty {
                details["cwd"] = .string(cwd)
            }
            if let name = info["name"] as? String, !name.isEmpty {
                details["program"] = .string(name)
            } else if let executable = info["executable"] as? String, !executable.isEmpty {
                details["program"] = .string(executable)
            }
        }
        if details["title"] == nil,
           let title = pane.daemonTitle,
           !title.isEmpty
        {
            details["title"] = .string(title)
        }
        return details
    }
}

/// Port of the CLI's key spelling parser for `pane.act`. It only constructs the
/// wire key object; the daemon still owns key encoding.
private struct AgentKeyEvent {
    let key: UInt32
    let unshifted: UInt32
    let mods: UInt16
    let text: String?

    var json: [String: Any] {
        var value: [String: Any] = [
            "action": 1,
            "flags": 0,
            "mods": Int(mods),
            "consumed_mods": Int(mods),
            "key": Int(key),
            "unshifted": Int(unshifted),
        ]
        if let text { value["text"] = text }
        return value
    }

    private static let modShift: UInt16 = 1 << 0
    private static let modCtrl: UInt16 = 1 << 1
    private static let modAlt: UInt16 = 1 << 2
    private static let modSuper: UInt16 = 1 << 3

    static func parse(_ spec: String) throws -> AgentKeyEvent {
        guard !spec.isEmpty, spec.utf8.count <= 64 else { throw AgentKeyError.invalid }
        var mods: UInt16 = 0
        var rest = spec
        while rest.count > 1 {
            guard let dash = rest.firstIndex(of: "-"), dash != rest.startIndex else { break }
            let next = rest.index(after: dash)
            guard next != rest.endIndex else { break }
            let prefix = String(rest[rest.startIndex..<dash])
            guard let bit = modifier(prefix) else { break }
            mods |= bit
            rest = String(rest[next...])
        }
        guard !rest.isEmpty else { throw AgentKeyError.invalid }

        if let named = named(rest) {
            return AgentKeyEvent(key: named.code, unshifted: named.unshifted, mods: mods, text: named.text)
        }
        let scalars = rest.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { throw AgentKeyError.invalid }
        let value = scalar.value
        guard value >= 0x20, value != 0x7f else { throw AgentKeyError.invalid }
        if let shifted = shiftedSymbol(value) {
            return AgentKeyEvent(
                key: shifted.code,
                unshifted: shifted.unshifted,
                mods: mods | modShift,
                text: rest
            )
        }
        guard let character = character(value) else { throw AgentKeyError.invalid }
        return AgentKeyEvent(key: character.code, unshifted: character.unshifted, mods: mods, text: rest)
    }

    private enum AgentKeyError: Error { case invalid }

    private struct KeyValue {
        let code: UInt32
        let unshifted: UInt32
        let text: String?

        init(_ code: UInt32, _ unshifted: UInt32 = 0, _ text: String? = nil) {
            self.code = code
            self.unshifted = unshifted
            self.text = text
        }
    }

    private static func modifier(_ text: String) -> UInt16? {
        switch text.lowercased() {
        case "c", "ctrl", "control": modCtrl
        case "m", "alt", "opt", "option": modAlt
        case "s", "shift": modShift
        case "cmd", "command", "super", "meta": modSuper
        default: nil
        }
    }

    private static func normalize(_ text: String) -> String? {
        var out = ""
        for character in text {
            switch character {
            case "-", "_", " ": continue
            default: out.append(Character(character.lowercased()))
            }
        }
        return out.isEmpty ? nil : out
    }

    private static func named(_ text: String) -> KeyValue? {
        guard let name = normalize(text) else { return nil }
        let fixed: [String: UInt32] = [
            "enter": 58, "return": 58, "tab": 64, "escape": 120, "esc": 120,
            "backspace": 53, "bksp": 53, "delete": 68, "del": 68,
            "insert": 72, "ins": 72, "home": 71, "end": 69,
            "pageup": 74, "pgup": 74, "pagedown": 73, "pgdn": 73,
            "up": 78, "arrowup": 78, "down": 75, "arrowdown": 75,
            "left": 76, "arrowleft": 76, "right": 77, "arrowright": 77,
        ]
        if let code = fixed[name] { return KeyValue(code) }
        if name == "space" || name == "spacebar" {
            return KeyValue(63, 32, " ")
        }
        if name.first == "f", let number = Int(name.dropFirst()), (1...24).contains(number) {
            return KeyValue(UInt32(121 + number - 1))
        }
        let symbols: [String: KeyValue] = [
            "backquote": KeyValue(1, 96, "`"), "grave": KeyValue(1, 96, "`"),
            "backslash": KeyValue(2, 92, "\\"),
            "bracketleft": KeyValue(3, 91, "["), "bracketright": KeyValue(4, 93, "]"),
            "comma": KeyValue(5, 44, ","),
            "equal": KeyValue(16, 61, "="),
            "minus": KeyValue(46, 45, "-"),
            "period": KeyValue(47, 46, "."), "dot": KeyValue(47, 46, "."),
            "quote": KeyValue(48, 39, "'"), "apostrophe": KeyValue(48, 39, "'"),
            "semicolon": KeyValue(49, 59, ";"),
            "slash": KeyValue(50, 47, "/"),
        ]
        return symbols[name]
    }

    private static func character(_ value: UInt32) -> KeyValue? {
        switch value {
        case 97...122: return KeyValue(20 + (value - 97), value)
        case 65...90: return KeyValue(20 + (value - 65), value + 32)
        case 48...57: return KeyValue(6 + (value - 48), value)
        default: break
        }
        let plain: [UInt32: UInt32] = [
            96: 1, 92: 2, 91: 3, 93: 4, 44: 5, 61: 16, 45: 46,
            46: 47, 39: 48, 59: 49, 47: 50, 32: 63,
        ]
        guard let code = plain[value] else { return nil }
        return KeyValue(code, value)
    }

    private static func shiftedSymbol(_ value: UInt32) -> KeyValue? {
        let pairs: [(UInt32, UInt32, UInt32)] = [
            (33, 49, 7), (64, 50, 8), (35, 51, 9), (36, 52, 10), (37, 53, 11),
            (94, 54, 12), (38, 55, 13), (42, 56, 14), (40, 57, 15), (41, 48, 6),
            (95, 45, 46), (43, 61, 16), (123, 91, 3), (125, 93, 4), (124, 92, 2),
            (58, 59, 49), (34, 39, 48), (60, 44, 5), (62, 46, 47), (63, 47, 50),
            (126, 96, 1),
        ]
        for (shifted, base, code) in pairs where shifted == value {
            return KeyValue(code, base, String(UnicodeScalar(value)!))
        }
        return nil
    }
}

// MARK: - Screen

@MainActor
struct ScreenPaneKindAgent: AgentPaneKindAgent {
    func read(
        _ pane: AgentResolvedPane,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue {
        guard let host = AgentWindowRegistry.shared.host(ofPane: pane.paneID),
              let view = host.session.paneView(forPaneID: pane.paneID)
        else {
            throw AgentError(code: "unsupported", message: "this screen pane has no live app frame")
        }
        var maxEdge = AgentPaneImageLimits.defaultMaxEdge
        if let raw = params["max_edge"] {
            guard let number = raw.numberValue, number.isFinite,
                  number == number.rounded(), number >= 1, number <= 32_768
            else {
                throw AgentError(code: "invalid_params", message: "max_edge must be a positive whole number")
            }
            maxEdge = Int(number)
        }
        guard let frame = AgentPaneImageRenderer.render(view: view, maxEdge: maxEdge) else {
            throw AgentError(code: "internal", message: "the screen frame could not be captured")
        }
        var snapshot: [String: JSONValue] = [
            "pane_id": .string(pane.paneID),
            "kind": .string(AgentPaneKind.screen.rawValue),
            "frame": frame,
            "actions": .array([.string("capture"), .string("pointer"), .string("key"), .string("stop")]),
        ]
        if let title = pane.daemonTitle, !title.isEmpty { snapshot["title"] = .string(title) }
        return .object(snapshot)
    }

    func act(
        _ pane: AgentResolvedPane,
        action: String,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue {
        switch action {
        case "capture":
            return try await read(pane, params: params, context: context)
        case "pointer":
            guard let x = params["x"]?.numberValue,
                  let y = params["y"]?.numberValue,
                  x.isFinite, y.isFinite
            else {
                throw AgentError(code: "invalid_params", message: "pointer needs numeric x and y")
            }
            guard let host = AgentWindowRegistry.shared.host(ofPane: pane.paneID),
                  let view = host.session.paneView(forPaneID: pane.paneID)
            else {
                throw AgentError(code: "unsupported", message: "this screen pane has no live app input")
            }
            let event = params["event"]?.stringValue ?? "move"
            guard ["move", "down", "up", "scroll"].contains(event) else {
                throw AgentError(code: "invalid_params", message: "pointer event must be move, down, up or scroll")
            }
            ScreenInput.sendPointer(event: event, x: x, y: y, in: view)
        case "key":
            guard let keySpec = params["key"]?.stringValue else {
                throw AgentError(code: "invalid_params", message: "key needs a key")
            }
            guard let host = AgentWindowRegistry.shared.host(ofPane: pane.paneID),
                  let view = host.session.paneView(forPaneID: pane.paneID)
            else {
                throw AgentError(code: "unsupported", message: "this screen pane has no live app input")
            }
            let event = try AgentKeyEvent.parse(keySpec)
            ScreenInput.sendKey(event, to: view)
        case "stop":
            AgentConsentGate.shared.stop(agent: context)
            return .object([
                "pane_id": .string(pane.paneID),
                "kind": .string(AgentPaneKind.screen.rawValue),
                "action": .string("stop"),
                "stopped": .bool(true),
            ])
        default:
            throw AgentError(code: "invalid_params", message: "screen pane action must be capture, pointer, key or stop")
        }
        return .object([
            "pane_id": .string(pane.paneID),
            "kind": .string(AgentPaneKind.screen.rawValue),
            "action": .string(action),
            "sent": .bool(true),
        ])
    }
}

@MainActor
private enum ScreenInput {
    static func sendPointer(event: String, x: Double, y: Double, in view: NSView) {
        guard let window = view.window else { return }
        let windowPoint = view.convert(NSPoint(x: x, y: view.bounds.height - y), to: nil)
        let location = window.convertPoint(toScreen: windowPoint)
        let type: NSEvent.EventType
        switch event {
        case "down": type = .leftMouseDown
        case "up": type = .leftMouseUp
        case "scroll": type = .scrollWheel
        default: type = .mouseMoved
        }
        guard let mouse = NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: event == "down" ? 1 : 0,
            pressure: 0
        ) else { return }
        window.sendEvent(mouse)
    }

    static func sendKey(_ key: AgentKeyEvent, to view: NSView) {
        guard let window = view.window else { return }
        var flags: NSEvent.ModifierFlags = []
        if key.mods & 1 != 0 { flags.insert(.shift) }
        if key.mods & 2 != 0 { flags.insert(.control) }
        if key.mods & 4 != 0 { flags.insert(.option) }
        if key.mods & 8 != 0 { flags.insert(.command) }
        let text = key.text ?? ""
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: window.mouseLocationOutsideOfEventStream,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: text,
            charactersIgnoringModifiers: text,
            isARepeat: false,
            keyCode: UInt16(key.key & 0xffff)
        ) else { return }
        window.sendEvent(event)
    }
}

// MARK: - Browser

@MainActor
private enum AgentBrowserPaneURLs {
    /// The daemon model has no read for a browser pane's URL yet, so remember
    /// URLs the agent navigated to and fall back to a URL the model reports in
    /// `window.list` when a future daemon includes it.
    static var byPane: [String: String] = [:]
}

@MainActor
struct BrowserPaneKindAgent: AgentPaneKindAgent {
    func read(
        _ pane: AgentResolvedPane,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue {
        let url = AgentBrowserPaneURLs.byPane[pane.paneID] ?? pane.daemonURL
        var snapshot: [String: JSONValue] = [
            "pane_id": .string(pane.paneID),
            "kind": .string(AgentPaneKind.browser.rawValue),
            "url": url.map { .string($0) } ?? .null,
            "actions": .array([.string("navigate"), .string("follow")]),
        ]
        if let title = pane.daemonTitle, !title.isEmpty {
            snapshot["title"] = .string(title)
        }
        return .object(snapshot)
    }

    func act(
        _ pane: AgentResolvedPane,
        action: String,
        params: [String: JSONValue],
        context: AgentCallContext
    ) async throws -> JSONValue {
        switch action {
        case "navigate", "follow":
            guard let url = params["url"]?.stringValue ?? params["href"]?.stringValue,
                  !url.isEmpty
            else {
                throw AgentError(code: "invalid_params", message: "\(action) needs a url")
            }
            guard url.utf8.count <= 8 * 1024 else {
                throw AgentError(code: "invalid_params", message: "url is too long")
            }
            let result = try await AgentDaemonRequest.call(
                pane.daemonSession,
                method: "browser.navigate",
                params: ["pane_id": pane.paneID, "url": url]
            )
            AgentBrowserPaneURLs.byPane[pane.paneID] = url
            var response: [String: JSONValue] = [
                "pane_id": .string(pane.paneID),
                "kind": .string(AgentPaneKind.browser.rawValue),
                "action": .string(action),
                "url": .string(url),
                "navigated": .bool(true),
            ]
            if let revision = result["revision"] as? NSNumber {
                response["revision"] = .number(revision.doubleValue)
            }
            return .object(response)
        case "back", "forward", "reload", "find", "click", "type", "capture":
            throw AgentError(
                code: "unsupported",
                message: "browser page control is not available until browser panes are attached to the app"
            )
        default:
            throw AgentError(
                code: "invalid_params",
                message: "browser pane action must be navigate or follow"
            )
        }
    }
}
