import CDavinci
import DaVinciKit
import Darwin
import Foundation
import Input
import TerminalView

@MainActor
enum TerminalPaneChecks {
    static func run(_ check: (String, Bool) -> Void) {
        frameConversionChecks(check)
        liveSocketChecks(check)
        if ProcessInfo.processInfo.environment["DAVINCI_LIVE_TEST"] == "1" {
            liveDaemonChecks(check)
        }
    }

    /// Opt-in probe against the account daemon. It creates its own pane, types
    /// a marker command and checks the resulting mirror, then detaches.
    private static func liveDaemonChecks(_ check: (String, Bool) -> Void) {
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
            let created = try client.request(method: "window.create")
            guard let paneID = created["pane_id"] as? String else {
                check("pane: live daemon creates a pane", false)
                return
            }
            check("pane: live daemon creates a pane", paneID.count == 32)
            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )

            let readyDeadline = Date().addingTimeInterval(3)
            while client.connectionState != 1, Date() < readyDeadline { usleep(20_000) }
            check("pane: live daemon reaches ready", client.connectionState == 1)

            let firstDeadline = Date().addingTimeInterval(3)
            var first: TerminalFrame?
            while first == nil, Date() < firstDeadline {
                first = client.acquireTerminalFrame(streamID: stream)?.0
                if first == nil { usleep(50_000) }
            }
            check("pane: live daemon delivers a frame", first != nil)
            usleep(500_000)

            var echoed = false
            for _ in 0..<3 {
                do {
                    try client.sendText(streamID: stream, text: "echo LIVE_ECHO_OK\r")
                } catch {
                    break
                }
                let echoDeadline = Date().addingTimeInterval(2)
                while !echoed, Date() < echoDeadline {
                    if let frame = client.acquireTerminalFrame(streamID: stream)?.0 {
                        echoed = frame.screenRows.contains { row in
                            row.cells.map(\.text).joined().contains("LIVE_ECHO_OK")
                        }
                    }
                    if !echoed { usleep(100_000) }
                }
                if echoed { break }
                usleep(300_000)
            }
            check("pane: live daemon echoes typed text", echoed)
            try client.detach(streamID: stream)
            if let revision = created["revision"] as? NSNumber {
                _ = try? client.request(
                    method: "pane.close",
                    params: ["pane_id": paneID, "expected_revision": revision.uint64Value]
                )
            }
        } catch {
            check("pane: live daemon probe (\(error))", false)
        }
    }

    private static func frameConversionChecks(_ check: (String, Bool) -> Void) {
        let columns = 5
        let cells = UnsafeMutablePointer<davinci_cell>.allocate(capacity: columns)
        defer { cells.deallocate() }
        for (index, scalar) in "hello".unicodeScalars.enumerated() {
            var cell = davinci_cell()
            cell.text = scalar.value
            cell.fg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.bg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.width = 1
            cells[index] = cell
        }

        var frame = davinci_frame()
        frame.size = MemoryLayout<davinci_frame>.size
        frame.cols = UInt32(columns)
        frame.rows = 1
        frame.row_count = 1
        frame.cursor_col = 4
        frame.cursor_row = 0
        frame.cursor_visible = 1
        frame.cursor_style = 1
        frame.default_fg = 0xFFFFFFFF
        frame.default_bg = 0x00000000
        frame.cells = UnsafePointer(cells)
        frame.grapheme_count = 0
        frame.codepoint_count = 0
        frame.dirty_row_count = 0

        let converted = TerminalFrame.from(davinciFrame: &frame)
        let text = converted.screenRows.first?.cells.compactMap { $0.isContinuation ? nil : $0.text }.joined()
        check("pane: C frame converts to renderer text", text == "hello")
        check("pane: C frame carries the cursor", converted.cursor?.column == 4)

        let renderer = CoreTextTerminalRenderer()
        let plan = renderer.plan(converted, in: CGRect(x: 0, y: 0, width: 120, height: 24))
        check("pane: converted frame draws the prompt row", plan.textRows.first?.hasPrefix("hello") == true)
        check("pane: converted frame keeps a cursor plan", plan.cursor != nil)
    }

    private static func liveSocketChecks(_ check: (String, Bool) -> Void) {
        let server: TemporaryDaemon
        do {
            server = try TemporaryDaemon()
        } catch {
            check("pane: temporary daemon starts", false)
            return
        }
        defer { server.stop() }

        let recorder = server.recorder
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: server.path)

            let list = try client.request(method: "window.list")
            let windows = list["windows"] as? [[String: Any]] ?? []
            check("pane: live socket answers window.list", windows.isEmpty)

            let created = try client.request(method: "window.create")
            let paneID = created["pane_id"] as? String ?? ""
            check("pane: live socket creates a pane", paneID.count == 32)

            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )
            check("pane: live socket attach returns a stream", stream != 0)

            let deadline = Date().addingTimeInterval(2)
            while client.connectionState != 1, Date() < deadline {
                usleep(20_000)
            }
            check("pane: live socket reaches ready", client.connectionState == 1)
            usleep(300_000)

            let pane = TerminalPaneView(client: client)
            pane.begin(streamID: stream)
            pane.send(.text("echo hi\r"))
            pane.send(.key(TerminalKeyEvent(action: .press, key: 13, text: "")))
            try client.sendPaste(streamID: stream, text: "pasted")

            let inputDeadline = Date().addingTimeInterval(2)
            while recorder.inputCount < 3, Date() < inputDeadline {
                usleep(20_000)
            }
            check("pane: live socket forwards text", recorder.inputType(32))
            check("pane: live socket forwards a key", recorder.inputType(33))
            check("pane: live socket forwards a paste", recorder.inputType(35))
            check("pane: input frames carry the attached stream", recorder.streams.allSatisfy { $0 == 1 })
            check("pane: text frame carries typed bytes", recorder.payload(32).flatMap { String(data: $0, encoding: .utf8) }?.contains("echo hi") == true)
            check("pane: key frame carries the key code", recorder.payload(33)?.count == 20)
            check("pane: paste frame carries the paste bytes", recorder.payload(35)?.suffix(6) == Data("pasted".utf8))

            try client.detach(streamID: stream)
            check("pane: live socket detaches", true)
        } catch {
            check("pane: live socket round trip (\(error))", false)
        }
    }
}

/// A deliberately small protocol peer for the app test runner. It speaks the
/// real 24-byte frame and JSON handshake so the test exercises the C client
/// over a Unix socket without depending on the account daemon.
private final class TemporaryDaemon: @unchecked Sendable {
    let path: String
    let recorder = InputRecorder()
    private let listenFD: Int32
    private var running = true
    private var thread: Thread?

    init() throws {
        let name = "davinci-app-test-\(getpid())-\(UInt32.random(in: 1...UInt32.max)).sock"
        path = NSTemporaryDirectory() + name
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw ServerError.socket }
        unlink(path)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let written = path.withCString { source in
            withUnsafeMutablePointer(to: &address.sun_path) { destination in
                let raw = UnsafeMutableRawPointer(destination).assumingMemoryBound(to: CChar.self)
                return strlcpy(raw, source, 104)
            }
        }
        guard written > 0 else { throw ServerError.bind }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + written + 1)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, length)
            }
        }
        guard bound == 0, listen(listenFD, 8) == 0 else { throw ServerError.bind }

        let thread = Thread { [weak self] in self?.run() }
        self.thread = thread
        thread.start()
    }

    func stop() {
        running = false
        close(listenFD)
        unlink(path)
    }

    private func run() {
        while running {
            let client = accept(listenFD, nil, nil)
            if client < 0 { break }
            let thread = Thread { [weak self] in self?.serve(client) }
            thread.start()
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        guard let hello = readFrame(client), hello.type == 1 else { return }
        guard writeFrame(client, type: 2, payload: Data(Self.welcome.utf8)) else { return }

        while let frame = readFrame(client) {
            switch frame.type {
            case 3:
                guard let request = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any],
                      let id = request["request_id"] as? UInt64,
                      let method = request["method"] as? String
                else { return }
                let result: String
                switch method {
                case "window.list":
                    result = "{\"revision\":1,\"windows\":[]}"
                case "window.create":
                    result = """
                    {"window_id":"11111111111111111111111111111111","tab_id":"22222222222222222222222222222222","pane_id":"33333333333333333333333333333333","revision":2}
                    """
                case "pane.create":
                    result = """
                    {"tab_id":"22222222222222222222222222222222","pane_id":"33333333333333333333333333333333","revision":2}
                    """
                case "pane.attach":
                    result = "{\"stream_id\":1,\"epoch\":1}"
                case "pane.detach":
                    result = "{}"
                default:
                    let payload = "{\"request_id\":\(id),\"error\":{\"code\":\"unsupported\",\"message\":\"not in the test peer\"}}"
                    _ = writeFrame(client, type: 4, payload: Data(payload.utf8))
                    continue
                }
                let payload = "{\"request_id\":\(id),\"result\":\(result)}"
                _ = writeFrame(client, type: 4, payload: Data(payload.utf8))
            case 32, 33, 35:
                recorder.record(type: frame.type, stream: frame.stream, payload: frame.payload)
            default:
                break
            }
        }
    }

    private struct Frame {
        let type: UInt8
        let stream: UInt64
        let payload: Data
    }

    private func readFrame(_ fd: Int32) -> Frame? {
        guard let header = readExactly(fd, 24) else { return nil }
        let length = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        let type = header[4]
        let stream = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
        guard Int(length) <= 1_048_576 else { return nil }
        let payload = length == 0 ? Data() : readExactly(fd, Int(length))
        guard let payload else { return nil }
        return Frame(type: type, stream: stream, payload: payload)
    }

    private func writeFrame(_ fd: Int32, type: UInt8, payload: Data) -> Bool {
        var header = [UInt8](repeating: 0, count: 24)
        let length = UInt32(payload.count)
        withUnsafeBytes(of: length.littleEndian) { header.replaceSubrange(0..<4, with: $0) }
        header[4] = type
        return writeAll(fd, Data(header)) && writeAll(fd, payload)
    }

    private func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return -1 }
            var offset = 0
            while offset < count {
                let result = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if result <= 0 { return result }
                offset += result
            }
            return offset
        }
        return read == count ? data : nil
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                let result = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if result <= 0 { return false }
                offset += result
            }
            return true
        }
    }

    private enum ServerError: Error { case socket, bind }

    private static let welcome = """
    {"version":0,"daemon_id":"00000000000000000000000000000001","engine_build_id":"libghostty-vt-1.0.2","limits":{"frame_payload_bytes":1048576,"clients":64,"windows":64,"tabs":512,"panes":256,"control_json_depth":16,"queued_bytes_per_stream":4194304,"queued_bytes_per_client":16777216,"input_bytes_per_pane":16777216,"snapshot_bytes":536870912,"snapshot_chunk_bytes":65536,"image_bytes_per_pane":67108864}}
    """
}

private final class InputRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var types: [UInt8] = []
    private var payloads: [UInt8: Data] = [:]
    private var streamIDs: [UInt64] = []

    var inputCount: Int {
        lock.lock(); defer { lock.unlock() }
        return types.count
    }

    var streams: [UInt64] {
        lock.lock(); defer { lock.unlock() }
        return streamIDs
    }

    func record(type: UInt8, stream: UInt64, payload: Data) {
        lock.lock(); defer { lock.unlock() }
        types.append(type)
        streamIDs.append(stream)
        payloads[type] = payload
    }

    func inputType(_ type: UInt8) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return types.contains(type)
    }

    func payload(_ type: UInt8) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return payloads[type]
    }
}
