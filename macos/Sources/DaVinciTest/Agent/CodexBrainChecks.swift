@testable import DaVinciKit
import Foundation

@MainActor
enum CodexBrainChecks {
    static func run(_ check: (String, Bool) -> Void) {
        handshakeAndStreamChecks(check)
        toolCallChecks(check)
        refusalChecks(check)
        crashAndStopChecks(check)
        permissionChecks(check)
        if ProcessInfo.processInfo.environment["DAVINCI_CODEX_LIVE"] == "1" {
            liveCodexCheck(check)
        }
    }

    // MARK: Harness

    private final class ResultBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T?

        func set(_ newValue: T) {
            lock.lock()
            value = newValue
            lock.unlock()
        }

        func get() -> T? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private static func awaitResult<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) -> Result<T, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<Result<T, Error>>()
        Task.detached {
            do {
                box.set(.success(try await work()))
            } catch {
                box.set(.failure(error))
            }
            semaphore.signal()
        }
        semaphore.wait()
        guard let value = box.get() else { fatalError("test work did not finish") }
        return value
    }

    nonisolated private static func cliPath() -> String? {
        let cwd = FileManager.default.currentDirectoryPath
        let candidates = [
            cwd + "/zig-out/bin/davinci",
            cwd + "/../zig-out/bin/davinci",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated private static let fakeCodexScript = #"""
    #!/usr/bin/python3
    import json, os, sys, time

    if len(sys.argv) > 1 and sys.argv[1] == 'features':
        disabled = set()
        for i, arg in enumerate(sys.argv):
            if arg == '--disable' and i + 1 < len(sys.argv):
                disabled.add(sys.argv[i + 1])
        known = ['shell_tool', 'apps', 'plugins', 'browser_use', 'computer_use',
                 'web_search_cached', 'multi_agent', 'memories', 'hooks', 'in_app_browser']
        for name in known:
            print(name, 'stable', 'false' if name in disabled else 'true')
        sys.exit(0)

    base = os.path.dirname(os.path.realpath(__file__))
    mode = open(os.path.join(base, 'mode')).read().strip()
    log = open(os.path.join(base, 'log.jsonl'), 'a', buffering=1)
    responses = open(os.path.join(base, 'responses.jsonl'), 'a', buffering=1)

    def emit(obj):
        sys.stdout.write(json.dumps(obj, separators=(',', ':')) + '\n')
        sys.stdout.flush()

    thread_count = 0
    turn_count = 0
    pending_tool = 0

    def handle_response(msg):
        global pending_tool
        rid = msg.get('id')
        if rid in (9001, 9002):
            responses.write(json.dumps(msg, separators=(',', ':')) + '\n')
            pending_tool -= 1
            if pending_tool == 0 and mode in ('tool', 'duplicate'):
                emit({'method': 'turn/completed', 'params': {'threadId': 'thread-1', 'turn': {'id': 'turn-1', 'status': 'completed'}}})

    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        try:
            msg = json.loads(raw)
        except Exception:
            continue
        if 'method' not in msg:
            handle_response(msg)
            continue
        method = msg.get('method')
        rid = msg.get('id')
        params = msg.get('params') or {}
        if method == 'initialized':
            log.write(json.dumps({'method': method, 'params': params}, separators=(',', ':')) + '\n')
            continue
        if rid is None:
            continue
        log.write(json.dumps({'method': method, 'params': params}, separators=(',', ':')) + '\n')
        if method == 'initialize':
            emit({'id': rid, 'result': {'userAgent': 'fake-codex', 'codexHome': base, 'platformFamily': 'unix', 'platformOs': 'macos'}})
        elif method == 'account/read':
            if mode == 'signedout':
                emit({'id': rid, 'result': {'account': None, 'requiresOpenaiAuth': True}})
            else:
                emit({'id': rid, 'result': {'account': {'type': 'chatgpt', 'planType': 'plus'}, 'requiresOpenaiAuth': True}})
        elif method == 'model/list':
            emit({'id': rid, 'result': {'data': [{'id': 'model-test', 'supportedReasoningEfforts': [{'reasoningEffort': 'low'}, {'reasoningEffort': 'medium'}, {'reasoningEffort': 'high'}]}]}})
        elif method == 'thread/start':
            thread_count += 1
            emit({'id': rid, 'result': {'thread': {'id': 'thread-%d' % thread_count, 'ephemeral': True}}})
        elif method == 'turn/start':
            turn_count += 1
            tid = params.get('threadId', 'thread-1')
            turn_id = 'turn-%d' % turn_count
            emit({'id': rid, 'result': {'turn': {'id': turn_id, 'status': 'inProgress'}}})
            emit({'method': 'turn/started', 'params': {'threadId': tid, 'turn': {'id': turn_id, 'status': 'inProgress'}}})
            if mode in ('ok', 'signedout'):
                emit({'method': 'item/started', 'params': {'threadId': tid, 'turnId': turn_id, 'startedAtMs': 0, 'item': {'type': 'userMessage', 'id': 'u1', 'content': []}}})
                emit({'method': 'item/started', 'params': {'threadId': tid, 'turnId': turn_id, 'startedAtMs': 0, 'item': {'type': 'agentMessage', 'id': 'm1', 'text': ''}}})
                emit({'method': 'item/agentMessage/delta', 'params': {'threadId': tid, 'turnId': turn_id, 'itemId': 'm1', 'delta': 'do '}})
                emit({'method': 'item/agentMessage/delta', 'params': {'threadId': tid, 'turnId': turn_id, 'itemId': 'm1', 'delta': 'split-right\n'}})
                emit({'method': 'item/completed', 'params': {'threadId': tid, 'turnId': turn_id, 'item': {'type': 'agentMessage', 'id': 'm1', 'text': 'do split-right\n'}}})
                emit({'method': 'turn/completed', 'params': {'threadId': tid, 'turn': {'id': turn_id, 'status': 'completed'}}})
            elif mode in ('tool', 'duplicate'):
                emit({'method': 'item/started', 'params': {'threadId': tid, 'turnId': turn_id, 'startedAtMs': 0, 'item': {'type': 'dynamicToolCall', 'id': 'd1', 'tool': 'davinci_steps', 'status': 'inProgress', 'arguments': {}}}})
                pending_tool = 2
                payload = {'lines': ['do split-right\n', 'say "hi"\n']}
                emit({'id': 9001, 'method': 'item/tool/call', 'params': {'threadId': tid, 'turnId': turn_id, 'callId': 'call-1', 'tool': 'davinci_steps', 'arguments': payload}})
                emit({'id': 9002, 'method': 'item/tool/call', 'params': {'threadId': tid, 'turnId': turn_id, 'callId': 'call-1', 'tool': 'davinci_steps', 'arguments': payload}})
            elif mode == 'forbidden':
                emit({'id': 9001, 'method': 'item/tool/call', 'params': {'threadId': tid, 'turnId': turn_id, 'callId': 'call-1', 'tool': 'shell', 'arguments': {'lines': []}}})
            elif mode == 'forbidden_item':
                emit({'method': 'item/started', 'params': {'threadId': tid, 'turnId': turn_id, 'startedAtMs': 0, 'item': {'type': 'commandExecution', 'id': 'c1'}}})
            elif mode == 'crash':
                emit({'method': 'item/agentMessage/delta', 'params': {'threadId': tid, 'turnId': turn_id, 'itemId': 'm1', 'delta': 'do '}})
                time.sleep(0.05)
                os._exit(1)
            elif mode == 'hang':
                emit({'method': 'item/agentMessage/delta', 'params': {'threadId': tid, 'turnId': turn_id, 'itemId': 'm1', 'delta': 'do '}})
        elif method == 'turn/interrupt':
            emit({'id': rid, 'result': {}})
        else:
            emit({'id': rid, 'error': {'code': -32601, 'message': 'unknown method'}})
    """#

    private final class RelayFixture: @unchecked Sendable {
        let directory: String
        let scriptPath: String
        let logPath: String
        let responsesPath: String
        let server: CodexRelayServer
        let process: Process

        init(mode: String, makeWritable: Bool = false, realCodex: String? = nil) throws {
            let root = "/tmp/dv-cx-\(UUID().uuidString.prefix(8).lowercased())"
            try FileManager.default.createDirectory(
                atPath: root,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            directory = root
            let bin = root + "/bin"
            try FileManager.default.createDirectory(
                atPath: bin,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            logPath = bin + "/log.jsonl"
            responsesPath = bin + "/responses.jsonl"
            if let realCodex {
                scriptPath = realCodex
            } else {
                scriptPath = bin + "/codex"
                try fakeCodexScript.write(toFile: scriptPath, atomically: true, encoding: .utf8)
                try mode.write(toFile: bin + "/mode", atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes(
                    [.posixPermissions: makeWritable ? 0o777 : 0o700],
                    ofItemAtPath: scriptPath
                )
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bin + "/mode")
            }

            server = try CodexRelayServer(socketPath: root + "/app.sock")

            let executable = Process()
            executable.executableURL = URL(fileURLWithPath: CodexBrainChecks.cliPath() ?? "")
            executable.arguments = ["brain", "--provider", "codex"]
            var environment = ProcessInfo.processInfo.environment
            environment["DAVINCI_SOCKET"] = root + "/davincid.sock"
            environment["DAVINCI_CODEX"] = scriptPath
            environment.removeValue(forKey: "DAVINCI_CODEX_LIVE")
            executable.environment = environment
            executable.standardInput = FileHandle.nullDevice
            executable.standardOutput = FileHandle.nullDevice
            executable.standardError = FileHandle.nullDevice
            process = executable
            try executable.run()
        }

        func log() -> [JSONValue] {
            guard let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { JSONValue.parseLine(String($0)) }
        }

        func responses() -> [JSONValue] {
            guard let text = try? String(contentsOfFile: responsesPath, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { JSONValue.parseLine(String($0)) }
        }

        func cleanup() {
            if process.isRunning { process.terminate() }
            server.stop()
            try? FileManager.default.removeItem(atPath: directory)
        }
    }

    private struct TurnOutcome: Sendable {
        let text: String
        let error: String?
        let log: [JSONValue]
        let responses: [JSONValue]
    }

    private static func runTurn(
        mode: String,
        thinking: String = "fast",
        request: String = "split right",
        turns: Int = 1,
        stopAfterFirstChunk: Bool = false,
        closeRelayAfter: Bool = false
    ) -> Result<TurnOutcome, Error> {
        awaitResult {
            guard cliPath() != nil else {
                throw CodexBrainError.protocolError("davinci CLI is not built")
            }
            let fixture = try RelayFixture(mode: mode)
            defer { fixture.cleanup() }
            let peer = try await fixture.server.accept(timeout: 5)
            let brain = CodexBrain(transport: peer, cwd: fixture.directory, thinking: thinking)
            try await brain.warm()
            let state = await brain.accountState()

            var text = ""
            var failure: String?
            for index in 0..<turns {
                if stopAfterFirstChunk && index == 0 {
                    let stream = brain.stream(BrainTurn(request: request))
                    let task = Task { () -> String in
                        do {
                            var got = ""
                            for try await chunk in stream {
                                got += chunk
                            }
                            return got
                        } catch {
                            return "error:" + String(describing: error)
                        }
                    }
                    // Wait for the first delta to arrive in the log-dated script.
                    var waited = 0
                    while !fixture.log().contains(where: { $0["method"]?.stringValue == "turn/start" }) && waited < 100 {
                        try? await Task.sleep(for: .milliseconds(20))
                        waited += 1
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                    await brain.stop()
                    let value = await task.value
                    if value.hasPrefix("error:") {
                        failure = String(value.dropFirst(6))
                    } else {
                        text += value
                    }
                    // Give the interrupt request time to reach the script.
                    var spin = 0
                    while !fixture.log().contains(where: { $0["method"]?.stringValue == "turn/interrupt" }) && spin < 50 {
                        try? await Task.sleep(for: .milliseconds(20))
                        spin += 1
                    }
                    break
                }
                let stream = brain.stream(BrainTurn(request: request))
                do {
                    for try await chunk in stream { text += chunk }
                } catch {
                    failure = String(describing: error)
                }
            }
            if mode == "forbidden" || mode == "forbidden_item" {
                var spin = 0
                while !fixture.log().contains(where: { $0["method"]?.stringValue == "turn/interrupt" }) && spin < 50 {
                    try? await Task.sleep(for: .milliseconds(20))
                    spin += 1
                }
            }
            if closeRelayAfter {
                peer.close()
                var spin = 0
                while fixture.process.isRunning && spin < 150 {
                    try? await Task.sleep(for: .milliseconds(20))
                    spin += 1
                }
            }
            let exitedAfterClose = !fixture.process.isRunning
            if state != .signedIn(plan: "plus") && mode != "signedout" {
                failure = failure ?? "unexpected account state \(state)"
            }
            if mode == "signedout" && state != .signedOut {
                failure = failure ?? "expected signedOut, got \(state)"
            }
            let outcome = TurnOutcome(
                text: text,
                error: failure,
                log: fixture.log(),
                responses: fixture.responses()
            )
            if closeRelayAfter && !exitedAfterClose {
                throw CodexBrainError.protocolError("relay did not exit after the app endpoint closed")
            }
            return outcome
        }
    }

    private static func firstLog(_ log: [JSONValue], method: String) -> JSONValue? {
        log.first { $0["method"]?.stringValue == method }
    }

    private static func allLogs(_ log: [JSONValue], method: String) -> [JSONValue] {
        log.filter { $0["method"]?.stringValue == method }
    }

    // MARK: Scenarios

    private static func handshakeAndStreamChecks(_ check: (String, Bool) -> Void) {
        let first = runTurn(mode: "ok", thinking: "fast", turns: 2, closeRelayAfter: true)
        if case .success(let outcome) = first {
            check("codex brain: fake codex handshake completes", !outcome.log.isEmpty && outcome.error == nil)
            check("codex brain: message deltas stream as step lines", outcome.text == "do split-right\ndo split-right\n")
            check(
                "codex brain: initialize, initialized and account/read are sent",
                firstLog(outcome.log, method: "initialize") != nil
                    && firstLog(outcome.log, method: "initialized") != nil
                    && firstLog(outcome.log, method: "account/read") != nil
            )
            let starts = allLogs(outcome.log, method: "thread/start")
            let turnStarts = allLogs(outcome.log, method: "turn/start")
            check(
                "codex brain: thread/start locks the thread down",
                starts.first?["params"]?["sandbox"]?.stringValue == "read-only"
                    && starts.first?["params"]?["approvalPolicy"]?.stringValue == "never"
                    && starts.first?["params"]?["ephemeral"]?.boolValue == true
                    && starts.first?["params"]?["dynamicTools"]?.arrayValue?.first?["name"]?.stringValue == "davinci_steps"
            )
            check(
                "codex brain: turn/start sends the request as text input",
                turnStarts.first?["params"]?["input"]?.arrayValue?.last?["type"]?.stringValue == "text"
                    && turnStarts.first?["params"]?["input"]?.arrayValue?.last?["text"]?.stringValue?.contains("Request: split right") == true
            )
            check("codex brain: Fast maps to the lowest advertised effort", turnStarts.first?["params"]?["effort"]?.stringValue == "low")
            check(
                "codex brain: the next thread is pre-started and reused",
                starts.count >= 2 && turnStarts.count == 2
                    && turnStarts.first?["params"]?["threadId"]?.stringValue == "thread-1"
                    && turnStarts.last?["params"]?["threadId"]?.stringValue == "thread-2"
            )
            check("codex brain: the relay exits when the app endpoint closes", true)
        } else {
            check("codex brain: fake codex handshake completes", false)
            check("codex brain: message deltas stream as step lines", false)
        }

        let balanced = runTurn(mode: "ok", thinking: "balanced")
        if case .success(let outcome) = balanced {
            check(
                "codex brain: Balanced maps to medium effort",
                firstLog(outcome.log, method: "turn/start")?["params"]?["effort"]?.stringValue == "medium"
            )
        } else {
            check("codex brain: Balanced maps to medium effort", false)
        }

        let signedOut = runTurn(mode: "signedout")
        if case .success(let outcome) = signedOut {
            check("codex brain: account/read reports signed out", outcome.error == nil && outcome.text == "do split-right\n")
        } else {
            check("codex brain: account/read reports signed out", false)
        }
    }

    private static func toolCallChecks(_ check: (String, Bool) -> Void) {
        let duplicate = runTurn(mode: "duplicate")
        if case .success(let outcome) = duplicate {
            check("codex brain: davinci_steps tool call yields its lines", outcome.error == nil && outcome.text == "do split-right\nsay \"hi\"\n")
            let texts = outcome.responses.compactMap { $0["result"]?["contentItems"]?.arrayValue?.first?["text"]?.stringValue }
            check(
                "codex brain: a duplicate callId is answered but not replayed",
                outcome.responses.count == 2 && texts == ["received 2", "received 2"]
            )
        } else {
            check("codex brain: davinci_steps tool call yields its lines", false)
            check("codex brain: a duplicate callId is answered but not replayed", false)
        }
    }

    private static func refusalChecks(_ check: (String, Bool) -> Void) {
        let forbiddenTool = runTurn(mode: "forbidden")
        if case .success(let outcome) = forbiddenTool {
            check("codex brain: a forbidden tool aborts the turn", outcome.error?.contains("forbiddenTool") == true)
            check(
                "codex brain: a forbidden tool is refused and the turn is interrupted",
                outcome.responses.contains { $0["result"]?["success"]?.boolValue == false }
                    && outcome.log.contains { $0["method"]?.stringValue == "turn/interrupt" }
            )
        } else {
            check("codex brain: a forbidden tool aborts the turn", false)
            check("codex brain: a forbidden tool is refused and the turn is interrupted", false)
        }

        let forbiddenItem = runTurn(mode: "forbidden_item")
        if case .success(let outcome) = forbiddenItem {
            check("codex brain: a forbidden item aborts the turn", outcome.error?.contains("forbiddenItem") == true)
            check(
                "codex brain: a forbidden item sends turn/interrupt",
                outcome.log.contains { $0["method"]?.stringValue == "turn/interrupt" }
            )
        } else {
            check("codex brain: a forbidden item aborts the turn", false)
            check("codex brain: a forbidden item sends turn/interrupt", false)
        }
    }

    private static func crashAndStopChecks(_ check: (String, Bool) -> Void) {
        let crash = runTurn(mode: "crash")
        if case .success(let outcome) = crash {
            check("codex brain: a mid-turn crash fails the stream", outcome.error?.contains("transportClosed") == true)
        } else {
            check("codex brain: a mid-turn crash fails the stream", false)
        }

        let stop = runTurn(mode: "hang", stopAfterFirstChunk: true)
        if case .success(let outcome) = stop {
            check("codex brain: stop fails the stream as stopped", outcome.error?.contains("stopped") == true)
            check(
                "codex brain: stop sends turn/interrupt",
                outcome.log.contains { $0["method"]?.stringValue == "turn/interrupt" }
            )
        } else {
            check("codex brain: stop fails the stream as stopped", false)
            check("codex brain: stop sends turn/interrupt", false)
        }
    }

    nonisolated private static func realCodexPath() -> String? {
        let environment = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let home = environment["HOME"] {
            candidates.append(home + "/.local/bin/codex")
        }
        candidates.append("/opt/homebrew/bin/codex")
        candidates.append("/usr/local/bin/codex")
        if let path = environment["PATH"] {
            for entry in path.split(separator: ":") where entry.hasPrefix("/") {
                candidates.append(String(entry) + "/codex")
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func liveCodexCheck(_ check: (String, Bool) -> Void) {
        nonisolated(unsafe) let live = ProcessInfo.processInfo.environment["DAVINCI_CODEX_LIVE"] == "1"
        _ = live
        let result = awaitResult { () -> String in
            guard let codex = realCodexPath() else {
                throw CodexBrainError.protocolError("codex is not installed")
            }
            let fixture = try RelayFixture(mode: "live", realCodex: codex)
            defer { fixture.cleanup() }
            let peer = try await fixture.server.accept(timeout: 10)
            let brain = CodexBrain(transport: peer, cwd: fixture.directory, thinking: "fast")
            try await brain.warm()
            var text = ""
            for try await chunk in brain.stream(BrainTurn(request: "split right")) {
                text += chunk
            }
            peer.close()
            return text
        }
        if case .success(let text) = result {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            print("live codex steps: \(trimmed)")
            check("codex brain: live signed-in run returns steps for split right", !trimmed.isEmpty && trimmed.lowercased().contains("split"))
        } else if case .failure(let error) = result {
            print("live codex failed: \(error)")
            check("codex brain: live signed-in run returns steps for split right", false)
        }
    }

    private static func permissionChecks(_ check: (String, Bool) -> Void) {
        let result = awaitResult { () -> Bool in
            let fixture = try RelayFixture(mode: "ok", makeWritable: true)
            defer { fixture.cleanup() }
            var spin = 0
            while fixture.process.isRunning && spin < 100 {
                try? await Task.sleep(for: .milliseconds(20))
                spin += 1
            }
            return !fixture.process.isRunning && fixture.process.terminationStatus != 0
        }
        if case .success(let refused) = result {
            check("codex brain: a world-writable codex binary is refused", refused)
        } else {
            check("codex brain: a world-writable codex binary is refused", false)
        }

        check(
            "codex brain: base instructions ask for plain step lines",
            CodexBrain.baseInstructions.contains("plain assistant text")
                && CodexBrain.baseInstructions.contains("done")
        )
    }
}
